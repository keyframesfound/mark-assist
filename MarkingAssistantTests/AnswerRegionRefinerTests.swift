import XCTest
@testable import MarkingAssistant

/// The vision pass finds where an answer starts and guesses where it stops.
/// These pin the page's own rules for the end of the box, so a long answer is
/// never left half-highlighted and a short one never swallows the next
/// question.
final class AnswerRegionRefinerTests: XCTestCase {
    private func region(
        _ ref: String = "16(a)",
        questionY: Double = 0.30,
        answerY: Double = 0.36,
        answerH: Double = 0.10
    ) -> QuestionRegion {
        QuestionRegion(
            questionRef: ref,
            questionBox: NormalizedBox(x: 0.08, y: questionY, w: 0.84, h: 0.03),
            answerBox: NormalizedBox(x: 0.08, y: answerY, w: 0.83, h: answerH)
        )
    }

    private func line(_ y: Double, height: Double = 0.02) -> OCRTextBlock {
        OCRTextBlock(text: "line", x: 0.08, y: y, width: 0.8, height: height)
    }

    func testAnswerGrowsToTheLastRecognisedLine() {
        // Detection stopped a line early at 0.435; the writing runs to 0.484.
        let refined = AnswerRegionRefiner.refine(
            [region(answerY: 0.36, answerH: 0.075)],
            ocrBlocks: [line(0.365), line(0.39), line(0.415), line(0.44), line(0.464)]
        )

        XCTAssertEqual(refined[0].answerBox.maxY, 0.488, accuracy: 0.0001,
                       "The last handwriting line must be inside the box")
        XCTAssertEqual(refined[0].answerBox.minY, 0.36, accuracy: 0.0001,
                       "Growing must not move the answer's start")
    }

    func testAnswerStopsBeforeTheNextQuestion() {
        // 17(d) on the Unit E paper: the box ran into 17(e)'s printed line.
        let regions = [
            region("17(d)", questionY: 0.516, answerY: 0.553, answerH: 0.100),
            region("17(e)", questionY: 0.647, answerY: 0.688, answerH: 0.06),
        ]
        let refined = AnswerRegionRefiner.refine(regions)
        let answer = refined.first { $0.questionRef == "17(d)" }!.answerBox

        XCTAssertEqual(answer.maxY, 0.641, accuracy: 0.0001,
                       "A box must stop clear of the next printed question")
    }

    func testATrimKeepsAtLeastOneLine() {
        let regions = [
            region("1", questionY: 0.10, answerY: 0.128, answerH: 0.004),
            region("2", questionY: 0.135, answerY: 0.16, answerH: 0.02),
        ]
        let refined = AnswerRegionRefiner.refine(regions)
        let answer = refined.first { $0.questionRef == "1" }!.answerBox

        XCTAssertGreaterThanOrEqual(answer.h, 0.012, "A trim must leave a readable box")
    }

    func testMultipleChoiceRowMatesAreLeftAlone() {
        let regions = [
            QuestionRegion(
                questionRef: "1",
                questionBox: NormalizedBox(x: 0.089, y: 0.106, w: 0.02, h: 0.021),
                answerBox: NormalizedBox(x: 0.109, y: 0.106, w: 0.045, h: 0.028)
            ),
            QuestionRegion(
                questionRef: "2",
                questionBox: NormalizedBox(x: 0.172, y: 0.106, w: 0.02, h: 0.021),
                answerBox: NormalizedBox(x: 0.192, y: 0.106, w: 0.045, h: 0.028)
            ),
        ]
        let refined = AnswerRegionRefiner.refine(regions)

        for original in regions {
            let answer = refined.first { $0.questionRef == original.questionRef }!.answerBox
            XCTAssertEqual(answer, original.answerBox,
                           "A tick box that already matches the grid is not resized")
        }
    }

    func testPrintedQuestionTextAboveTheAnswerIsIgnored() {
        let refined = AnswerRegionRefiner.refine(
            [region(answerY: 0.36, answerH: 0.05)],
            ocrBlocks: [line(0.30), line(0.34)]
        )
        XCTAssertEqual(refined[0].answerBox.maxY, 0.41, accuracy: 0.0001,
                       "Only lines inside the answer's band can move its end")
    }

    func testAPrintedHeadingBelowATickDoesNotExtendTheBox() {
        // 15 on the Unit E paper: a multiple-choice tick, then the Section B
        // heading and question 16. The tick must not grow over the heading.
        let regions = [
            region("15", questionY: 0.139, answerY: 0.139, answerH: 0.028),
            region("16(a)", questionY: 0.353, answerY: 0.353, answerH: 0.134),
        ]
        let refined = AnswerRegionRefiner.refine(
            regions,
            ocrBlocks: [line(0.196, height: 0.012), line(0.213, height: 0.012), line(0.231, height: 0.012)]
        )
        let answer = refined.first { $0.questionRef == "15" }!.answerBox

        XCTAssertEqual(answer.maxY, 0.167, accuracy: 0.0001,
                       "Printed text below a tick is not the student's answer")
    }

    func testTheLastAnswerStopsAtItsOwnLastLineNotTheFooter() {
        // 17(e): the box ends at 0.749; the page footer is far below.
        let refined = AnswerRegionRefiner.refine(
            [region("17(e)", questionY: 0.647, answerY: 0.688, answerH: 0.061)],
            ocrBlocks: [line(0.70), line(0.73), line(0.946, height: 0.02)]
        )
        let answer = refined[0].answerBox

        XCTAssertEqual(answer.maxY, 0.754, accuracy: 0.0001,
                       "The footer must not stretch the answer box")
    }

    func testABoxThatSwallowedTheSectionBelowIsTrimmedBack() {
        // A stored box from the first refiner build ran from 16(a) to the page
        // footer. The recognised writing ends at 0.836.
        let refined = AnswerRegionRefiner.refine(
            [region("16(a)", questionY: 0.30, answerY: 0.353, answerH: 0.617)],
            ocrBlocks: [line(0.365), line(0.39), line(0.414), line(0.433), line(0.454), line(0.481), line(0.816)]
        )
        XCTAssertEqual(refined[0].answerBox.maxY, 0.505, accuracy: 0.0001,
                       "The box must end with the writing, not the footer")
    }

    func testAWideBoxIsTrimmedToTheWrittenWords() {
        // The report this fixes: on a paper indented from the left margin the
        // pass framed the whole line — from the paper's edge to the printed
        // margin — for a two-word answer. Only the writing should be framed.
        let refined = AnswerRegionRefiner.refine(
            [
                QuestionRegion(
                    questionRef: "D1(a)",
                    questionBox: NormalizedBox(x: 0.145, y: 0.064, w: 0.70, h: 0.024),
                    answerBox: NormalizedBox(x: 0.17, y: 0.092, w: 0.68, h: 0.026)
                )
            ],
            ocrBlocks: [
                OCRTextBlock(text: "validictates leat", x: 0.182, y: 0.099, width: 0.128, height: 0.015)
            ]
        )

        let answer = refined[0].answerBox
        XCTAssertEqual(answer.minX, 0.178, accuracy: 0.0001,
                       "The box starts at the first stroke")
        XCTAssertEqual(answer.maxX, 0.314, accuracy: 0.0001,
                       "and ends at the last one, not at the printed margin")
    }

    func testAQuestionLineBelowALongAnswerDoesNotExtendTheBox() {
        // D1(b)(iii) runs to two written lines; the next printed question
        // starts just under them and must not be swallowed. Its line begins
        // further left than anything the student wrote.
        let refined = AnswerRegionRefiner.refine(
            [
                QuestionRegion(
                    questionRef: "D1(b)(iii)",
                    questionBox: NormalizedBox(x: 0.145, y: 0.292, w: 0.66, h: 0.025),
                    answerBox: NormalizedBox(x: 0.17, y: 0.33, w: 0.70, h: 0.105)
                )
            ],
            ocrBlocks: [
                OCRTextBlock(text: "It's important", x: 0.185, y: 0.338, width: 0.244, height: 0.021),
                OCRTextBlock(text: "prove that", x: 0.185, y: 0.371, width: 0.094, height: 0.015),
                OCRTextBlock(text: "(c) Leaf A is removed", x: 0.146, y: 0.399, width: 0.708, height: 0.018)
            ]
        )

        XCTAssertEqual(refined[0].answerBox.maxY, 0.390, accuracy: 0.0001,
                       "The box ends with the writing, not over the next question")
    }

    func testWritingThatGrazesTheNextQuestionStopsAtIt() {
        // 16(a) on the Unit E worksheet: six written lines, the last one
        // touching the printed "(b)" line below it. That line is the answer's.
        let regions = [
            QuestionRegion(
                questionRef: "16(a)",
                questionBox: NormalizedBox(x: 0.08, y: 0.315, w: 0.84, h: 0.05),
                answerBox: NormalizedBox(x: 0.084, y: 0.365, w: 0.85, h: 0.121)
            ),
            QuestionRegion(
                questionRef: "16(b)",
                questionBox: NormalizedBox(x: 0.08, y: 0.492, w: 0.84, h: 0.045),
                answerBox: NormalizedBox(x: 0.09, y: 0.535, w: 0.8, h: 0.074)
            ),
        ]
        let refined = AnswerRegionRefiner.refine(
            regions,
            ocrBlocks: [
                line(0.366, height: 0.026), line(0.390, height: 0.030),
                line(0.414, height: 0.022), line(0.433, height: 0.028),
                line(0.454, height: 0.034), line(0.481, height: 0.024),
                line(0.498, height: 0.022), line(0.521, height: 0.016),
            ]
        )
        let answer = refined.first { $0.questionRef == "16(a)" }!.answerBox

        XCTAssertEqual(answer.maxY, 0.489, accuracy: 0.0001,
                       "The box stops at the printed line instead of crossing it")
    }

    func testWritingThatRunsIntoTheNextQuestionStopsAtItsLine() {
        // 17(a) on the worksheet: the student's third line is written across
        // the printed "(b) State ONE benefit ..." line. The outline must stop
        // above that question, not enclose it.
        let regions = [
            QuestionRegion(
                questionRef: "17(a)",
                questionBox: NormalizedBox(x: 0.075, y: 0.198, w: 0.82, h: 0.031),
                answerBox: NormalizedBox(x: 0.089, y: 0.237, w: 0.794, h: 0.075)
            ),
            QuestionRegion(
                questionRef: "17(b)",
                questionBox: NormalizedBox(x: 0.075, y: 0.318, w: 0.82, h: 0.034),
                answerBox: NormalizedBox(x: 0.075, y: 0.349, w: 0.684, h: 0.079)
            ),
        ]
        let refined = AnswerRegionRefiner.refine(
            regions,
            ocrBlocks: [
                line(0.248, height: 0.026), line(0.268, height: 0.037),
                // The overflow line: it starts above the (b) line and runs past it.
                line(0.289, height: 0.041),
            ]
        )
        let answer = refined.first { $0.questionRef == "17(a)" }!.answerBox

        XCTAssertEqual(answer.maxY, 0.315, accuracy: 0.0001,
                       "The outline stops above '(b) State ONE benefit'")
    }

    func testEveryRegionSurvivesTheRefinement() {
        let regions = (0..<5).map { index in
            region("\(index)", questionY: 0.1 * Double(index), answerY: 0.1 * Double(index) + 0.04)
        }
        let refined = AnswerRegionRefiner.refine(regions)
        XCTAssertEqual(Set(refined.map(\.questionRef)), Set(regions.map(\.questionRef)))
    }

    func testQuestionInAnotherColumnDoesNotCutOffTheAnswer() throws {
        let answer = QuestionRegion(
            questionRef: "1",
            questionBox: NormalizedBox(x: 0.05, y: 0.20, w: 0.37, h: 0.03),
            answerBox: NormalizedBox(x: 0.12, y: 0.25, w: 0.30, h: 0.14)
        )
        let rightColumn = QuestionRegion(
            questionRef: "2",
            questionBox: NormalizedBox(x: 0.55, y: 0.31, w: 0.37, h: 0.03),
            answerBox: NormalizedBox(x: 0.55, y: 0.35, w: 0.37, h: 0.05)
        )
        let nextQuestion = QuestionRegion(
            questionRef: "3",
            questionBox: NormalizedBox(x: 0.05, y: 0.38, w: 0.37, h: 0.03),
            answerBox: NormalizedBox(x: 0.12, y: 0.42, w: 0.30, h: 0.05)
        )

        let resolved = AnswerRegionRefiner.refine([rightColumn, nextQuestion, answer])
        let box = try XCTUnwrap(resolved.first { $0.questionRef == "1" }?.answerBox)
        XCTAssertEqual(box.maxY, nextQuestion.questionBox.minY - AnswerRegionRefiner.gap, accuracy: 0.0001)
    }
}
