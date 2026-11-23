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

    private func upload(_ submission: Submission, _ assignment: Assignment) async {
        guard !uploading.contains(submission.id) else { return }
        uploading.insert(submission.id)
        defer { uploading.remove(submission.id) }

        guard isSyncable(submission, assignment) else { return }
        guard let job = ExportService.makeMarkedPDFJob(for: submission, assignment: assignment) else { return }
        // Rasterising pages and ink at full size is hundreds of ms — keep it off
        // the main thread so a tick never freezes the canvas.
        let data = await Task.detached(priority: .utility) { ExportService.renderMarkedPDF(job) }.value
        guard let data else { return }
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
        } catch {
            // Offline or not signed in — the next decision retries.
            NSLog("DRIVE-SYNC failed %@: %@", submission.studentName, String(describing: error))
        }
    }
}
