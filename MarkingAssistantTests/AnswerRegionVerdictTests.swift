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

    // MARK: Retired display switches

    /// 1.2 removed the notes switch and the Lost/Full filter from the rail, so
    /// the canvas draws every region and every note unconditionally. The
    /// stored flags stay on the model — an existing store still carries them —
    /// and must decode as "shown", so a paper opened after the update cannot
    /// arrive with its regions hidden and no control to bring them back.
    func testTheDisplaySwitchesDefaultToShown() {
        let assignment = Assignment(title: "Test", maxTotal: 10)

        XCTAssertTrue(assignment.showsMarkLabels, "Comments are on until a teacher hides them")
        XCTAssertTrue(assignment.showsAnswerAreas, "Answer areas are on too, and toggle apart")
        XCTAssertTrue(assignment.showsLostMarkRegions)
        XCTAssertTrue(assignment.showsFullMarkRegions)
    }

    // MARK: Region margin

    /// The outline stops short of the score-box column: a wash touching a box
    /// reads as part of the control rather than as the answer's area.
    ///
    /// It keeps a sliver of room past that line, though. A paper that prints
    /// its answers in the right margin — a True/False pair running to the edge
    /// — ends a few points past the column, and cutting exactly at the column
    /// chopped the last word off the answer the outline was meant to frame.
    /// The score box is opaque and drawn above, so a sliver underneath is not
    /// visible; a decapitated answer is.
    func testARegionStopsAtTheMarginColumnButKeepsItsLastWord() {
        let box = NormalizedBox(x: 0.06, y: 0.30, w: 0.90, h: 0.08)
        let clamped = AnswerRegionOverlay.clampedToMargin(box, marginLeft: 0.918)
        XCTAssertEqual(clamped.maxX, 0.918 - 0.006 + 0.02, accuracy: 0.0001)
        XCTAssertEqual(clamped.minX, 0.06, accuracy: 0.0001)
        XCTAssertEqual(clamped.h, 0.08, accuracy: 0.0001)
    }

    /// A region that would run well under the column is still cut: the sliver
    /// is for a word that ends at the edge, not for a box hidden by the boxes.
    func testARegionRunningUnderTheColumnIsStillCut() {
        let box = NormalizedBox(x: 0.06, y: 0.30, w: 0.94, h: 0.08)
        let clamped = AnswerRegionOverlay.clampedToMargin(box, marginLeft: 0.918)
        XCTAssertEqual(clamped.maxX, 0.918 - 0.006 + 0.02, accuracy: 0.0001)
    }

    func testARegionAlreadyClearOfTheMarginIsLeftAlone() {
        let box = NormalizedBox(x: 0.06, y: 0.30, w: 0.60, h: 0.08)
        XCTAssertEqual(AnswerRegionOverlay.clampedToMargin(box, marginLeft: 0.918), box)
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
