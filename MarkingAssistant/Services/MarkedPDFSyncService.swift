import Foundation
import SwiftData

/// Keeps an assignment's Drive `Marked/` folder in step with the paper on the
/// screen: shortly after a mark is accepted — or the teacher's ink settles —
/// the flattened PDF is re-rendered and re-uploaded, replacing that student's
/// previous copy. Debounced, because ticking through a paper should cost one
/// upload at the end, not one per mark.
///
/// The PDF itself carries only what has been approved: accepted marks in red
/// pen plus the teacher's own ink. Suggestions still waiting for a decision,
/// rejected questions, and review highlights are never rendered.
@MainActor
final class MarkedPDFSyncService {
    static let shared = MarkedPDFSyncService()

    /// One pending debounce per submission.
    private var pending: [UUID: Task<Void, Never>] = [:]
    /// Submissions with an upload in flight — a second schedule waits its turn.
    private var uploading: Set<UUID> = []
    /// One debounce per assignment for the scores CSV, which changes whenever
    /// any student's mark does.
    private var pendingCSV: [UUID: Task<Void, Never>] = [:]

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

    /// Upload now — used when the paper closes or the teacher switches
    /// students, so nothing is left waiting on a timer.
    func flush(for submission: Submission, assignment: Assignment) {
        guard isSyncable(submission, assignment) else { return }
        scheduleCSV(for: assignment)
        pending[submission.id]?.cancel()
        pending[submission.id] = nil
        scheduleCSV(for: assignment)
        Task { await upload(submission, assignment) }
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

    /// Render and upload one paper. Returns false when there is nothing to
    /// send or Drive refused it, so the caller can decide whether that is a
    /// failure worth counting.
    private func uploadNow(_ submission: Submission, _ assignment: Assignment) async -> Bool {
        guard isSyncable(submission, assignment) else { return false }
        guard let job = ExportService.makeMarkedPDFJob(for: submission, assignment: assignment) else { return false }
        // Rasterising pages and ink at full size is hundreds of ms — keep it off
        // the main thread so a tick never freezes the canvas.
        let data = await Task.detached(priority: .utility) { ExportService.renderMarkedPDF(job) }.value
        guard let data else { return false }
        do {
            let fileID = try await GoogleDriveService.shared.uploadMarkedPDF(
                data: data,
                studentName: submission.studentName,
                assignment: assignment,
                replaceFileID: submission.driveMarkedFileId
            )
            submission.driveMarkedFileId = fileID
            try? submission.modelContext?.save()
            NSLog("DRIVE-SYNC uploaded %@ (%d bytes)", submission.studentName, data.count)
            return true
        } catch {
            // Offline or not signed in — the next decision retries.
            NSLog("DRIVE-SYNC failed %@: %@", submission.studentName, String(describing: error))
            return false
        }
    }

    private func upload(_ submission: Submission, _ assignment: Assignment) async {
        guard !uploading.contains(submission.id) else { return }
        uploading.insert(submission.id)
        defer { uploading.remove(submission.id) }
        await uploadNow(submission, assignment)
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
    }

    /// Re-uploads every marked paper, the scores CSV, and the bookmarks PDF
    /// (when the assignment has bookmarks) into `Marked/`,
    /// whether or not Drive still has them, so a folder emptied — or deleted
    /// outright — in Drive fills back up on the next refresh tap.
    ///
    /// Uploads run one paper at a time. `uploaded` counts papers only: the
    /// CSV is restored too, but it is not a paper and would make the count
    /// the teacher sees wrong by one.
    ///
    /// Throws only when there is no `Marked/` folder to write into; a single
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
            // opened, could still be mid-upload. Wait rather than inherit
            // `upload`'s silent drop.
            if uploading.contains(submission.id) {
                await waitForInFlightUploads()
            }
            uploading.insert(submission.id)
            let restored = await uploadNow(submission, assignment)
            uploading.remove(submission.id)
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

    /// `upload` drops a paper whose upload is already in flight, so the
    /// restore waits for those to land instead of losing them. Bounded, so a
    /// stuck request cannot leave the refresh spinning forever.
    private func waitForInFlightUploads() async {
        var waited = 0.0
        while !uploading.isEmpty, waited < 30 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 0.1
        }
    }
}
