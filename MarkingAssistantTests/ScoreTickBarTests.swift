import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The accept bar sits below its score box, inside a page overlay clipped to
/// the page. A bar pushed past that edge is drawn nowhere and taps nothing —
/// which is what the last question on a page does, because it sits low.
final class ScoreTickBarTests: XCTestCase {
    private let pageWidth: CGFloat = 800
    private let pageHeight: CGFloat = 1100

    private func box(y: CGFloat) -> ScoreBox {
        ScoreBox(questionRef: "1", rect: CGRect(x: 0.88, y: y, width: 0.09, height: 0.058))
    }

    func testABarUnderALowBoxStaysInsideThePage() {
        let low = box(y: 0.98)

        let center = ScoreTickButton.center(
            for: low,
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            placement: .below
        )

        XCTAssertLessThanOrEqual(
            center.y + ScoreTickButton.height / 2,
            pageHeight + 0.001,
            "a bar past the page edge is clipped and cannot be pressed"
        )
        XCTAssertGreaterThanOrEqual(center.y - ScoreTickButton.height / 2, 0)
    }

    func testABarAboveATopBoxStaysInsideThePage() {
        let top = box(y: 0)

        let center = ScoreTickButton.center(
            for: top,
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            placement: .above
        )

        XCTAssertGreaterThanOrEqual(center.y - ScoreTickButton.height / 2, -0.001)
    }

    func testAMidPageBarIsNotMoved() {
        let middle = box(y: 0.5)

        let center = ScoreTickButton.center(
            for: middle,
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            placement: .below
        )

        let expected = (0.5 + 0.058) * pageHeight + ScoreTickButton.gap + ScoreTickButton.height / 2
        XCTAssertEqual(center.y, expected, accuracy: 0.001)
    }

    func testTheBarKeepsItsPageOffsetAndClampTogether() {
        let low = box(y: 0.99)

        let center = ScoreTickButton.center(
            for: low,
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            pageOffsetY: 0,
            placement: .below
        )

        XCTAssertEqual(center.x, 0.88 * pageWidth + 0.09 * pageWidth / 2, accuracy: 0.001)
    }

    func testACustomBoxWithNoVerticalRoomPutsTheAcceptBarToItsSide() {
        let middle = box(y: 0.50)
        let above = ScoreBox(questionRef: "2", rect: CGRect(x: 0.88, y: 0.434, width: 0.09, height: 0.058))
        let below = ScoreBox(questionRef: "3", rect: CGRect(x: 0.88, y: 0.566, width: 0.09, height: 0.058))
        let placements = ScoreTickButton.safePlacements(
            for: [middle], among: [middle, above, below], pageWidth: pageWidth, pageHeight: pageHeight
        )
        XCTAssertEqual(placements["1"], .left)
    }
}
