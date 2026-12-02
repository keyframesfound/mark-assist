import XCTest
@testable import MarkingAssistant

/// On a single-column paper the printed question number is where the question
/// starts. The model's idea of that vertical position is the unreliable part of
/// a detected region, and a box parked a question too high is exactly the
/// "mark beside the neighbouring answer" complaint.
final class QuestionRegionCorrectionTests: XCTestCase {

    private func block(_ text: String, y: Double, height: Double = 0.02) -> OCRTextBlock {
        OCRTextBlock(text: text, x: 0.06, y: y, width: 0.85, height: height)
    }

    private func region(ref: String, questionY: Double, answerY: Double) -> QuestionRegion {
        QuestionRegion(
            questionRef: ref,
            questionBox: NormalizedBox(x: 0.06, y: questionY, w: 0.85, h: 0.03),
            answerBox: NormalizedBox(x: 0.06, y: answerY, w: 0.85, h: 0.05)
        )
    }

    func testABoxFarFromItsPrintedLabelIsPulledOntoIt() {
        let regions = [region(ref: "2(a)", questionY: 0.52, answerY: 0.57)]
        let blocks = [block("2(a) A car travels 120 m in 8 s.", y: 0.20)]

        let fixed = QuestionRegionCorrection.apply(regions, ocrBlocks: blocks)

        XCTAssertEqual(fixed[0].questionBox.minY, 0.20, accuracy: 0.0001)
    }

    func testAnAnswerAboveItsCorrectedLabelIsLiftedBelowIt() {
        // The model put the question at 0.52 and the answer at 0.50 — the
        // answer is above the question, which cannot be.
        let regions = [region(ref: "2(b)", questionY: 0.52, answerY: 0.50)]
        let blocks = [block("2(b) The car then accelerates at", y: 0.30)]

        let fixed = QuestionRegionCorrection.apply(regions, ocrBlocks: blocks)

        XCTAssertGreaterThanOrEqual(
            fixed[0].answerBox.minY,
            fixed[0].questionBox.maxY,
            "the answer must start below the question it belongs to"
        )
    }

    func testAnAnswerAlreadyBelowKeepsItsPosition() {
        let regions = [region(ref: "2(c)", questionY: 0.30, answerY: 0.40)]
        let blocks = [block("2(c) Sketch what a distance-time", y: 0.30)]

        let fixed = QuestionRegionCorrection.apply(regions, ocrBlocks: blocks)

        XCTAssertEqual(fixed[0].answerBox.minY, 0.40, accuracy: 0.0001)
    }

    func testABoxWithinOneLineOfItsLabelIsLeftAlone() {
        let regions = [region(ref: "1(a)", questionY: 0.202, answerY: 0.25)]
        let blocks = [block("1(a) Name the gas released when", y: 0.20)]

        let fixed = QuestionRegionCorrection.apply(regions, ocrBlocks: blocks)

        XCTAssertEqual(fixed[0].questionBox.minY, 0.202, accuracy: 0.0001)
    }

    func testAQuestionWithNoPrintedLineIsLeftAlone() {
        let regions = [region(ref: "9(z)", questionY: 0.52, answerY: 0.57)]
        let blocks = [block("1(a) Name the gas released when", y: 0.20)]

        XCTAssertEqual(
            QuestionRegionCorrection.apply(regions, ocrBlocks: blocks),
            regions
        )
    }

    func testTheLabelIsTheTopmostLineCarryingThatRef() {
        let blocks = [
            block("something else entirely", y: 0.10),
            block("2(a) A car travels 120 m in 8 s.", y: 0.20),
            block("see question 2(a) again", y: 0.60),
        ]

        XCTAssertEqual(
            QuestionRegionCorrection.printedLabel(for: "2(a)", in: blocks)?.y,
            0.20
        )
    }

    func testAnEmptyPageChangesNothing() {
        let regions = [region(ref: "1(a)", questionY: 0.52, answerY: 0.57)]
        XCTAssertEqual(QuestionRegionCorrection.apply(regions, ocrBlocks: []), regions)
    }
}
