import XCTest
@testable import MarkingAssistant

/// The last resort when the vision pass skipped a question. The marking pass
/// already says where the answer is — its anchor sits on the writing — so a
/// small box around that point keeps the feature working.
final class AnswerRegionFallbackTests: XCTestCase {
    private func result(anchorX: Double, anchorY: Double) -> QuestionResult {
        QuestionResult(
            questionRef: "D1(a)",
            questionSpecId: nil,
            pageIndex: 2,
            anchorX: anchorX,
            anchorY: anchorY,
            aiMark: 1,
            maxMark: 1,
            aiFeedback: ""
        )
    }

    /// The anchor points *at* the answer, not at its right edge, so the box is
    /// centred on it. An earlier build reached left of the anchor, which put
    /// the outline over the printed question number on a paper written from
    /// the margin.
    func testTheBoxIsCentredOnTheAnchor() {
        let region = AnswerRegionFallback.region(for: result(anchorX: 0.30, anchorY: 0.50))!

        XCTAssertEqual(region.answerBox.midX, 0.30, accuracy: 0.001)
        XCTAssertEqual(region.answerBox.midY, 0.50, accuracy: 0.001)
        XCTAssertEqual(region.answerBox.w, AnswerRegionFallback.width, accuracy: 0.0001)
    }

    func testTheBoxStaysOnThePage() {
        let right = AnswerRegionFallback.region(for: result(anchorX: 0.99, anchorY: 0.99))!
        XCTAssertLessThanOrEqual(right.answerBox.maxX, 1.0)
        XCTAssertLessThanOrEqual(right.answerBox.maxY, 1.0)

        let left = AnswerRegionFallback.region(for: result(anchorX: 0.01, anchorY: 0.01))!
        XCTAssertGreaterThanOrEqual(left.answerBox.minX, 0.0)
        XCTAssertGreaterThanOrEqual(left.answerBox.minY, 0.0)
    }
}
