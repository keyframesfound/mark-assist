import XCTest
@testable import MarkingAssistant

/// Ink is attached to the question whose row it is in, not to a small radius
/// around the mark. These pin that down for the paper canvas.
final class MarkTargetingTests: XCTestCase {
    private func result(_ ref: String, y: Double, state: QuestionResultState = .suggested, hand: Bool = false) -> QuestionResult {
        let result = QuestionResult(
            questionRef: ref,
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.8,
            anchorY: y,
            aiMark: 1,
            maxMark: 3,
            aiFeedback: "",
            state: state
        )
        result.markedByHand = hand
        return result
    }

    func testInkAnywhereInTheQuestionsRowAttachesToIt() {
        let results = [result("1(a)", y: 0.2), result("1(b)", y: 0.5)]

        // Far left of the mark, but level with 1(a)'s row.
        let first = MarkTargeting.target(atY: 0.10, results: results, includeConfirmed: false)
        XCTAssertEqual(first?.questionRef, "1(a)")

        // Well below the mark, still inside the row before the midpoint.
        let stillFirst = MarkTargeting.target(atY: 0.34, results: results, includeConfirmed: false)
        XCTAssertEqual(stillFirst?.questionRef, "1(a)")

        let second = MarkTargeting.target(atY: 0.60, results: results, includeConfirmed: false)
        XCTAssertEqual(second?.questionRef, "1(b)")
    }

    func testTopAndBottomOfThePageBelongToTheNearestRow() {
        let results = [result("1(a)", y: 0.2), result("1(b)", y: 0.5)]

        XCTAssertEqual(
            MarkTargeting.target(atY: 0.001, results: results, includeConfirmed: false)?.questionRef,
            "1(a)"
        )
        XCTAssertEqual(
            MarkTargeting.target(atY: 0.999, results: results, includeConfirmed: false)?.questionRef,
            "1(b)"
        )
    }

    func testClosedButtonDecisionIgnoresTicksButNotWrittenNumbers() {
        let closed = result("1(a)", y: 0.2, state: .confirmed, hand: false)
        let results = [closed]

        XCTAssertNil(
            MarkTargeting.target(atY: 0.2, results: results, includeConfirmed: false),
            "A button-accepted mark is not reopened by a tick"
        )
        XCTAssertEqual(
            MarkTargeting.target(atY: 0.2, results: results, includeConfirmed: true)?.questionRef,
            "1(a)",
            "A written number can still correct it"
        )
    }

    func testHandMarkedQuestionStaysOpenToTicks() {
        let hand = result("1(a)", y: 0.2, state: .confirmed, hand: true)
        XCTAssertEqual(
            MarkTargeting.target(atY: 0.2, results: [hand], includeConfirmed: false)?.questionRef,
            "1(a)"
        )
    }

    func testNoMarksMeansNoTarget() {
        XCTAssertNil(MarkTargeting.target(atY: 0.5, results: [], includeConfirmed: true))
    }
}
