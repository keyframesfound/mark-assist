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
        feedback: String = "Model sentence.",
        selectedOption: String? = nil
    ) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: 0,
            anchorX: 0.8,
            anchorY: 0.2,
            awardedMark: awarded,
            maxMark: maxMark,
            feedback: feedback,
            confidence: "medium",
            selectedOption: selectedOption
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

    func testAChineseSchemeLabelsItsKey() {
        // A Chinese scheme prints the key after a label, not alone:
        // 「答案：C」, 「正確答案為 B」, 「選 D，因為…」. All three commit to one
        // letter. Swift counts CJK ideographs as letters, so the old trim
        // stopped at 答 and the whole MC section silently lost its key.
        let rubric = [
            question("1", modelAnswer: "答案：C"),
            question("2", modelAnswer: "正確答案為 B"),
            question("3", modelAnswer: "選 D，因為水的沸點是100度"),
            // Full-width letter and colon, as a Chinese PDF exports them.
            question("4", modelAnswer: "答案：Ｃ"),
        ]
        XCTAssertEqual(
            MultipleChoiceMarker.key(from: rubric),
            ["1": "C", "2": "B", "3": "D", "4": "C"]
        )
    }

    func testAChineseSentenceIsNotAKey() {
        // A written answer in Chinese that happens to contain a stray option
        // letter is still a written answer.
        let rubric = [
            question("5", modelAnswer: "水在100度沸騰，A是錯的"),
            question("6", modelAnswer: "答案是水"),
        ]
        XCTAssertTrue(MultipleChoiceMarker.key(from: rubric).isEmpty)
    }

    func testThePromptClassifiesLegacyChoiceRowsUsingTheSameKeyAsTheScorer() throws {
        var legacy = question("1", modelAnswer: "答案：Ｃ")
        legacy.questionKindRaw = "auto"
        let prompt = AIMarkingPrompts.marking(
            studentPages: [], layoutMode: "on_worksheet", rubric: [legacy], profileMarkdown: "",
            feedbackLanguage: "English", studentName: "Fixture", paperLanguage: .english
        )
        let json = try XCTUnwrap(prompt.cachedPrefix.split(separator: "\n").last)
        let encoded = try JSONDecoder().decode([ExtractedQuestion].self, from: Data(json.utf8))
        XCTAssertEqual(encoded.first?.questionKind, .multipleChoice)

        let output = MarkingOutput(questions: [marked("1", awarded: 0, selectedOption: "C")], overallComment: "")
        XCTAssertEqual(MultipleChoiceMarker.apply(to: output, rubric: [legacy]).questions.first?.awardedMark, 1)
    }

    // MARK: - The mark

    func testTheRightLetterIsFullMarksAndTheWrongOneIsZero() {
        let rubric = [question("1", modelAnswer: "B"), question("2", modelAnswer: "D")]
        let output = MarkingOutput(
            questions: [marked("1", awarded: 1, selectedOption: "C"), marked("2", awarded: 1, selectedOption: "Ｄ")],
            overallComment: "Good."
        )
        let result = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric
        )
        XCTAssertEqual(result.questions[0].awardedMark, 0, "C against a key of B is wrong")
        XCTAssertEqual(result.questions[0].feedback, "Chose C; the key is B.")
        XCTAssertEqual(result.questions[1].awardedMark, 1)
        XCTAssertEqual(result.questions[1].feedback, "Chose D — the key answer, full mark.")
        XCTAssertEqual(result.questions[1].confidence, "medium")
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
        let output = MarkingOutput(questions: [marked("1.", awarded: 1, selectedOption: "C")], overallComment: "")
        let result = MultipleChoiceMarker.apply(to: output, rubric: rubric)
        XCTAssertEqual(result.questions[0].awardedMark, 0)
        XCTAssertEqual(result.questions[0].feedback, "Chose C; the key is B.")
    }

    func testAWrittenQuestionIsLeftToTheModel() {
        let rubric = [question("16(a)", modelAnswer: "Eye strain — anti-glare screen.", maxMark: 6)]
        let output = MarkingOutput(
            questions: [marked("16(a)", awarded: 4, maxMark: 6, feedback: "Missing the second problem.")],
            overallComment: ""
        )
        let result = MultipleChoiceMarker.apply(to: output, rubric: rubric)
        XCTAssertEqual(result.questions[0].awardedMark, 4)
        XCTAssertEqual(result.questions[0].feedback, "Missing the second problem.")
    }

    func testLegacyResultsWithoutASelectionKeepTheirMark() {
        let rubric = [question("7", modelAnswer: "C")]
        let output = MarkingOutput(questions: [marked("7", awarded: 1)], overallComment: "")
        let result = MultipleChoiceMarker.apply(to: output, rubric: rubric)
        XCTAssertEqual(result.questions[0].awardedMark, 1)
        XCTAssertEqual(result.questions[0].feedback, "Model sentence.")
    }

    func testABlankOrAmbiguousSelectionEarnsZeroAndKeepsTheFeedback() {
        let rubric = [question("5", modelAnswer: "B")]
        for selection in ["", "A/B"] {
            let output = MarkingOutput(
                questions: [marked("5", awarded: 1, selectedOption: selection)],
                overallComment: ""
            )
            let result = MultipleChoiceMarker.apply(to: output, rubric: rubric)
            XCTAssertEqual(result.questions[0].awardedMark, 0)
            XCTAssertEqual(result.questions[0].confidence, "low")
            XCTAssertEqual(result.questions[0].feedback, "Model sentence.")
        }
    }
}
