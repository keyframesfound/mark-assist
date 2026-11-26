import XCTest
@testable import MarkingAssistant

/// A bookmark card shows a real crop of the page, so the fraction-to-pixel
/// mapping and the reading order of a class's bookmarks are the two things
/// that can silently put the wrong piece of paper on screen.
final class BookmarkCropRendererTests: XCTestCase {
    private typealias Geometry = BookmarkCropRenderer.BookmarkCropGeometry

    // MARK: Geometry

    func testQuarterPageRectMapsToPixels() {
        let rect = Geometry.pixelRect(
            normalized: CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5),
            imageSize: CGSize(width: 1600, height: 2000)
        )
        XCTAssertEqual(rect, CGRect(x: 800, y: 500, width: 800, height: 1000))
    }

    func testNegativeOriginClampsToTheTopLeftCorner() {
        let rect = Geometry.pixelRect(
            normalized: CGRect(x: -0.2, y: -0.1, width: 0.5, height: 0.25),
            imageSize: CGSize(width: 1000, height: 2000)
        )
        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 500, height: 500))
    }

    func testRectPastTheBottomRightIsShiftedBackInsideThePage() {
        // A bookmark dragged half off the page keeps its whole area; the
        // origin is pulled back so the crop does not become an edge sliver.
        let rect = Geometry.pixelRect(
            normalized: CGRect(x: 1.2, y: 0.95, width: 0.25, height: 0.1),
            imageSize: CGSize(width: 1000, height: 1000)
        )
        XCTAssertEqual(rect, CGRect(x: 750, y: 900, width: 250, height: 100))
    }

    func testFractionalRectIsIntegralAndInsideTheImage() {
        let rect = Geometry.pixelRect(
            normalized: CGRect(x: 0.1234, y: 0.5678, width: 0.2101, height: 0.3011),
            imageSize: CGSize(width: 1000, height: 2000)
        )
        XCTAssertEqual(rect, rect.integral, "A half-pixel cut blurs the crop")
        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxX, 1000)
        XCTAssertLessThanOrEqual(rect.maxY, 2000)
    }

    func testZeroSizedRectReturnsZero() {
        let zeroWidth = Geometry.pixelRect(
            normalized: CGRect(x: 0.2, y: 0.2, width: 0, height: 0.3),
            imageSize: CGSize(width: 1000, height: 1000)
        )
        let zeroHeight = Geometry.pixelRect(
            normalized: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0),
            imageSize: CGSize(width: 1000, height: 1000)
        )
        XCTAssertEqual(zeroWidth, .zero)
        XCTAssertEqual(zeroHeight, .zero)
    }

    func testNegativeSizeReturnsZero() {
        let rect = Geometry.pixelRect(
            normalized: CGRect(x: 0.2, y: 0.2, width: -0.3, height: -0.3),
            imageSize: CGSize(width: 1000, height: 1000)
        )
        XCTAssertEqual(rect, .zero)
    }

    func testEmptyImageReturnsZero() {
        let rect = Geometry.pixelRect(
            normalized: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
            imageSize: .zero
        )
        XCTAssertEqual(rect, .zero)
    }

    // MARK: Grouping and order

    private func bookmark(page: Int, minute: Int, note: String = "") -> BookmarkRect {
        let bookmark = BookmarkRect(
            pageIndex: page,
            originX: 0.1,
            originY: 0.1,
            width: 0.2,
            height: 0.1,
            note: note
        )
        bookmark.createdAt = Date(timeIntervalSince1970: TimeInterval(minute * 60))
        return bookmark
    }

    func testBookmarksOrderByPageThenCreation() {
        let laterOnPageOne = bookmark(page: 1, minute: 1)
        let laterOnPageZero = bookmark(page: 0, minute: 3)
        let earlierOnPageZero = bookmark(page: 0, minute: 2)

        let ordered = BookmarkCropGrouping.orderedBookmarks([
            laterOnPageOne,
            laterOnPageZero,
            earlierOnPageZero,
        ])

        XCTAssertEqual(
            ordered.map(\.id),
            [earlierOnPageZero.id, laterOnPageZero.id, laterOnPageOne.id]
        )
    }

    func testGroupsSortStudentsAlphabetically() {
        let gradeThree = Assignment(title: "Test", maxTotal: 10)
        let lower = Submission(
            studentName: "amy chan",
            originalFilename: "amy.pdf",
            localPdfRelativePath: "amy.pdf"
        )
        let upper = Submission(
            studentName: "Zed Wong",
            originalFilename: "zed.pdf",
            localPdfRelativePath: "zed.pdf"
        )
        lower.assignment = gradeThree
        upper.assignment = gradeThree
        lower.bookmarks.append(bookmark(page: 0, minute: 1))
        upper.bookmarks.append(bookmark(page: 2, minute: 2))

        let groups = BookmarkCropGrouping.groups(for: [upper, lower])

        XCTAssertEqual(groups.map(\.studentName), ["amy chan", "Zed Wong"])
    }

    func testGroupsSkipStudentsWithoutBookmarks() {
        let assignment = Assignment(title: "Test", maxTotal: 10)
        let withBookmark = Submission(
            studentName: "Has One",
            originalFilename: "has.pdf",
            localPdfRelativePath: "has.pdf"
        )
        let without = Submission(
            studentName: "Has None",
            originalFilename: "none.pdf",
            localPdfRelativePath: "none.pdf"
        )
        withBookmark.assignment = assignment
        without.assignment = assignment
        withBookmark.bookmarks.append(bookmark(page: 0, minute: 1))

        let groups = BookmarkCropGrouping.groups(for: [withBookmark, without])

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.studentName, "Has One")
        XCTAssertEqual(groups.first?.bookmarks.count, 1)
    }
}
