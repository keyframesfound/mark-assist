import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The PDF's score boxes must sit exactly where the canvas's sit: same OCR
/// lines, same margin, same merge. The export used to place boxes with no
/// blocks and no merge at all, which is the reported "screen and export don't
/// match".
final class ExportParityTests: XCTestCase {
    private let pageAspect: CGFloat = 1.4142

    /// Four one-mark answers within half a box height of each other. Their
    /// boxes need more room than the questions do, so the canvas merges them
    /// into one run.
    private func crowdedResults() -> [QuestionResult] {
        (1...4).map { index in
            QuestionResult(
                questionRef: "\(index)",
                questionSpecId: nil,
                pageIndex: 0,
                anchorX: 0.2,
                anchorY: 0.30 + Double(index - 1) * 0.006,
                aiMark: 1,
                maxMark: 1,
                aiFeedback: "",
                confidence: .high,
                state: .confirmed,
                finalMark: 1
            )
        }
    }

    /// Printed lines running to 95% of the page. The right margin is only a
    /// sliver, so the square has to shrink below its ideal size instead of
    /// covering the print.
    private func tightBlocks() -> [OCRTextBlock] {
        (0..<10).map { line in
            OCRTextBlock(
                text: "printed line \(line)",
                x: 0.08,
                y: 0.28 + Double(line) * 0.010,
                width: 0.87,
                height: 0.004
            )
        }
    }

    /// What the canvas does, call for call: PageCompositeView.swift:87-97.
    private func canvasBoxes(
        results: [QuestionResult],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat
    ) -> [ScoreBox] {
        func place(_ results: [QuestionResult], plus groups: [ScoreBoxGroup]) -> [ScoreBox] {
            let size = ScoreBox.sizeForMargin(
                blocks: blocks,
                margin: .right,
                pageAspect: pageAspect
            )
            var entries = results.map { ($0.questionRef, $0.anchorY) }
            entries += groups.map { ($0.positionKey, $0.anchorY) }
            return ScoreBox.placements(
                for: entries,
                margin: .right,
                size: size,
                minimumGap: ScoreBox.tickRowFraction,
                bottomReserve: ScoreBox.tickRowFraction
            )
        }

        let headings = blocks
            .filter {
                let text = $0.text.lowercased().trimmingCharacters(in: .whitespaces)
                return text.hasPrefix("section") || text.hasPrefix("part")
            }
            .map(\.y)

        let provisional = place(results, plus: [])
        let groups = ScoreBoxMerge.groups(
            results: results,
            boxes: provisional,
            sectionHeadingYs: headings,
            multipleChoiceRefs: Set(results.map { QuestionRef.key($0.questionRef) })
        )
        let merged = Set(groups.flatMap(\.refs))
        return place(results.filter { !merged.contains($0.questionRef) }, plus: groups)
    }

    func testExportedBoxesMatchTheCanvasOnASqueezedMargin() {
        let results = crowdedResults()
        let blocks = tightBlocks()

        let canvas = canvasBoxes(results: results, blocks: blocks, pageAspect: pageAspect)
        let exported = ExportService.scoreBoxesForExport(
            results: results,
            blocks: blocks,
            pageAspect: pageAspect,
            multipleChoiceRefs: Set(results.map { QuestionRef.key($0.questionRef) })
        )

        XCTAssertEqual(exported.count, canvas.count, "Screen and PDF draw the same number of boxes")
        for (canvasBox, exportedBox) in zip(canvas, exported) {
            XCTAssertEqual(exportedBox.rect.minX, canvasBox.rect.minX, accuracy: 0.001)
            XCTAssertEqual(exportedBox.rect.minY, canvasBox.rect.minY, accuracy: 0.001)
            XCTAssertEqual(exportedBox.rect.width, canvasBox.rect.width, accuracy: 0.001)
            XCTAssertEqual(exportedBox.rect.height, canvasBox.rect.height, accuracy: 0.001)
        }
    }

    /// A merged run is one drawn box, not one per question, and it carries the
    /// run's own total.
    func testAMergedRunIsOneBoxThatCarriesTheRunTotal() throws {
        let results = crowdedResults()
        let blocks = tightBlocks()

        let canvas = canvasBoxes(results: results, blocks: blocks, pageAspect: pageAspect)
        let exported = ExportService.scoreBoxesForExport(
            results: results,
            blocks: blocks,
            pageAspect: pageAspect,
            multipleChoiceRefs: Set(results.map { QuestionRef.key($0.questionRef) })
        )

        XCTAssertEqual(canvas.count, 1, "Four crowded one-mark answers merge on the canvas")
        XCTAssertEqual(exported.count, 1, "The merged run draws one box in the PDF too")

        let box = try XCTUnwrap(exported.first)
        XCTAssertEqual(box.label, "1–4")
        XCTAssertNil(box.score, "A merged run prints its total, never a single question's score")
        XCTAssertEqual(try XCTUnwrap(box.mergedAwarded), 4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(box.mergedTotal), 4, accuracy: 0.001)
    }

    func testManualGroupAndMoveUseTheSameClassLayoutForEachStudentsPDF() throws {
        let assignment = Assignment(title: "Written assignment", maxTotal: 6)
        let position = CGPoint(x: 0.35, y: 0.54)
        let frame = CGRect(x: position.x - 0.03, y: position.y - 0.02, width: 0.06, height: 0.04)
        let refs = ["1", "3"]
        let groupKey = ScoreBoxGroup.positionKey(for: refs)
        assignment.scoreBoxLayouts = [
            0: ScoreBoxCustomization(groups: [refs], groupFrames: [groupKey: frame])
        ]

        for student in ["First", "Second"] {
            let submission = Submission(studentName: student, originalFilename: "paper.pdf", localPdfRelativePath: "")
            submission.pages = [SubmissionPage(pageIndex: 0, imageRelativePath: "", width: 100, height: 140)]
            submission.results = crowdedResults().filter { refs.contains($0.questionRef) }
            submission.results[0].maxMark = 4
            let box = try XCTUnwrap(ExportService.makeMarkedPDFJob(for: submission, assignment: assignment)?.pages.first?.boxes.first)
            XCTAssertEqual(box.rect.midX, position.x, accuracy: 0.001)
            XCTAssertEqual(box.rect.midY, position.y, accuracy: 0.001)
            XCTAssertEqual(box.label, "1, 3")
            XCTAssertEqual(box.mergedAwarded, 2)
            XCTAssertEqual(box.mergedTotal, 5)
        }
    }

    /// The regression itself: the old export passed no blocks, so it laid the
    /// boxes out at the ideal size even when print left only a sliver.
    func testASqueezedMarginShrinksTheBoxInsteadOfUsingTheIdealSquare() throws {
        let results = crowdedResults()
        let blocks = tightBlocks()

        let exported = ExportService.scoreBoxesForExport(
            results: results,
            blocks: blocks,
            pageAspect: pageAspect,
            multipleChoiceRefs: Set(results.map { QuestionRef.key($0.questionRef) })
        )
        let ideal = ScoreBox.sizeForMargin(blocks: [], margin: .right, pageAspect: pageAspect)

        let box = try XCTUnwrap(exported.first)
        XCTAssertLessThan(
            box.rect.width, ideal.width,
            "The PDF must use the canvas's shrunken square, not the ideal one"
        )
    }
}
