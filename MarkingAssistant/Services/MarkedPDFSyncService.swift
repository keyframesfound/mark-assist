import CryptoKit
import Foundation
import SwiftData

/// SHA-256 of a rendered paper, used to tell whether Drive already holds this
/// exact file.
enum MarkedPDFHash {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The coalescing lane for one submission's uploads.
///
/// A request that arrives while an upload is running used to be dropped, so a
/// mark made during an upload never reached Drive. Now it bumps the version the
/// lane has been asked for: the running upload finishes, then exactly one
/// follow-up renders whatever the paper looks like at that moment. A reference
/// type, so the request that lands mid-upload mutates the same lane the upload
/// loop is watching.
final class MarkedPDFUploadScheduler {
    /// The newest version requested.
    private(set) var latestVersion = 0
    /// The version being rendered and uploaded, if any.
    private(set) var inFlightVersion: Int?

    var isUploading: Bool { inFlightVersion != nil }

    /// Records a request. Returns the version to upload when the lane is free;
    /// nil means an upload is already running and the caller must not start a
    /// second one.
    func request() -> Int? {
        latestVersion += 1
        guard inFlightVersion == nil else { return nil }
        inFlightVersion = latestVersion
        return latestVersion
    }

    /// Completes one version. Returns the version of the single follow-up the
    /// lane owes — the newest request — or nil when the paper is settled.
    func finish(_ version: Int) -> Int? {
        guard inFlightVersion == version else { return nil }
        inFlightVersion = nil
        guard latestVersion > version else { return nil }
        inFlightVersion = latestVersion
        return latestVersion
    }

    /// True when a request for newer content arrived after this version
    /// started. Its render describes a paper that no longer exists and must be
    /// dropped rather than uploaded over the newer one.
    func isSuperseded(_ version: Int) -> Bool {
        version < latestVersion
    }
}

/// Keeps an assignment's Drive Marked folder in step with the paper on the
/// screen: shortly after a mark is accepted — or the teacher's ink settles —
/// the flattened PDF is re-rendered and re-uploaded, replacing that student's
/// previous copy. Debounced, because ticking through a paper should cost one
/// upload at the end, not one per mark.
///
/// A mark made while an upload is in flight is not lost: the submission is
/// marked dirty and one follow-up upload runs when the first finishes. A render
/// whose bytes are identical to the file already on Drive is skipped.
///
/// The PDF itself carries only what has been approved: accepted marks in red
/// pen plus the teacher's own ink. Suggestions still waiting for a decision,
/// rejected questions, and review highlights are never rendered.
@MainActor
final class MarkedPDFSyncService {
    static let shared = MarkedPDFSyncService()

    /// One pending debounce per submission.
    private var pending: [UUID: Task<Void, Never>] = [:]
    /// One coalescing lane per submission: a request during an upload is folded
    /// into exactly one follow-up instead of being dropped.
    private var lanes: [UUID: MarkedPDFUploadScheduler] = [:]
    /// One debounce per assignment for the scores CSV, which changes whenever
    /// any student's mark does.
    private var pendingCSV: [UUID: Task<Void, Never>] = [:]
    private var pendingLayoutRefresh: [UUID: Set<UUID>] = [:]

    private init() {}

    /// Debounced upload. Safe to call on every decision and ink change.
    func schedule(for submission: Submission, assignment: Assignment, debounce: Double = 2.0) {
        guard isSyncable(submission, assignment) else { return }
        scheduleCSV(for: assignment)
        pending[submission.id]?.cancel()
        pending[submission.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.upload(submission, assignment)
        }
    }

    /// Refreshes affected PDFs one at a time after a class layout edit.
    func refreshLayout(for assignment: Assignment, pageIndexes: Set<Int>) {
        let ids = assignment.submissions.filter { submission in
            isSyncable(submission, assignment) && submission.results.contains { pageIndexes.contains($0.pageIndex) }
        }.map(\.id)
        guard !ids.isEmpty else { return }
        let id = assignment.id
        if pendingLayoutRefresh[id] != nil {
            pendingLayoutRefresh[id]?.formUnion(ids)
            return
        }
        pendingLayoutRefresh[id] = Set(ids)
        Task {
            while let next = pendingLayoutRefresh[id]?.first {
                pendingLayoutRefresh[id]?.remove(next)
                if let submission = assignment.submissions.first(where: { $0.id == next }) {
                    await upload(submission, assignment)
                }
            }
            pendingLayoutRefresh[id] = nil
        }
    }

    /// Upload now — used when the paper closes or the teacher switches
    /// students, so nothing is left waiting on a timer.
    func flush(for submission: Submission, assignment: Assignment) {
        guard isSyncable(submission, assignment) else { return }
        pending[submission.id]?.cancel()
        pending[submission.id] = nil
        scheduleCSV(for: assignment)
        Task { await self.upload(submission, assignment) }
    }

    /// The scores CSV is part of the marked folder, not a thing the teacher
    /// has to re-export: it is rewritten a few seconds after the last mark
    /// changes, and replaced in place rather than added again.
    private func scheduleCSV(for assignment: Assignment) {
        pendingCSV[assignment.id]?.cancel()
        pendingCSV[assignment.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.uploadCSV(for: assignment)
        }
    }

    private func uploadCSV(for assignment: Assignment) async {
        guard AuthService.shared.isSignedIn,
              assignment.driveSubmissionsFolderId != nil
        else { return }
        guard let folderID = try? await GoogleDriveService.shared.markedFolder(for: assignment) else { return }
        do {
            try await GoogleDriveService.shared.uploadReplacing(
                named: CSVExportService.fileName(for: assignment),
                data: CSVExportService.csvData(for: assignment),
                mimeType: "text/csv",
                in: folderID
            )
            NSLog("DRIVE-SYNC uploaded scores CSV")
        } catch {
            NSLog("DRIVE-SYNC scores CSV failed: %@", String(describing: error))
        }
    }

    private func isSyncable(_ submission: Submission, _ assignment: Assignment) -> Bool {
        // Only papers that live in a linked Drive folder have anywhere to go.
        guard assignment.driveSubmissionsFolderId != nil else { return false }
        guard AuthService.shared.isSignedIn else { return false }
        guard submission.status != .queued, submission.status != .marking else { return false }
        let hasAcceptedMark = submission.results.contains { $0.state == .confirmed }
        let hasInk = submission.pages.contains { !($0.pkDrawingData?.isEmpty ?? true) }
        return hasAcceptedMark || hasInk
    }

    /// Enters the submission's lane and waits for it to settle.
    private func upload(_ submission: Submission, _ assignment: Assignment) async {
        _ = await runLane(submission, assignment, force: false)
    }

    /// Runs one lane to settlement: the first request uploads, everything that
    /// arrives during that upload folds into one follow-up.
    @discardableResult
    private func runLane(
        _ submission: Submission,
        _ assignment: Assignment,
        force: Bool
    ) async -> Bool {
        let id = submission.id
        let lane = lanes[id] ?? MarkedPDFUploadScheduler()
        lanes[id] = lane
        // A request that lands while this lane is running returns nil; the
        // running loop picks it up through finish().
        guard let start = lane.request() else { return false }

        let succeeded = await Self.drain(lane, from: start) { version in
            await self.uploadVersion(
                version,
                submission,
                assignment,
                lane: lane,
                // Only the restore's first round is forced: a follow-up is a
                // newer paper, and the hash gate is right for it.
                force: force && version == start
            )
        }
        if !lane.isUploading { lanes[id] = nil }
        return succeeded
    }

    /// One settling loop, shared by the service and its tests: upload the
    /// starting version, then whatever the lane says is next. Never more than
    /// one follow-up per round, so a burst of marks costs two renders, not one
    /// per mark.
    static func drain(
        _ lane: MarkedPDFUploadScheduler,
        from start: Int,
        upload: (Int) async -> Bool
    ) async -> Bool {
        var succeeded = false
        var next: Int? = start
        while let version = next {
            succeeded = await upload(version)
            next = lane.finish(version)
        }
        return succeeded
    }

    /// Renders and uploads one version of a paper.
    private func uploadVersion(
        _ version: Int,
        _ submission: Submission,
        _ assignment: Assignment,
        lane: MarkedPDFUploadScheduler,
        force: Bool
    ) async -> Bool {
        guard isSyncable(submission, assignment) else { return false }
        guard let job = ExportService.makeMarkedPDFJob(for: submission, assignment: assignment) else { return false }
        // Rasterising pages and ink at full size is hundreds of ms — keep it off
        // the main thread so a tick never freezes the canvas.
        let data = await Task.detached(priority: .utility) { ExportService.renderMarkedPDF(job) }.value
        guard let data else { return false }

        // The render describes the paper as it was when this version started.
        // A newer request owns the paper now, so this one is dropped rather
        // than allowed to land on top of a newer state.
        guard !lane.isSuperseded(version) else {
            NSLog("DRIVE-SYNC discarded a stale render for %@", submission.studentName)
            return false
        }

        let hash = MarkedPDFHash.sha256(data)
        guard force || hash != submission.lastUploadedPDFHash else {
            NSLog("DRIVE-SYNC skipped unchanged %@", submission.studentName)
            return true
        }

        do {
            let fileID = try await GoogleDriveService.shared.uploadMarkedPDF(
                data: data,
                studentName: submission.studentName,
                assignment: assignment,
                replaceFileID: submission.driveMarkedFileId
            )
            submission.driveMarkedFileId = fileID
            submission.lastUploadedPDFHash = hash
            try? submission.modelContext?.save()
            NSLog("DRIVE-SYNC uploaded %@ (%d bytes)", submission.studentName, data.count)
            return true
        } catch {
            // Offline or not signed in — the next decision retries.
            NSLog("DRIVE-SYNC failed %@: %@", submission.studentName, String(describing: error))
            return false
        }
    }

    /// Hash gate: a render whose bytes are identical to the file already on
    /// Drive is not uploaded again. Internal so the skip rule is testable
    /// without a network.
    static func shouldUpload(_ data: Data, for submission: Submission) -> Bool {
        MarkedPDFHash.sha256(data) != submission.lastUploadedPDFHash
    }

    /// Stops the debounced uploads for an assignment. The refresh button
    /// re-uploads the whole folder itself; a timer firing mid-restore would
    /// race it with a render taken before the pull finished.
    func cancelPending(for assignment: Assignment) {
        for submission in assignment.submissions {
            pending[submission.id]?.cancel()
            pending[submission.id] = nil
        }
        pendingCSV[assignment.id]?.cancel()
        pendingCSV[assignment.id] = nil
        if pendingLayoutRefresh[assignment.id] != nil {
            pendingLayoutRefresh[assignment.id] = []
        }
    }

    /// Re-uploads every marked paper, the scores CSV, and the bookmarks PDF
    /// (when the assignment has bookmarks) into Marked/, whether or not Drive
    /// still has them, so a folder emptied — or deleted outright — in Drive
    /// fills back up on the next refresh tap.
    ///
    /// Uploads run one paper at a time. The uploaded count is papers only: the
    /// CSV is restored too, but it is not a paper and would make the count the
    /// teacher sees wrong by one.
    ///
    /// Throws only when there is no Marked/ folder to write into; a single
    /// paper that fails is counted and the restore carries on.
    @discardableResult
    func restoreMarkedFolder(
        for assignment: Assignment,
        progress: (@MainActor (Int, Int) -> Void)? = nil
    ) async throws -> (uploaded: Int, failed: Int) {
        cancelPending(for: assignment)
        await waitForInFlightUploads()

        // Nothing linked, nothing to restore to.
        guard assignment.driveSubmissionsFolderId != nil else { return (0, 0) }

        // Also replaces a cached id whose folder was deleted in Drive. If even
        // this fails there is nowhere to put anything, so the caller shows the
        // Drive error rather than a half-filled folder.
        let folderID = try await GoogleDriveService.shared.markedFolder(for: assignment)

        let papers = assignment.submissions.filter { isSyncable($0, assignment) }
        // The bookmarks PDF is a sibling of the scores CSV: one file for the
        // whole assignment, uploaded only when there is something in it.
        let hasBookmarks = assignment.submissions.contains { !$0.bookmarks.isEmpty }
        let total = papers.count + 1 + (hasBookmarks ? 1 : 0) // CSV + optional bookmarks PDF
        var done = 0
        var uploaded = 0
        var failed = 0
        progress?(done, total)

        do {
            try await GoogleDriveService.shared.uploadReplacing(
                named: CSVExportService.fileName(for: assignment),
                data: CSVExportService.csvData(for: assignment),
                mimeType: "text/csv",
                in: folderID
            )
            NSLog("DRIVE-SYNC restored scores CSV")
        } catch {
            NSLog("DRIVE-SYNC restore scores CSV failed: %@", String(describing: error))
            failed += 1
        }
        done += 1
        progress?(done, total)

        // After the CSV, so the restore's file order still puts the scores
        // table first. A bookmark PDF is never counted as an uploaded paper —
        // it is not one — but a failure is real and counts as failed.
        if hasBookmarks {
            if let data = await BookmarkPDFExporter.export(for: assignment) {
                do {
                    try await GoogleDriveService.shared.uploadReplacing(
                        named: BookmarkPDFExporter.fileName(for: assignment),
                        data: data,
                        mimeType: "application/pdf",
                        in: folderID
                    )
                    NSLog("DRIVE-SYNC restored bookmarks PDF")
                } catch {
                    NSLog("DRIVE-SYNC restore bookmarks PDF failed: %@", String(describing: error))
                    failed += 1
                }
            } else {
                NSLog("DRIVE-SYNC restore bookmarks PDF produced no data")
                failed += 1
            }
            done += 1
            progress?(done, total)
        }

        for submission in papers {
            // A debounce that survived the cancel, or a paper the teacher just
            // opened, could still be mid-upload. Wait rather than race it.
            if lanes[submission.id]?.isUploading == true {
                await waitForInFlightUploads()
            }
            // Forced: the point of the tap is that Drive may have lost a file
            // whose bytes have not changed.
            let restored = await runLane(submission, assignment, force: true)
            if restored {
                uploaded += 1
            } else {
                failed += 1
            }
            done += 1
            progress?(done, total)
        }
        return (uploaded, failed)
    }

    /// The restore uploads directly, so it waits for a lane that is still
    /// running instead of racing it with a render taken before its own pull.
    /// Bounded, so a stuck request cannot leave the refresh spinning forever.
    private func waitForInFlightUploads() async {
        var waited = 0.0
        while lanes.values.contains(where: { $0.isUploading }), waited < 30 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 0.1
        }
    }
}
