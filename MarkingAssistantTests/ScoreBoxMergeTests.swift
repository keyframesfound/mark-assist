import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The margin consolidates runs of one-mark answers into a single box. These
/// pin what counts as one run, and that the marks themselves are untouched.
final class ScoreBoxMergeTests: XCTestCase {
    private func result(_ ref: String, max: Double, ai: Double) -> QuestionResult {
        QuestionResult(
            questionRef: ref,
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.2,
            anchorY: 0.2,
            aiMark: ai,
            maxMark: max,
            aiFeedback: "",
            confidence: .high,
            state: .suggested,
            finalMark: 0
        )
    }

    private func box(_ ref: String, y: Double, height: Double = 0.04) -> ScoreBox {
        ScoreBox(questionRef: ref, rect: CGRect(x: 0.94, y: y, width: 0.04, height: height))
    }

    func testARunOfOneMarkAnswersMerges() {
        let results = (1...5).map { result("\($0)", max: 1, ai: $0 % 2 == 0 ? 1 : 0) }
        let boxes = (0..<5).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.05) }

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes)

        XCTAssertEqual(groups.count, 1)
        let group = try? XCTUnwrap(groups.first)
        XCTAssertEqual(group?.refs.count, 5)
        XCTAssertEqual(group?.total, 5)
        XCTAssertEqual(group?.awarded ?? -1, 2, accuracy: 0.001)
        XCTAssertEqual(group?.id, "1–5")
    }

    func testTwoMarkQuestionBreaksTheRun() {
        let results = [
            result("1", max: 1, ai: 1), result("2", max: 1, ai: 1),
            result("3", max: 3, ai: 2), result("4", max: 1, ai: 0),
        ]
        let boxes = (0..<4).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.05) }

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes, minimumRun: 2)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.refs, ["1", "2"],
                       "The three-mark answer is its own decision, so the run stops before it")
        XCTAssertFalse(groups.contains { $0.refs.contains("3") })
    }

    func testDistantBoxesAreSeparateRuns() {
        let results = (1...6).map { result("\($0)", max: 1, ai: 1) }
        let boxes = (0..<6).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.20) }

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes)
        XCTAssertEqual(groups.count, 0, "Nothing is adjacent, so nothing merges")
    }
}
