import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// Every coordinate conversion in the app passes through `PageCoordinateMapper`.
/// These tests pin the round trips so the paper on screen, the paper on disk and
/// the paper in the exported PDF cannot drift apart again.
final class PageCoordinateMapperTests: XCTestCase {
    private let accuracy: CGFloat = 0.0001

    // MARK: PDF ↔ normalized

    func testPDFRoundTripOnAPortraitA4Page() {
        let mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let source = CGRect(x: 72, y: 600, width: 300, height: 90)

        let normalized = PageCoordinateMapper.fromPDF(source, mediaBox: mediaBox)
        let restored = PageCoordinateMapper.toPDF(normalized, mediaBox: mediaBox)

        XCTAssertEqual(restored.origin.x, source.origin.x, accuracy: 0.01)
        XCTAssertEqual(restored.origin.y, source.origin.y, accuracy: 0.01)
        XCTAssertEqual(restored.width, source.width, accuracy: 0.01)
        XCTAssertEqual(restored.height, source.height, accuracy: 0.01)
    }

    func testPDFRoundTripOnALandscapePage() {
        let mediaBox = CGRect(x: 0, y: 0, width: 842, height: 595)
        let source = CGRect(x: 40, y: 40, width: 700, height: 500)

        let restored = PageCoordinateMapper.toPDF(
            PageCoordinateMapper.fromPDF(source, mediaBox: mediaBox),
            mediaBox: mediaBox
        )

        XCTAssertEqual(restored.origin.x, source.origin.x, accuracy: 0.01)
        XCTAssertEqual(restored.origin.y, source.origin.y, accuracy: 0.01)
        XCTAssertEqual(restored.width, source.width, accuracy: 0.01)
        XCTAssertEqual(restored.height, source.height, accuracy: 0.01)
    }

    func testPDFRoundTripSurvivesANonZeroMediaBoxOrigin() {
        // Scanned pages routinely carry a crop box that does not start at zero.
        // Skipping the origin shifts every box on the page.
        let mediaBox = CGRect(x: 18, y: 24, width: 595, height: 842)
        let source = CGRect(x: 80, y: 500, width: 200, height: 60)

        let restored = PageCoordinateMapper.toPDF(
            PageCoordinateMapper.fromPDF(source, mediaBox: mediaBox),
            mediaBox: mediaBox
        )

        XCTAssertEqual(restored.origin.x, source.origin.x, accuracy: 0.01)
        XCTAssertEqual(restored.origin.y, source.origin.y, accuracy: 0.01)
        XCTAssertEqual(restored.width, source.width, accuracy: 0.01)
        XCTAssertEqual(restored.height, source.height, accuracy: 0.01)
    }

    func testTopOfThePDFBecomesTheTopOfThePage() {
        let mediaBox = CGRect(x: 0, y: 0, width: 100, height: 200)
        let topStrip = CGRect(x: 0, y: 180, width: 100, height: 20)

        let normalized = PageCoordinateMapper.fromPDF(topStrip, mediaBox: mediaBox)

        XCTAssertEqual(normalized.minY, 0, accuracy: accuracy)
        XCTAssertEqual(normalized.maxY, 0.1, accuracy: accuracy)
    }

    // MARK: Vision → normalized

    func testVisionBottomLeftRectBecomesTopLeft() {
        // Vision's origin is the bottom-left of the image, normalised.
        let vision = CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1)

        let normalized = PageCoordinateMapper.fromVision(vision)

        XCTAssertEqual(normalized.minX, 0.1, accuracy: accuracy)
        XCTAssertEqual(normalized.minY, 0.1, accuracy: accuracy)
        XCTAssertEqual(normalized.width, 0.2, accuracy: accuracy)
        XCTAssertEqual(normalized.height, 0.1, accuracy: accuracy)
    }

    func testVisionRoundTrip() {
        let source = NormalizedRect(x: 0.25, y: 0.4, width: 0.3, height: 0.12)
        let restored = PageCoordinateMapper.fromVision(PageCoordinateMapper.toVision(source))

        XCTAssertEqual(restored.minX, source.minX, accuracy: accuracy)
        XCTAssertEqual(restored.minY, source.minY, accuracy: accuracy)
        XCTAssertEqual(restored.width, source.width, accuracy: accuracy)
        XCTAssertEqual(restored.height, source.height, accuracy: accuracy)
    }

    // MARK: normalized ↔ view

    func testViewRoundTripWithAnOffsetPageBounds() {
        // The page sits inside a scroller, so its bounds do not start at zero.
        let pageBounds = CGRect(x: 12, y: 44, width: 800, height: 1131)
        let source = NormalizedRect(x: 0.2, y: 0.3, width: 0.5, height: 0.25)

        let restored = PageCoordinateMapper.fromView(
            PageCoordinateMapper.toView(source, pageBounds: pageBounds),
            pageBounds: pageBounds
        )

        XCTAssertEqual(restored.minX, source.minX, accuracy: accuracy)
        XCTAssertEqual(restored.minY, source.minY, accuracy: accuracy)
        XCTAssertEqual(restored.width, source.width, accuracy: accuracy)
        XCTAssertEqual(restored.height, source.height, accuracy: accuracy)
    }

    // MARK: Gemini box_2d

    func testGeminiBoxUsesThousandthsWithYFirst() {
        let box = PageCoordinateMapper.fromGeminiBox2D([100, 200, 400, 500])

        XCTAssertEqual(box?.minY ?? -1, 0.1, accuracy: accuracy)
        XCTAssertEqual(box?.minX ?? -1, 0.2, accuracy: accuracy)
        XCTAssertEqual(box?.maxY ?? -1, 0.4, accuracy: accuracy)
        XCTAssertEqual(box?.maxX ?? -1, 0.5, accuracy: accuracy)
        XCTAssertEqual(box?.width ?? -1, 0.3, accuracy: accuracy)
        XCTAssertEqual(box?.height ?? -1, 0.3, accuracy: accuracy)
    }

    func testMalformedGeminiBoxIsRejectedRatherThanClampedIntoAPoint() {
        XCTAssertNil(PageCoordinateMapper.fromGeminiBox2D([1, 2, 3]))
        XCTAssertNil(PageCoordinateMapper.fromGeminiBox2D([500, 500, 100, 100]))
    }

    // MARK: NormalizedRect

    func testClampingPullsStrayBoxesInsideThePage() {
        let rect = NormalizedRect(x: -0.1, y: 0.9, width: 0.4, height: 0.4).clamped()

        XCTAssertEqual(rect.minX, 0, accuracy: accuracy)
        // Pulling the left edge in keeps the width; only overflow off the
        // right or bottom edge is trimmed.
        XCTAssertEqual(rect.maxX, 0.4, accuracy: accuracy)
        XCTAssertEqual(rect.maxY, 1, accuracy: accuracy)
        XCTAssertEqual(rect.height, 0.1, accuracy: accuracy)
    }

    func testUnionOfTwoLinesIsOneBox() {
        let first = NormalizedRect(x: 0.1, y: 0.1, width: 0.4, height: 0.05)
        let second = NormalizedRect(x: 0.12, y: 0.17, width: 0.3, height: 0.05)

        let union = first.union(second)

        XCTAssertEqual(union.minX, 0.1, accuracy: accuracy)
        XCTAssertEqual(union.minY, 0.1, accuracy: accuracy)
        XCTAssertEqual(union.maxX, 0.5, accuracy: accuracy)
        XCTAssertEqual(union.maxY, 0.22, accuracy: accuracy)
    }
}
