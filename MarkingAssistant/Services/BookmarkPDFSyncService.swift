import Foundation

/// Keeps the assignment's bookmarks PDF in step with the bookmarks themselves:
/// a few seconds after the last bookmark is added, moved, or re-noted, the PDF
/// is rebuilt and re-uploaded into the same Drive Marked/ folder as the marked
/// papers, replacing the previous copy rather than piling up versions.
///
/// One file per assignment, not per submission: the PDF is a revision document
/// that cuts across the class, so there is nothing sensible to replace per
/// student.
@MainActor
final class BookmarkPDFSyncService {
    static let shared = BookmarkPDFSyncService()

    /// One pending debounce per assignment. A new edit replaces the timer, so
    /// dragging a bookmark around costs one upload, not one per drag tick.
    private var pending: [UUID: Task<Void, Never>] = [:]
    /// Assignments with an upload in flight. A second request for the same
    /// assignment is not dropped: it marks the assignment dirty so the newer
    /// bookmark state is uploaded as soon as the first one finishes.
    private var uploading: Set<UUID> = []
    private var dirty: Set<UUID> = []
    /// Assignments whose PDF has already been removed after the last bookmark
    /// was deleted. Stops every workspace close from listing Marked/ again.
    private var cleaned: Set<UUID> = []

    private init() {}

    /// Debounced upload. Safe to call on every bookmark edit.
    func schedule(for assignment: Assignment, debounce: Double = 3.0) {
        guard isSyncable(assignment) else { return }
        if assignment.submissions.contains(where: { !$0.bookmarks.isEmpty }) {
            cleaned.remove(assignment.id)
        }
        pending[assignment.id]?.cancel()
        pending[assignment.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.uploadNow(for: assignment)
        }
    }

    /// Upload now — used when the workspace closes or the teacher leaves the
    /// assignment, so nothing is left waiting on a timer.
    func flush(for assignment: Assignment) {
        pending[assignment.id]?.cancel()
        pending[assignment.id] = nil
        guard isSyncable(assignment) else { return }
        Task { await uploadNow(for: assignment) }
    }

    /// Renders and uploads the bookmarks PDF. Returns whether Drive accepted
    /// it; the caller treats false as "will retry on the next edit", so this
    /// never throws.
    @discardableResult
    func uploadNow(for assignment: Assignment) async -> Bool {
        guard isSyncable(assignment) else { return false }
        // An edit that lands mid-upload must win. Remember it and re-run once,
        // rather than letting the last bookmark of a session be the one lost.
        guard !uploading.contains(assignment.id) else {
            dirty.insert(assignment.id)
            return false
        }
        uploading.insert(assignment.id)
        defer {
            uploading.remove(assignment.id)
            if dirty.remove(assignment.id) != nil {
                Task { [weak self] in await self?.uploadNow(for: assignment) }
            }
        }

        let hasBookmarks = assignment.submissions.contains { !$0.bookmarks.isEmpty }

        do {
            // Resolved every time: the cached id is verified and repaired by
            // the drive service, and a deleted folder becomes a fresh one
            // rather than a silent failure.
            let folderID = try await GoogleDriveService.shared.markedFolder(for: assignment)
            let name = BookmarkPDFExporter.fileName(for: assignment)

            guard hasBookmarks else {
                // The last bookmark is gone. Leaving the old PDF in Marked/
                // would keep showing work the teacher has deleted.
                guard !cleaned.contains(assignment.id) else { return true }
                try await GoogleDriveService.shared.trashFile(named: name, in: folderID)
                cleaned.insert(assignment.id)
                NSLog("BOOKMARKS-SYNC removed %@ (no bookmarks left)", name)
                return true
            }
            cleaned.remove(assignment.id)

            guard let data = await BookmarkPDFExporter.export(for: assignment) else {
                NSLog("BOOKMARKS-SYNC render produced no PDF for %@", assignment.title)
                return false
            }

            try await GoogleDriveService.shared.uploadReplacing(
                named: name,
                data: data,
                mimeType: "application/pdf",
                in: folderID
            )
            NSLog("BOOKMARKS-SYNC uploaded %@ (%d bytes)", name, data.count)
            return true
        } catch {
            // Offline, signed out, or Drive refused it. The next bookmark edit
            // schedules another attempt; nothing should surface to the teacher.
            NSLog("BOOKMARKS-SYNC failed: %@", String(describing: error))
            return false
        }
    }

    /// Same gate as the marked-paper sync: only a linked, signed-in assignment
    /// has a Marked/ folder to write into. Zero bookmarks is still syncable —
    /// that is how the stale PDF is removed.
    private func isSyncable(_ assignment: Assignment) -> Bool {
        guard AuthService.shared.isSignedIn else { return false }
        return assignment.driveSubmissionsFolderId != nil
    }
}
