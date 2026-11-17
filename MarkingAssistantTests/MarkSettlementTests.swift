import XCTest
@testable import MarkingAssistant

/// The ink rulebook: a tick, a cross and a written number have to mean the
/// same thing on the whole-paper screen and in the question feed. Ticks are
/// the score: one tick, one mark.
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

    func testFirstTickDiscardsTheSuggestionAndCountsOne() {
        let result = makeResult(state: .suggested, ai: 2)

        let outcome = MarkSettlement.applyTick(to: result)

        XCTAssertEqual(outcome, .incremented)
        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.finalMark, 1, "The AI's 2 is replaced by the teacher's first tick")
        XCTAssertTrue(result.markedByHand)
        XCTAssertFalse(result.markedByNumber)
    }

    func testTicksCountTheScore() {
        let result = makeResult(state: .suggested, ai: 0, max: 3)

        MarkSettlement.applyTick(to: result)
        MarkSettlement.applyTick(to: result)
        MarkSettlement.applyTick(to: result)

        XCTAssertEqual(result.finalMark, 3, "Three ticks beside a 3-mark question earn three marks")
    }

    func testTickOnDeclinedQuestionCountsOne() {
        let result = makeResult(state: .rejected, ai: 2, final: 0, hand: false)

        let outcome = MarkSettlement.applyTick(to: result)

        XCTAssertEqual(outcome, .incremented)
        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.finalMark, 1)
        XCTAssertTrue(result.markedByHand)
    }

    func testTickOnCrossedOutQuestionCountsOne() {
        let result = makeResult(state: .rejected, ai: 2, final: 0, hand: true)

        MarkSettlement.applyTick(to: result)

        XCTAssertEqual(result.state, .confirmed)
        XCTAssertEqual(result.finalMark, 1)
    }

    func testTicksCapAtTheMaximum() {
        let result = makeResult(state: .confirmed, ai: 2, max: 3, final: 2, hand: true)

        XCTAssertEqual(MarkSettlement.applyTick(to: result), .incremented)
        XCTAssertEqual(result.finalMark, 3)

        MarkSettlement.applyTick(to: result)
        XCTAssertEqual(result.finalMark, 3, "A 3-mark question cannot become 4")
    }

    /// Approving the AI's number is a decision about the suggestion, not a
    /// lock on the question: the teacher's pen still has the last word.
    func testTickAfterApprovingTheAiStillCounts() {
        let result = makeResult(state: .confirmed, ai: 2, max: 3, final: 2, hand: false)

        XCTAssertEqual(MarkSettlement.applyTick(to: result), .incremented)
        XCTAssertEqual(result.finalMark, 3)
        XCTAssertTrue(result.markedByHand)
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
        XCTAssertTrue(result.markedByNumber)
    }

    func testWrittenNumberCanRewriteAnAcceptedMark() {
        let result = makeResult(state: .confirmed, ai: 1, max: 3, final: 1, hand: false)

        MarkSettlement.applyWritten(3, to: result)

        XCTAssertEqual(result.finalMark, 3)
    }

    func testTicksDoNotChangeAWrittenNumber() {
        let result = makeResult(state: .suggested, ai: 1, max: 3)
        MarkSettlement.applyWritten(2, to: result)

        let outcome = MarkSettlement.applyTick(to: result)

        XCTAssertEqual(outcome, .ignored, "A written score is final; ticks beside it are annotation")
        XCTAssertEqual(result.finalMark, 2)
    }

    func testCrossClearsTheWrittenNumberSoTicksCountAgain() {
        let result = makeResult(state: .suggested, ai: 1, max: 3)
        MarkSettlement.applyWritten(2, to: result)
        MarkSettlement.applyCross(to: result)

        MarkSettlement.applyTick(to: result)

        XCTAssertEqual(result.finalMark, 1)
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
