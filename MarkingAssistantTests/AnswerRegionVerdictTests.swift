import XCTest
@testable import MarkingAssistant

/// A decided answer region is either full or lost; anything undecided must
/// keep showing so the teacher still has somewhere to mark it.
final class AnswerRegionVerdictTests: XCTestCase {
    private func makeResult(
        state: QuestionResultState,
        final: Double,
        max: Double,
        hand: Bool = false
    ) -> QuestionResult {
        let result = QuestionResult(
            questionRef: "1(a)",
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.2,
            anchorY: 0.1,
            aiMark: final,
            maxMark: max,
            aiFeedback: "",
            state: state,
            finalMark: final
        )
        result.markedByHand = hand
        return result
    }

    // MARK: Verdict

    func testFullMarksWhenTheMarkMatchesTheMaximum() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .confirmed, final: 3, max: 3)),
            .fullMarks
        )
    }

    func testLostMarksWhenTheMarkIsBelowTheMaximum() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .confirmed, final: 1, max: 3)),
            .lostMarks
        )
    }

    func testSuggestedMarkIsUndecided() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .suggested, final: 0, max: 3)),
            .undecided
        )
    }

    func testRejectedWithoutAHandMarkIsUndecided() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .rejected, final: 0, max: 3)),
            .undecided
        )
    }

    func testRejectedWithAHandMarkIsDecided() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .rejected, final: 0, max: 3, hand: true)),
            .lostMarks
        )
    }

    func testZeroMaximumCountsAsFullMarks() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .confirmed, final: 0, max: 0)),
            .fullMarks
        )
    }

    func testEpsilonBoundary() {
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .confirmed, final: 2.9995, max: 3)),
            .fullMarks
        )
        XCTAssertEqual(
            AnswerRegionVerdict.of(makeResult(state: .confirmed, final: 2.998, max: 3)),
            .lostMarks
        )
    }

    // MARK: Assignment filter

    func testShowsRegionDefaultsToShowingEverything() {
        let assignment = Assignment(title: "Test", maxTotal: 10)

        XCTAssertTrue(assignment.showsLostMarkRegions)
        XCTAssertTrue(assignment.showsFullMarkRegions)
        XCTAssertTrue(assignment.showsRegion(.lostMarks))
        XCTAssertTrue(assignment.showsRegion(.fullMarks))
        XCTAssertTrue(assignment.showsRegion(.undecided))
    }

    func testShowsRegionHonoursTheToggles() {
        let assignment = Assignment(title: "Test", maxTotal: 10)
        assignment.showsLostMarkRegions = false
        assignment.showsFullMarkRegions = false

        XCTAssertFalse(assignment.showsRegion(.lostMarks))
        XCTAssertFalse(assignment.showsRegion(.fullMarks))
        XCTAssertTrue(
            assignment.showsRegion(.undecided),
            "An undecided region always shows — its suggested mark still needs a decision"
        )
    }

    // MARK: Region tint

    /// The paper's colour answers "did this get the mark?", not "has the
    /// teacher settled it?" — a suggestion the AI scored 2/3 must read red.
    func testTheRegionTintFollowsTheMarkNotTheDecision() {
        XCTAssertEqual(AnswerRegionOverlay.tint(value: 3, maxValue: 3), MAInk.full)
        XCTAssertEqual(AnswerRegionOverlay.tint(value: 2, maxValue: 3), MAInk.pen)
        XCTAssertEqual(AnswerRegionOverlay.tint(value: 0, maxValue: 1), MAInk.pen)
    }

    func testAZeroMarkIsLostNotUndecided() {
        XCTAssertEqual(AnswerRegionOverlay.tint(value: 0, maxValue: 1), MAInk.pen)
    }
}
