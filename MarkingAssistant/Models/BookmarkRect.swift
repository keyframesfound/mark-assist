import Foundation
import SwiftData

/// Posted whenever a bookmark is created, deleted, or its note edited in the
/// workspace. SwiftData relationship-array mutations (insert/delete on
/// `Submission.bookmarks`) do not invalidate Observation in screens that only
/// READ the array — the detail grid's Review Bookmarks list and the library
/// cards' bookmark counts otherwise keep showing stale data until some other
/// model change happens to re-render them.
extension Notification.Name {
    static let bookmarkStoreChanged = Notification.Name("bookmarkStoreChanged")
}

/// A draggable, resizable rectangle the teacher drops on a student's page to
/// flag an area to review back later — a good wrong answer, a model answer,
/// or a question other students handled well. Anchors are normalized to the
/// page (0–1), exactly like `QuestionResult.anchorX/Y`, so the rect scales
/// with zoom.
@Model
final class BookmarkRect {
    var id: UUID
    var pageIndex: Int
    var originX: Double
    var originY: Double
    var width: Double
    var height: Double
    var createdAt: Date
    var note: String

    var submission: Submission?

    /// Rect in normalized page coordinates.
    var rect: CGRect {
        get { CGRect(x: originX, y: originY, width: width, height: height) }
        set {
            originX = newValue.origin.x
            originY = newValue.origin.y
            width = newValue.width
            height = newValue.height
        }
    }

    init(
        id: UUID = UUID(),
        pageIndex: Int,
        originX: Double,
        originY: Double,
        width: Double,
        height: Double,
        note: String = ""
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
        self.createdAt = Date()
        self.note = note
    }
}
