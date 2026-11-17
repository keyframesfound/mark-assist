import XCTest
@testable import MarkingAssistant

/// A score written in the box after the AI's mark was approved replaces it —
/// that is the teacher's call — but the app has to say so. These pin the
/// conflict rule the two marking screens draw from.
final class MarkConflictTests: XCTestCase {
    /// An approved AI mark, exactly as the Accept button leaves it.
    private func approved(ai: Double = 3, max: Double = 3) -> QuestionResult {
        let result = QuestionResult(
            questionRef: "2(a)",
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.8,
            anchorY: 0.4,
            aiMark: ai,
            maxMark: max,
            aiFeedback: "Method mark awarded.",
            confidence: .high,
            state: .suggested
        )
        result.finalMark = ai
        result.state = .confirmed
        result.aiApprovedMark = ai
        return result
    }

    func testAScoreThatDisagreesWithTheApprovedAIMarkIsAConflict() {
        let result = approved(ai: 3)

        MarkSettlement.applyWritten(2, to: result)

        XCTAssertEqual(result.finalMark, 2, "The score box wins")
        XCTAssertEqual(result.aiMarkConflict, 3, "…and names the AI mark it replaced")
    }

    func testWritingTheApprovedNumberAgainIsNotAConflict() {
        let result = approved(ai: 3)

        MarkSettlement.applyWritten(3, to: result)

        XCTAssertEqual(result.finalMark, 3)
        XCTAssertNil(result.aiMarkConflict)
    }

    func testAScoreWrittenOverAnUnapprovedSuggestionIsNotAConflict() {
        // The teacher never accepted the AI; writing the mark is the decision.
        let result = approved(ai: 3)
        result.state = .suggested
        result.finalMark = 0
        result.aiApprovedMark = nil

        MarkSettlement.applyWritten(2, to: result)

        XCTAssertNil(result.aiMarkConflict)
    }

    func testASecondScoreInTheBoxKeepsTheConflict() {
        let result = approved(ai: 3)
        MarkSettlement.applyWritten(1, to: result)

        MarkSettlement.applyWritten(2, to: result)

        XCTAssertEqual(result.finalMark, 2)
        XCTAssertEqual(result.aiMarkConflict, 3, "The approved number is remembered, not lost on the first rewrite")
    }

    func testRestoringTheAIMarkClearsTheConflict() {
        let result = approved(ai: 3)
        MarkSettlement.applyWritten(2, to: result)

        // What "Use the AI's 3" does.
        result.finalMark = result.aiMark
        result.state = .confirmed
        result.markedByHand = false
        result.markedByNumber = false
        result.aiApprovedMark = result.aiMark

        XCTAssertNil(result.aiMarkConflict)
        XCTAssertEqual(result.finalMark, 3)
    }

    func testDecliningTheSuggestionForgetsTheApproval() {
        let result = approved(ai: 3)

        // What "Set to Rejected" does.
        result.state = .rejected
        result.finalMark = 0
        result.markedByHand = true
        result.aiApprovedMark = nil
        result.markedByNumber = false

        MarkSettlement.applyWritten(2, to: result)

        XCTAssertEqual(result.finalMark, 2)
        XCTAssertNil(result.aiMarkConflict, "A declined AI mark was never approved, so there is nothing to conflict with")
    }
}
