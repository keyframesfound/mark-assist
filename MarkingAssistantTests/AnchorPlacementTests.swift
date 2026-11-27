import XCTest
@testable import MarkingAssistant

/// Where a mark lands when the page has two columns, and when the model's
/// page guess is wrong. Both used to hand a question the neighbouring
/// column's answer, or the previous page's margin.
final class AnchorPlacementTests: XCTestCase {
    private func block(
        _ text: String,
        x: Double,
        y: Double,
        w: Double = 0.40,
        h: Double = 0.02
    ) -> OCRTextBlock {
        OCRTextBlock(text: text, x: x, y: y, width: w, height: h)
    }

    private func spec(_ ref: String, page: Int = 0) -> ExtractedQuestion {
        ExtractedQuestion(
            questionRef: ref,
            blankPageIndex: page,
            anchorX: 0.5,
            anchorY: 0.5,
            questionText: "",
            markingCriteria: "",
            modelAnswer: "",
            maxMark: 1
        )
    }

    private func marked(_ ref: String, page: Int = 0) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: page,
            anchorX: 0.5,
            anchorY: 0.5,
            awardedMark: 1,
            maxMark: 1,
            feedback: "",
            confidence: "high"
        )
    }

    private func page(_ index: Int, _ blocks: [OCRTextBlock]) -> OCRPageResult {
        OCRPageResult(
            pageIndex: index,
            blocks: blocks,
            fullText: "",
            meanConfidence: 0.9
        )
    }

    /// The reported bug: on a two-column paper the mark for a left-column
    /// question landed beside the right column's answer, because the zone ran
    /// down the whole page instead of down its own column.
    func testTwoColumnZoneKeepsTheMarkInItsOwnColumn() {
        let blocks = [
            block("1(a) Explain the CPU", x: 0.05, y: 0.10),
            block("The answer to 1(a)", x: 0.05, y: 0.20),
            block("1(b) Explain the RAM", x: 0.05, y: 0.50),
            block("1(d) Explain the SSD", x: 0.55, y: 0.10),
            block("A long answer to 1(d)", x: 0.55, y: 0.35),
            block("1(e) Explain the GPU", x: 0.55, y: 0.50)
        ]

        let placements = AnchorPlacementService.place(
            questions: [marked("1(a)")],
            rubric: [spec("1(a)"), spec("1(b)"), spec("1(d)")],
            ocrPages: [page(0, blocks)],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertLessThan(
            placements[0].anchorX,
            0.5,
            "The mark must stay in the left column, not trail 1(d)'s answer"
        )
        XCTAssertEqual(
            placements[0].anchorY,
            0.21,
            accuracy: 0.02,
            "The mark trails 1(a)'s answer, not the other column's last line"
        )
    }

    /// A wrong blank_page_index (or a 1-based page_index from the model) used
    /// to put a whole question's marks in the previous page's margin. If OCR
    /// finds the ref on exactly one page, that page wins.
    func testRefFoundOnAnotherPageBeatsThePageGuess() {
        let firstPage = [
            block("1(b) Explain the RAM", x: 0.05, y: 0.20),
            block("The answer to 1(b)", x: 0.05, y: 0.30)
        ]
        let secondPage = [
            block("1(a) Explain the CPU", x: 0.05, y: 0.10),
            block("The answer to 1(a)", x: 0.05, y: 0.20)
        ]

        let placements = AnchorPlacementService.place(
            questions: [marked("1(a)", page: 0)],
            rubric: [spec("1(a)", page: 0), spec("1(b)", page: 0)],
            ocrPages: [page(0, firstPage), page(1, secondPage)],
            pageCount: 2,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(
            placements[0].pageIndex,
            1,
            "OCR found 1(a) on page 2; the scheme's page guess was wrong"
        )
        XCTAssertEqual(placements[0].anchorY, 0.21, accuracy: 0.02)
    }

    func testModelBoxJumpingTheGutterIsRejected() {
        let question = NormalizedBox(x: 0.05, y: 0.10, w: 0.40, h: 0.04)
        let otherColumn = NormalizedBox(x: 0.55, y: 0.20, w: 0.40, h: 0.06)
        let ownColumn = NormalizedBox(x: 0.05, y: 0.18, w: 0.40, h: 0.06)
        let ocrBlocks = [
            OCRTextBlock(text: "1(a) Explain the CPU", x: 0.05, y: 0.10, width: 0.40, height: 0.02),
            OCRTextBlock(text: "The answer to 1(a)", x: 0.05, y: 0.18, width: 0.40, height: 0.02),
            OCRTextBlock(text: "1(b) Explain the RAM", x: 0.05, y: 0.50, width: 0.40, height: 0.02),
            OCRTextBlock(text: "1(d) Explain the SSD", x: 0.55, y: 0.10, width: 0.40, height: 0.02),
            OCRTextBlock(text: "The answer to 1(d)", x: 0.55, y: 0.25, width: 0.40, height: 0.02),
            OCRTextBlock(text: "1(e) Explain the GPU", x: 0.55, y: 0.50, width: 0.40, height: 0.02)
        ]

        // Geometry alone is no longer enough to catch this: a narrow printed
        // label and indented handwriting legitimately do not overlap. The
        // column check runs against the page's OCR in filterGrounded.
        XCTAssertTrue(
            QuestionRegion(
                questionRef: "1(a)",
                questionBox: question,
                answerBox: otherColumn
            ).isPlausible
        )
        XCTAssertTrue(
            QuestionRegion.filterGrounded(
                [QuestionRegion(questionRef: "1(a)", questionBox: question, answerBox: otherColumn)],
                ocrBlocks: ocrBlocks
            ).isEmpty,
            "An answer box in the other column frames the wrong question"
        )
        XCTAssertEqual(
            QuestionRegion.filterGrounded(
                [QuestionRegion(questionRef: "1(a)", questionBox: question, answerBox: ownColumn)],
                ocrBlocks: ocrBlocks
            ).count,
            1
        )
    }

    func testBandIgnoresTheNextQuestionInTheOtherColumn() {
        let own = QuestionRegion(
            questionRef: "1(a)",
            questionBox: NormalizedBox(x: 0.05, y: 0.10, w: 0.40, h: 0.04),
            answerBox: NormalizedBox(x: 0.05, y: 0.16, w: 0.40, h: 0.10)
        )
        let beside = QuestionRegion(
            questionRef: "1(d)",
            questionBox: NormalizedBox(x: 0.55, y: 0.12, w: 0.40, h: 0.04),
            answerBox: NormalizedBox(x: 0.55, y: 0.20, w: 0.40, h: 0.10)
        )

        let below = QuestionRegion(
            questionRef: "1(b)",
            questionBox: NormalizedBox(x: 0.05, y: 0.40, w: 0.40, h: 0.04),
            answerBox: NormalizedBox(x: 0.05, y: 0.46, w: 0.40, h: 0.10)
        )
        // Enough boxes to detect the gutter: three on each side.
        let fillers = [
            QuestionRegion(
                questionRef: "0(a)",
                questionBox: NormalizedBox(x: 0.05, y: 0.02, w: 0.40, h: 0.02),
                answerBox: NormalizedBox(x: 0.05, y: 0.03, w: 0.40, h: 0.02)
            ),
            QuestionRegion(
                questionRef: "0(b)",
                questionBox: NormalizedBox(x: 0.05, y: 0.05, w: 0.40, h: 0.02),
                answerBox: NormalizedBox(x: 0.05, y: 0.06, w: 0.40, h: 0.02)
            ),
            QuestionRegion(
                questionRef: "0(c)",
                questionBox: NormalizedBox(x: 0.55, y: 0.04, w: 0.40, h: 0.02),
                answerBox: NormalizedBox(x: 0.55, y: 0.05, w: 0.40, h: 0.02)
            ),
            QuestionRegion(
                questionRef: "0(d)",
                questionBox: NormalizedBox(x: 0.55, y: 0.06, w: 0.40, h: 0.02),
                answerBox: NormalizedBox(x: 0.55, y: 0.07, w: 0.40, h: 0.02)
            )
        ]

        // If the beside question were counted it would win at 0.12; the
        // below question is the only legitimate cap.
        XCTAssertEqual(
            CropBandCalculator.nextQuestionTop(
                for: "1(a)",
                in: [own, beside, below] + fillers
            ),
            0.40
        )
    }
}
