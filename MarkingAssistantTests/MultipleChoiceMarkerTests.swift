import XCTest
@testable import MarkingAssistant

/// Section A is a third of the marks and the model is weakest at it: one
/// character, read from a photograph. These pin the exact comparison that
/// replaces the model's guess — and the guards that keep it from firing when
/// the evidence is thin.
final class MultipleChoiceMarkerTests: XCTestCase {

    private func question(
        _ ref: String,
        modelAnswer: String,
        maxMark: Double = 1
    ) -> ExtractedQuestion {
        ExtractedQuestion(
            questionRef: ref,
            blankPageIndex: 0,
            anchorX: 0.8,
            anchorY: 0.2,
            questionText: "Question \(ref)",
            markingCriteria: "1A for \(modelAnswer)",
            modelAnswer: modelAnswer,
            maxMark: maxMark
        )
    }

    private func marked(
        _ ref: String,
        awarded: Double,
        maxMark: Double = 1,
        feedback: String = "Model sentence."
    ) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: 0,
            anchorX: 0.8,
            anchorY: 0.2,
            awardedMark: awarded,
            maxMark: maxMark,
            feedback: feedback,
            confidence: "medium"
        )
    }

    // MARK: - The key

    func testOnlyOneLetterKeysCount() {
        let rubric = [
            question("1", modelAnswer: "B"),
            // A key with its reason is still a key.
            question("2", modelAnswer: "B — because the licence forbids redistribution"),
            // Two marks is not a multiple-choice question.
            question("3", modelAnswer: "D", maxMark: 2),
            // Schemes bracket their keys as often as not.
            question("4", modelAnswer: "(c)"),
        ]
        let keys = MultipleChoiceMarker.key(from: rubric)
        XCTAssertEqual(keys, ["1": "B", "2": "B", "4": "C"])
    }

    // MARK: - The answer

    func testAGridTableIsReadCellByCell() {
        let transcript = """
        | 1. C | 2. D | 3. A | 4. C |
        | 11. B | 12. D | 13. A | 14. C |
        """
        let answers = MultipleChoiceMarker.answers(in: transcript)
        XCTAssertEqual(answers["1"], "C")
        XCTAssertEqual(answers["4"], "C")
        XCTAssertEqual(answers["11"], "B")
        XCTAssertEqual(answers["14"], "C")
    }

    func testTwoAnswersOnOneLineAreBothRead() {
        // Vision's own habit: "3. A 4.C" as one block.
        let answers = MultipleChoiceMarker.answers(in: "3. A 4.C")
        XCTAssertEqual(answers["3"], "A")
        XCTAssertEqual(answers["4"], "C")
    }

    func testAWrittenAnswerStartingWithACapitalIsNotAnOption() {
        // "1. CVS, the learner may suffer..." is 16(a)'s first line.
        let answers = MultipleChoiceMarker.answers(in: "1. CVS, the learner may suffer from eye strain")
        XCTAssertNil(answers["1"])
    }

    func testADuplicatedDigitIsNotAQuestionNumber() {
        // Vision read 15 as 115 on this paper.
        let answers = MultipleChoiceMarker.answers(in: "115. B")
        XCTAssertNil(answers["15"])
    }

    // MARK: - The mark

    func testTheRightLetterIsFullMarksAndTheWrongOneIsZero() {
        let rubric = [question("1", modelAnswer: "B"), question("2", modelAnswer: "D")]
        let output = MarkingOutput(
            questions: [marked("1", awarded: 1), marked("2", awarded: 1)],
            overallComment: "Good."
        )
        let result = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric,
            transcripts: ["| 1. C | 2. D |"]
        )
        XCTAssertEqual(result.questions[0].awardedMark, 0, "C against a key of B is wrong")
        XCTAssertEqual(result.questions[0].feedback, "Chose C; the key is B.")
        XCTAssertEqual(result.questions[1].awardedMark, 1)
        XCTAssertEqual(result.questions[1].feedback, "Chose D — the key answer, full mark.")
        XCTAssertEqual(result.questions[1].confidence, "high")
        XCTAssertEqual(result.overallComment, "Good.")
    }

    func testAKeyWithItsReasonIsStillAKey() {
        // The same scheme on two runs: once "B", once "B - Neutral wrists and
        // breaks reduce strain from repeated movements." Both commit to B.
        let rubric = [
            question("1", modelAnswer: "B"),
            question("2", modelAnswer: "B - Neutral wrists and breaks reduce strain"),
            question("3", modelAnswer: "D — Consistency and readable text"),
            question("4", modelAnswer: "C) Accessible text for assistive technology"),
        ]
        XCTAssertEqual(
            MultipleChoiceMarker.key(from: rubric),
            ["1": "B", "2": "B", "3": "D", "4": "C"]
        )
    }

    func testASentenceStartingWithAnOptionLetterIsNotAKey() {
        // "A computer needs a mouse." is a written one-mark answer.
        let rubric = [question("5", modelAnswer: "A computer needs a mouse and a screen")]
        XCTAssertTrue(MultipleChoiceMarker.key(from: rubric).isEmpty)
    }

    func testAModelRefIsMatchedInAnySpelling() {
        // The model echoes "1." while the rubric says "1"; the app treats the
        // two as one question everywhere else, so this pass must too.
        let rubric = [question("1", modelAnswer: "B")]
        let output = MarkingOutput(questions: [marked("1.", awarded: 1)], overallComment: "")
        let result = MultipleChoiceMarker.apply(to: output, rubric: rubric, transcripts: ["| 1. C |"])
        XCTAssertEqual(result.questions[0].awardedMark, 0)
        XCTAssertEqual(result.questions[0].feedback, "Chose C; the key is B.")
    }

    func testAWrittenQuestionIsLeftToTheModel() {
        let rubric = [question("16(a)", modelAnswer: "Eye strain — anti-glare screen.", maxMark: 6)]
        let output = MarkingOutput(
            questions: [marked("16(a)", awarded: 4, maxMark: 6, feedback: "Missing the second problem.")],
            overallComment: ""
        )
        let result = MultipleChoiceMarker.apply(to: output, rubric: rubric, transcripts: ["16(a) eye strain"])
        XCTAssertEqual(result.questions[0].awardedMark, 4)
        XCTAssertEqual(result.questions[0].feedback, "Missing the second problem.")
    }

    func testAnUnreadAnswerLeavesTheModelsMarkAlone() {
        let rubric = [question("7", modelAnswer: "C")]
        let output = MarkingOutput(questions: [marked("7", awarded: 1)], overallComment: "")
        let result = MultipleChoiceMarker.apply(to: output, rubric: rubric, transcripts: ["nothing here"])
        XCTAssertEqual(result.questions[0].awardedMark, 1)
        XCTAssertEqual(result.questions[0].feedback, "Model sentence.")
    }

    func testTwoReadingsThatDisagreeAreNotAResult() {
        // The same question read as C on one page and A on another: that is a
        // reason to keep the model's judgement, not to pick a favourite.
        let rubric = [question("5", modelAnswer: "B")]
        let output = MarkingOutput(questions: [marked("5", awarded: 1)], overallComment: "")
        let result = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric,
            transcripts: ["| 5. C |", "| 5. A |"]
        )
        XCTAssertEqual(result.questions[0].awardedMark, 1)
        XCTAssertEqual(result.questions[0].feedback, "Model sentence.")
    }
}
