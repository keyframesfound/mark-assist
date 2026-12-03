import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The margin consolidates a run of one-mark answers only when the boxes would
/// not fit beside their own questions, and never across a section.
final class ScoreBoxMergeTests: XCTestCase {

    /// These tests pin the space rule, not the subject filter: every fixture
    /// ref counts as multiple choice unless a test says otherwise.
    private func allMCQ(_ results: [QuestionResult]) -> Set<String> {
        Set(results.map { QuestionRef.key($0.questionRef) })
    }
    private func result(_ ref: String, max: Double = 1, ai: Double = 1, y: Double) -> QuestionResult {
        QuestionResult(
            questionRef: ref,
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.2,
            anchorY: y,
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

    /// Fifteen answers in two grid rows: the boxes need far more room than the
    /// grid occupies, so they merge.
    func testACrampedRunMerges() {
        // Anchors 1% apart with 4% boxes and a bar under each: they collide.
        let results = (1...6).map { result("\($0)", y: 0.20 + Double($0) * 0.01) }
        let boxes = (0..<6).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.02) }

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes, multipleChoiceRefs: allMCQ(results))

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.refs.count, 6)
        XCTAssertEqual(groups.first?.total, 6)
        XCTAssertEqual(groups.first?.id, "1–6")
    }

    /// The same six answers spread down the page with room for every box: no
    /// merge, because there is nothing to fix.
    func testAComfortableRunIsLeftAlone() {
        // A wide paper: 10% between answers, room for every box.
        let results = (1...6).map { result("\($0)", y: 0.20 + Double($0) * 0.10) }
        let boxes = (0..<6).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.10) }

        XCTAssertEqual(
            ScoreBoxMerge.groups(results: results, boxes: boxes, multipleChoiceRefs: allMCQ(results)).count, 0,
            "Boxes that fit beside their questions stay as they are"
        )
    }

    func testASectionHeadingEndsTheRun() {
        let results = (1...6).map { result("\($0)", y: 0.20 + Double($0) * 0.01) }
        let boxes = (0..<6).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.02) }

        let groups = ScoreBoxMerge.groups(
            results: results,
            boxes: boxes,
            sectionHeadingYs: [0.232],
            multipleChoiceRefs: allMCQ(results)
        )
        XCTAssertTrue(
            groups.allSatisfy { group in !(group.refs.contains("1") && group.refs.contains("4")) },
            "Nothing spans the printed heading"
        )
    }

    func testALetterRefEndsTheRun() {
        let results = [
            result("14", y: 0.20), result("15", y: 0.21),
            result("16(a)", y: 0.22), result("16(b)", y: 0.23),
        ]
        let boxes = (0..<4).map { box([ "14", "15", "16(a)", "16(b)" ][$0], y: 0.20 + Double($0) * 0.02) }

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes, minimumRun: 2, multipleChoiceRefs: allMCQ(results))
        for group in groups {
            XCTAssertFalse(
                group.refs.contains("15") && group.refs.contains("16(a)"),
                "A plain number and a lettered ref are different sections"
            )
        }
    }

    /// "B4" and "C3(e)" are different parts of the paper: a run must not carry
    /// a total across the boundary even though both refs are lettered.
    func testALetterPrefixChangeEndsTheRun() {
        let results = [
            result("B3", y: 0.20), result("B4", y: 0.21),
            result("C3(d)", y: 0.22), result("C3(e)", y: 0.23),
        ]
        let boxes = [box("B3", y: 0.20), box("B4", y: 0.22), box("C3(d)", y: 0.24), box("C3(e)", y: 0.26)]

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes, minimumRun: 2, multipleChoiceRefs: allMCQ(results))
        for group in groups {
            XCTAssertFalse(
                group.refs.contains("B4") && group.refs.contains("C3(d)"),
                "Part B and Part C never share a total"
            )
        }
    }

    func testAWrittenQuestionWorthMoreThanOneMarkEndsTheRun() {
        let results = [
            result("1", y: 0.20), result("2", y: 0.21),
            result("3", max: 3, ai: 2, y: 0.22), result("4", y: 0.23),
        ]
        let boxes = (0..<4).map { box("\($0 + 1)", y: 0.20 + Double($0) * 0.02) }

        let groups = ScoreBoxMerge.groups(results: results, boxes: boxes, minimumRun: 2, multipleChoiceRefs: ["1", "2", "4"])
        XCTAssertFalse(groups.contains { $0.refs.contains("3") })
    }
    func testACrowdedRunOfWrittenAnswersIsNotMerged() {
        // Same geometry as the grid above, but the scheme answers a sentence:
        // these are written questions, and collapsing them would hide marks.
        let results = (1...6).map { ref -> QuestionResult in
            QuestionResult(
                questionRef: "\(ref)",
                questionSpecId: nil,
                pageIndex: 0,
                anchorX: 0.5,
                anchorY: 0.20 + Double(ref) * 0.006,
                aiMark: 1,
                maxMark: 1,
                aiFeedback: "",
                confidence: .high
            )
        }
        let boxes = ScoreBox.placements(
            for: results.map { ($0.questionRef, $0.anchorY) },
            size: ScoreBox.defaultSize,
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )

        let groups = ScoreBoxMerge.groups(
            results: results,
            boxes: boxes,
            multipleChoiceRefs: []
        )

        XCTAssertTrue(groups.isEmpty, "Only a multiple-choice grid may collapse into one box")
    }
}
