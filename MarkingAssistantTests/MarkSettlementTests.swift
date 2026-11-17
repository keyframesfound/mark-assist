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

    /// Ticks outrank an approved AI mark: the number of ticks *is* the score.
    /// The AI's 2 does not get a tick added on top of it.
    func testTickAfterApprovingTheAiReplacesTheAiMark() {
        let result = makeResult(state: .confirmed, ai: 2, max: 3, final: 2, hand: false)

        XCTAssertEqual(MarkSettlement.applyTick(to: result), .incremented)
        XCTAssertEqual(result.finalMark, 1, "One tick is one mark, whatever the AI had")
        XCTAssertTrue(result.markedByHand)

        MarkSettlement.applyTick(to: result)
        XCTAssertEqual(result.finalMark, 2)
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

/// A score written after other ink (a tick, an annotation) must not be
/// poisoned by it: the buffered strokes may include strokes that are nowhere
/// near the digit.
final class WrittenMarkClusterTests: XCTestCase {
    private func digit(_ scale: CGFloat, at origin: CGPoint) -> [[CGPoint]] {
        func segment(_ from: CGPoint, _ to: CGPoint) -> [CGPoint] {
            (0...6).map { index in
                let t = CGFloat(index) / 6
                return CGPoint(
                    x: origin.x + (from.x + (to.x - from.x) * t) * scale,
                    y: origin.y + (from.y + (to.y - from.y) * t) * scale
                )
            }
        }
        return [
            segment(CGPoint(x: -10, y: -4), CGPoint(x: -4, y: -14)),
            segment(CGPoint(x: -4, y: -14), CGPoint(x: 6, y: -6)),
            segment(CGPoint(x: 6, y: -6), CGPoint(x: -4, y: 14)),
            segment(CGPoint(x: -4, y: 14), CGPoint(x: 10, y: 16)),
        ]
    }

    private func strayTick(at point: CGPoint) -> [CGPoint] {
        (0...10).map { index in
            let t = CGFloat(index) / 10
            return CGPoint(x: point.x + 120 * t, y: point.y - 90 * t)
        }
    }

    func testAStrayStrokeIsDroppedFromTheGroup() {
        // The stray came first — leftover ink from an earlier annotation —
        // and the digit was written last, as the teacher would.
        let stray = strayTick(at: CGPoint(x: 120, y: 180))
        let two = digit(8, at: CGPoint(x: 600, y: 500))
        let buffered = [stray] + two

        let groups = WrittenMarkRecognizer.candidateGroups(buffered)
        XCTAssertFalse(groups.isEmpty, "The digit itself is still readable")
        XCTAssertEqual(groups.first?.count, 4, "Only the four strokes of the digit are shown to the reader")
    }

    func testACompactBufferIsReadWhole() {
        let two = digit(8, at: CGPoint(x: 600, y: 500))
        let groups = WrittenMarkRecognizer.candidateGroups(two)
        XCTAssertEqual(groups.count, 1, "A clean group is read once")
        XCTAssertEqual(groups.first?.count, 4, "…and never in pieces")
    }
}
