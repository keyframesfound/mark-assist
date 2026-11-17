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
        let first = MarkTargeting.target(atY: 0.10, results: results)
        XCTAssertEqual(first?.questionRef, "1(a)")

        // Well below the mark, still inside the row before the midpoint.
        let stillFirst = MarkTargeting.target(atY: 0.34, results: results)
        XCTAssertEqual(stillFirst?.questionRef, "1(a)")

        let second = MarkTargeting.target(atY: 0.60, results: results)
        XCTAssertEqual(second?.questionRef, "1(b)")
    }

    func testTopAndBottomOfThePageBelongToTheNearestRow() {
        let results = [result("1(a)", y: 0.2), result("1(b)", y: 0.5)]

        XCTAssertEqual(
            MarkTargeting.target(atY: 0.001, results: results)?.questionRef,
            "1(a)"
        )
        XCTAssertEqual(
            MarkTargeting.target(atY: 0.999, results: results)?.questionRef,
            "1(b)"
        )
    }

    /// The teacher marks over the AI. An approved or rejected suggestion is
    /// still a target — that is the whole point of marking a paper the model
    /// already had a go at.
    func testSettledAiDecisionStillTakesTicks() {
        for state in [QuestionResultState.confirmed, .rejected] {
            let settled = result("1(a)", y: 0.2, state: state, hand: false)
            XCTAssertEqual(
                MarkTargeting.target(atY: 0.2, results: [settled])?.questionRef,
                "1(a)",
                "A \(state) AI mark must stay open to the teacher's ink"
            )
        }
    }

    func testHandMarkedQuestionStaysOpenToTicks() {
        let hand = result("1(a)", y: 0.2, state: .confirmed, hand: true)
        XCTAssertEqual(
            MarkTargeting.target(atY: 0.2, results: [hand])?.questionRef,
            "1(a)"
        )
    }

    func testNoMarksMeansNoTarget() {
        XCTAssertNil(MarkTargeting.target(atY: 0.5, results: []))
    }
}
