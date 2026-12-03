import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The canvas and the PDF exporter must build the same column. They used to be
/// two functions meant to agree; this pins the single shared one.
final class ScoreBoxColumnTests: XCTestCase {

    /// The fixtures here are one-mark grid questions, so the column may merge
    /// them when it runs out of room.
    private func allMCQ(_ results: [QuestionResult]) -> Set<String> {
        Set(results.map { QuestionRef.key($0.questionRef) })
    }

    private func result(_ ref: String, anchorY: Double, mark: Double = 1) -> QuestionResult {
        QuestionResult(
            questionRef: ref,
            questionSpecId: nil,
            pageIndex: 0,
            anchorX: 0.8,
            anchorY: anchorY,
            aiMark: mark,
            maxMark: 1,
            aiFeedback: "",
            confidence: .high
        )
    }

    private func line(_ text: String, y: Double) -> OCRTextBlock {
        OCRTextBlock(text: text, x: 0.06, y: y, width: 0.8, height: 0.02)
    }

    func testTheColumnIsOrderedByQuestionNotByInputOrder() {
        let layout = ScoreBoxColumn.layout(
            results: [result("3", anchorY: 0.30), result("1", anchorY: 0.10), result("2", anchorY: 0.50)],
            blocks: [],
            pageAspect: 1.4142,
            multipleChoiceRefs: allMCQ([result("1", anchorY: 0), result("2", anchorY: 0), result("3", anchorY: 0)])
        )

        let ys = layout.boxes.map(\.rect.minY).sorted()
        XCTAssertEqual(layout.boxes.count, 3)
        // Whatever the input order, the column occupies a monotonic run of rows.
        XCTAssertEqual(layout.boxes.map(\.rect.minY).sorted(), ys)
        for pair in zip(layout.boxes.sorted { $0.rect.minY < $1.rect.minY }.dropLast(),
                        layout.boxes.sorted { $0.rect.minY < $1.rect.minY }.dropFirst()) {
            XCTAssertLessThan(pair.0.rect.maxY, pair.1.rect.minY)
        }
    }

    func testAPrintedMarginShrinksTheSquareOnBothPathsAlike() {
        // Printed text runs to 0.96 of the width, leaving a strip too narrow
        // for a full-size square.
        let blocks = [OCRTextBlock(text: "Working out 2x + 5 = 13", x: 0.04, y: 0.4, width: 0.92, height: 0.02)]
        let results = [result("1", anchorY: 0.4)]

        let refs = allMCQ(results)
        let canvas = ScoreBoxColumn.layout(results: results, blocks: blocks, pageAspect: 1.4142, multipleChoiceRefs: refs)
        let exporter = MarkedPDFScoreBoxLayout.layout(results: results, blocks: blocks, pageAspect: 1.4142, multipleChoiceRefs: refs)

        XCTAssertEqual(canvas.boxes.count, exporter.boxes.count)
        for (a, b) in zip(canvas.boxes, exporter.boxes) {
            XCTAssertEqual(a.rect.minX, b.rect.minX, accuracy: 0.0001)
            XCTAssertEqual(a.rect.minY, b.rect.minY, accuracy: 0.0001)
            XCTAssertEqual(a.rect.width, b.rect.width, accuracy: 0.0001)
            XCTAssertEqual(a.rect.height, b.rect.height, accuracy: 0.0001)
        }
        let ideal = ScoreBox.width(forPageAspect: 1.4142)
        XCTAssertLessThan(canvas.boxes[0].rect.width, ideal, "a squeezed margin must shrink the box")
    }

    func testACrowdedRunMergesIntoOneRow() {
        let results = (1...6).map { result("\($0)", anchorY: 0.20 + Double($0) * 0.012) }

        let layout = ScoreBoxColumn.layout(results: results, blocks: [], pageAspect: 1.4142, multipleChoiceRefs: allMCQ(results))

        XCTAssertFalse(layout.groups.isEmpty)
        XCTAssertLessThan(layout.boxes.count, results.count)
    }

    func testSectionHeadingsAreFoundWhereverTheCanvasLooksForThem() {
        // The merge never crosses a printed heading, and the canvas and the
        // exporter now share this lookup instead of each keeping a copy.
        let blocks = [
            line("Section A", y: 0.10),
            line("1. Solve for x", y: 0.14),
            OCRTextBlock(text: "PART II", x: 0.06, y: 0.60, width: 0.3, height: 0.02),
            line("Answer all questions", y: 0.9),
        ]

        XCTAssertEqual(ScoreBoxColumn.sectionHeadingYs(blocks), [0.10, 0.60])
    }

    func testSplittingAnAutomaticGroupKeepsItsBoxesSeparate() throws {
        let results = (1...4).map { result("\($0)", anchorY: 0.20 + Double($0) * 0.01) }
        let refs = allMCQ(results)
        let automatic = ScoreBoxColumn.layout(results: results, blocks: [], pageAspect: 1.4, multipleChoiceRefs: refs)
        var customization = ScoreBoxCustomization()
        customization.ungroup(try XCTUnwrap(automatic.groups.first))
        let edited = ScoreBoxColumn.layout(
            results: results, blocks: [], pageAspect: 1.4, multipleChoiceRefs: refs, customization: customization
        )
        XCTAssertTrue(edited.groups.isEmpty)
        XCTAssertEqual(edited.boxes.count, 4)
    }

    func testAClassMoveKeepsTheBoxPositionWhenAnotherScansDefaultPositionWouldOverlap() throws {
        let first = result("1", anchorY: 0.25)
        let second = result("2", anchorY: 0.72)
        let baseline = ScoreBoxColumn.layout(results: [first, second], blocks: [], pageAspect: 1.4, multipleChoiceRefs: [])
        let defaultBox = try XCTUnwrap(baseline.boxes.first { $0.questionRef == "2" })
        let center = CGPoint(x: defaultBox.rect.midX, y: defaultBox.rect.midY)
        let customization = ScoreBoxCustomization(questionFrames: ["1": defaultBox.rect])
        let edited = ScoreBoxColumn.layout(
            results: [first, second], blocks: [], pageAspect: 1.4, multipleChoiceRefs: [], customization: customization
        )
        let moved = try XCTUnwrap(edited.boxes.first { $0.questionRef == "1" })
        let adjusted = try XCTUnwrap(edited.boxes.first { $0.questionRef == "2" })
        XCTAssertEqual(moved.rect.midX, center.x, accuracy: 0.001)
        XCTAssertEqual(moved.rect.midY, center.y, accuracy: 0.001)
        XCTAssertFalse(moved.rect.intersects(adjusted.rect))
    }

    func testAClassGroupWaitsForAllMembersToBeOnThatPage() {
        let customization = ScoreBoxCustomization(groups: [["1", "2", "3"]])
        let layout = ScoreBoxColumn.layout(
            results: [result("1", anchorY: 0.27), result("2", anchorY: 0.38)],
            blocks: [], pageAspect: 1.4, multipleChoiceRefs: [], customization: customization
        )
        XCTAssertTrue(layout.groups.isEmpty)
        XCTAssertEqual(Set(layout.boxes.map(\.questionRef)), ["1", "2"])
    }
}
