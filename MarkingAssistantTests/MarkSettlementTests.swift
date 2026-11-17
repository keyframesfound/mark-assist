import XCTest
@testable import MarkingAssistant

/// The ink rulebook: a tick, a cross and a written number have to mean the
/// same thing on the whole-paper screen and in the question feed.
final class MarkSettlementTests: XCTestCase {
    private func makeResult(
        state: QuestionResultState = .suggested,
        ai: Double = 2,
        max: Double = 3,
        final: Double = 0,
        hand: Bool = false
    ) -> QuestionResult {
        let result = QuestionResult(
            questionRef: "1(a)",
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.3,
            anchorY: 0.2,
            aiMark: ai,
            maxMark: max,
            aiFeedback: "AI reasoning",
            state: state,
            finalMark: final
        )
        result.markedByHand = hand
        return result
    }

    // MARK: Ticks

    func testTickOnUndecidedQuestionDeclinesTheSuggestion() {
        let result = makeResult(state: .suggested, ai: 2)

        let outcome = MarkSettlement.applyTick(to: result)

        XCTAssertEqual(outcome, .declinedSuggestion)
        XCTAssertEqual(result.state, .rejected, "A tick is the teacher's mark, not the AI's")
        XCTAssertEqual(result.finalMark, 0, "The AI's mark must not be kept silently")
        XCTAssertFalse(result.markedByHand)
    }

    func testTickOnDeclinedQuestionPutsTheAIMarkBack() {
        let result = makeResult(state: .rejected, ai: 2, final: 0, hand: false)

        let outcome = MarkSettlement.applyTick(to: result)

        XCTAssertEqual(outcome, .restoredMark)
        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.finalMark, 2, "The rejected mark comes back, not a bare 1")
        XCTAssertTrue(result.markedByHand)
    }

    func testTickOnCrossedOutQuestionCountsOneMark() {
        let result = makeResult(state: .rejected, ai: 2, final: 0, hand: true)

        let outcome = MarkSettlement.applyTick(to: result)

        XCTAssertEqual(outcome, .incremented)
        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.finalMark, 1)
        XCTAssertTrue(result.markedByHand)
    }

    func testMoreTicksKeepCountingUpToTheMaximum() {
        let result = makeResult(state: .confirmed, ai: 2, max: 3, final: 2, hand: true)

        XCTAssertEqual(MarkSettlement.applyTick(to: result), .incremented)
        XCTAssertEqual(result.finalMark, 3)

        XCTAssertEqual(MarkSettlement.applyTick(to: result), .incremented)
        XCTAssertEqual(result.finalMark, 3, "A 3-mark question cannot become 4")
    }

    // MARK: Crosses

    func testCrossIsAnExplicitZeroByHand() {
        let result = makeResult(state: .confirmed, ai: 2, final: 2, hand: false)

        let outcome = MarkSettlement.applyCross(to: result)

        XCTAssertEqual(outcome, .crossedOut)
        XCTAssertEqual(result.state, .rejected)
        XCTAssertEqual(result.finalMark, 0)
        XCTAssertTrue(result.markedByHand)
    }

    // MARK: Written numbers

    func testWrittenNumberWinsOutright() {
        let result = makeResult(state: .suggested, ai: 1, max: 3, final: 0)

        let outcome = MarkSettlement.applyWritten(2.5, to: result)

        XCTAssertEqual(outcome, .marked(2.5))
        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.finalMark, 2.5)
        XCTAssertTrue(result.markedByHand)
    }

    func testWrittenNumberCanRewriteAnAcceptedMark() {
        let result = makeResult(state: .confirmed, ai: 1, max: 3, final: 1, hand: false)

        MarkSettlement.applyWritten(3, to: result)

        XCTAssertEqual(result.finalMark, 3)
    }

    func testWrittenNumberAboveTheMaximumIsIgnored() {
        let result = makeResult(state: .suggested, ai: 1, max: 3, final: 0)

        let outcome = MarkSettlement.applyWritten(4, to: result)

        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(result.state, .suggested, "A misread number must not settle the question")
        XCTAssertEqual(result.finalMark, 0)
    }

    // MARK: Recognition parsing

    func testParsesWholeAndHalfMarks() {
        XCTAssertEqual(WrittenMarkRecognizer.parse("2"), .init(mark: 2, outOf: nil))
        XCTAssertEqual(WrittenMarkRecognizer.parse("2.5"), .init(mark: 2.5, outOf: nil))
        XCTAssertEqual(WrittenMarkRecognizer.parse("0.5"), .init(mark: 0.5, outOf: nil))
        XCTAssertEqual(WrittenMarkRecognizer.parse("10"), .init(mark: 10, outOf: nil))
    }

    func testParsesFractions() {
        XCTAssertEqual(WrittenMarkRecognizer.parse("2/3"), .init(mark: 2, outOf: 3))
        XCTAssertEqual(WrittenMarkRecognizer.parse("2 / 3"), .init(mark: 2, outOf: 3))
        XCTAssertEqual(WrittenMarkRecognizer.parse("1,5"), .init(mark: 1.5, outOf: nil), "A comma decimal is a decimal")
    }

    func testMapsSingleGlyphConfusions() {
        XCTAssertEqual(WrittenMarkRecognizer.parse("I"), .init(mark: 1, outOf: nil))
        XCTAssertEqual(WrittenMarkRecognizer.parse("S"), .init(mark: 5, outOf: nil))
    }

    func testRejectsProseAndStrayPunctuation() {
        XCTAssertNil(WrittenMarkRecognizer.parse("correct"))
        XCTAssertNil(WrittenMarkRecognizer.parse("2 marks"))
        XCTAssertNil(WrittenMarkRecognizer.parse("2..5"))
        XCTAssertNil(WrittenMarkRecognizer.parse("2/0"))
    }
}
