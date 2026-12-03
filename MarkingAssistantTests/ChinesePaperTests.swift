import XCTest
@testable import MarkingAssistant

/// A Chinese paper is two problems at once: the text is in another script, and
/// half the marks are single letters. These pin the parts that decide a mark —
/// the declared key, the OCR scripts, the feedback language — and the
/// prompt wording that tells the marker how to read the rest.
final class ChinesePaperTests: XCTestCase {

    // MARK: - Helpers

    private func question(
        _ ref: String,
        modelAnswer: String = "",
        maxMark: Double = 1,
        kind: QuestionKind = .auto,
        answerKey: String? = nil
    ) -> ExtractedQuestion {
        ExtractedQuestion(
            questionRef: ref,
            blankPageIndex: 0,
            anchorX: 0.8,
            anchorY: 0.2,
            questionText: "第 \(ref) 題",
            markingCriteria: "1分：正確答案",
            modelAnswer: modelAnswer,
            maxMark: maxMark,
            questionKindRaw: kind == .auto ? nil : kind.rawValue,
            answerKey: answerKey
        )
    }

    private func marked(
        _ ref: String,
        awarded: Double,
        maxMark: Double = 1,
        selectedOption: String? = nil
    ) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: 0,
            anchorX: 0.8,
            anchorY: 0.2,
            awardedMark: awarded,
            maxMark: maxMark,
            feedback: "Model sentence.",
            confidence: "medium",
            selectedOption: selectedOption
        )
    }

    private func page(_ index: Int = 0) -> PagePayload {
        PagePayload(pageIndex: index, jpegBase64: "", ocrFullText: "", ocrBlocks: [])
    }

    // MARK: - Reading the paper

    func testTheTwoChineseScriptsAreNeverAskedForTogether() {
        // Vision treats zh-Hant and zh-Hans as competing models for the same
        // characters; asking for both is how a 繁體 paper comes back 简体.
        let traditional = PaperLanguage.traditionalChinese.ocrLanguages
        XCTAssertEqual(traditional.first, "zh-Hant")
        XCTAssertFalse(traditional.contains("zh-Hans"))

        let simplified = PaperLanguage.simplifiedChinese.ocrLanguages
        XCTAssertEqual(simplified.first, "zh-Hans")
        XCTAssertFalse(simplified.contains("zh-Hant"))

        // An English paper keeps the exact scripts it always used, so nothing
        // about an existing paper's OCR changes.
        XCTAssertEqual(PaperLanguage.english.ocrLanguages, ["en-US", "zh-Hant"])
    }

    func testAChinesePaperDefaultsItsFeedbackToItsOwnLanguage() {
        let traditional = Assignment(title: "中文卷", maxTotal: 40, paperLanguage: .traditionalChinese)
        XCTAssertEqual(traditional.effectiveFeedbackLanguage, .traditionalChinese)

        let simplified = Assignment(title: "中文卷", maxTotal: 40, paperLanguage: .simplifiedChinese)
        XCTAssertEqual(simplified.effectiveFeedbackLanguage, .simplifiedChinese)

        let english = Assignment(title: "Paper", maxTotal: 40)
        XCTAssertEqual(english.effectiveFeedbackLanguage, .english)
    }

    func testAnExplicitOverrideBeatsTheProfileAndThePaper() {
        let paper = Assignment(title: "中文卷", maxTotal: 40, paperLanguage: .traditionalChinese)
        paper.feedbackLanguageOverride = .english
        XCTAssertEqual(paper.effectiveFeedbackLanguage, .english)
    }

    // MARK: - The key

    func testADeclaredKeyIsHonouredAtAnyMark() {
        // A Chinese Section A row is still one letter, but the rubric now says
        // so explicitly — the old one-mark rule is a fallback, not the only way
        // in. This is what lets a scheme that prints 「答案：C」 be compared
        // instead of marked as prose.
        let rubric = [question("1", maxMark: 2, kind: .multipleChoice, answerKey: "答案：Ｃ")]
        XCTAssertEqual(MultipleChoiceMarker.key(from: rubric), ["1": "C"])
        XCTAssertTrue(MultipleChoiceMarker.isMultipleChoice(rubric[0]))
    }

    func testADeclaredShortAnswerIsNeverComparedAsALetter() {
        // One mark and a one-letter scheme answer used to mean "multiple
        // choice" by inference. A Chinese short question can look exactly like
        // that — 「試舉一例。1分」 with the key 「B」 for a diagram label — and
        // must still be marked against its 得分點.
        let rubric = [question("2", modelAnswer: "B", maxMark: 1, kind: .shortAnswer)]
        XCTAssertTrue(MultipleChoiceMarker.key(from: rubric).isEmpty)
        XCTAssertFalse(MultipleChoiceMarker.isMultipleChoice(rubric[0]))
    }

    func testAKeyIsALeadingTokenAndProseIsNot() {
        // The label is stripped; the letter still has to be the first thing
        // left. A one-mark written answer full of bracketed words used to be
        // readable as option E once the scan went looking anywhere in the
        // string — this is the guard that keeps that from marking a paper.
        XCTAssertNil(MultipleChoiceMarker.letter(in: "Wear a mask (e.g. N95)."))
        XCTAssertNil(MultipleChoiceMarker.letter(in: "See Fig. A."))
        XCTAssertNil(MultipleChoiceMarker.letter(in: "1M for a, 1A for b"))
        XCTAssertEqual(MultipleChoiceMarker.letter(in: "Ans: B"), "B")
        XCTAssertEqual(MultipleChoiceMarker.letter(in: "Answer: C"), "C")
    }

    func testAnAutoRowWhoseAnswerIsProseIsNotAKey() {
        let rubric = [question("4", modelAnswer: "Wear a mask (e.g. N95).")]
        XCTAssertTrue(MultipleChoiceMarker.key(from: rubric).isEmpty)
    }

    func testTheDeclaredKeyIsCopiedForwardToTheRubricRow() {
        XCTAssertEqual(MultipleChoiceMarker.letter(in: "答案：Ｃ"), "C")
        XCTAssertEqual(MultipleChoiceMarker.letter(in: "Ans: b"), "B")
        XCTAssertEqual(MultipleChoiceMarker.letter(in: "(E)"), "E")
        XCTAssertNil(MultipleChoiceMarker.letter(in: "1M, 1A"))
    }

    // MARK: - The mark

    func testAChinesePaperGetsItsOwnFeedbackLanguage() {
        let rubric = [question("1", kind: .multipleChoice, answerKey: "B")]
        let output = MarkingOutput(
            questions: [marked("1", awarded: 1, selectedOption: "C")],
            overallComment: ""
        )

        let traditional = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric,
            feedbackLanguage: .traditionalChinese
        )
        XCTAssertEqual(traditional.questions[0].awardedMark, 0)
        XCTAssertTrue(traditional.questions[0].feedback.contains("C"))
        XCTAssertTrue(traditional.questions[0].feedback.contains("B"))
        XCTAssertTrue(traditional.questions[0].feedback.contains("選"), "繁體 feedback, not English")
        XCTAssertFalse(traditional.questions[0].feedback.contains("Chose"))

        let simplified = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric,
            feedbackLanguage: .simplifiedChinese
        )
        XCTAssertTrue(simplified.questions[0].feedback.contains("选"), "简体 feedback, not 繁體")
    }

    func testAnEnglishPaperKeepsItsExactFeedback() {
        // The paper and every past marked sheet use these two sentences;
        // translating them for a Chinese paper must not have touched them.
        let rubric = [question("1", kind: .multipleChoice, answerKey: "B")]
        let output = MarkingOutput(questions: [marked("1", awarded: 1, selectedOption: "C")], overallComment: "")
        let result = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric,
            feedbackLanguage: .english
        )
        XCTAssertEqual(result.questions[0].feedback, "Chose C; the key is B.")
    }

    func testADeclaredKeyAtTwoMarksAwardsFullOrNothing() {
        let rubric = [question("3", maxMark: 2, kind: .multipleChoice, answerKey: "D")]
        let output = MarkingOutput(questions: [marked("3", awarded: 2, maxMark: 1, selectedOption: "D")], overallComment: "")
        let result = MultipleChoiceMarker.apply(
            to: output,
            rubric: rubric,
            feedbackLanguage: .english
        )
        XCTAssertEqual(result.questions[0].awardedMark, 2)

        let wrongOutput = MarkingOutput(
            questions: [marked("3", awarded: 2, maxMark: 2, selectedOption: "A")],
            overallComment: ""
        )
        let wrong = MultipleChoiceMarker.apply(
            to: wrongOutput,
            rubric: rubric,
            feedbackLanguage: .english
        )
        XCTAssertEqual(wrong.questions[0].awardedMark, 0)
    }

    // MARK: - Decoding

    func testAChineseRubricDecodesItsKindAndKey() throws {
        let json = """
        {"questions":[{"question_ref":"1","blank_page_index":0,"anchor_x":0.5,"anchor_y":0.5,
          "question_text":"下列哪項正確？","marking_criteria":"答案：C","model_answer":"答案：C",
          "max_mark":1,"question_kind":"multiple_choice","answer_key":"C"}]}
        """
        let decoded = try AIMarkingJSON.decode(SchemeExtraction.self, from: json)
        XCTAssertEqual(decoded.questions.count, 1)
        XCTAssertEqual(decoded.questions[0].questionKind, .multipleChoice)
        XCTAssertEqual(decoded.questions[0].answerKey, "C")
        XCTAssertEqual(decoded.questions[0].questionText, "下列哪項正確？")
    }

    func testARubricWrittenBeforeKindsExistedStillDecodes() throws {
        let json = """
        {"questions":[{"question_ref":"1(a)","blank_page_index":0,"anchor_x":0.5,"anchor_y":0.5,
          "question_text":"Q","marking_criteria":"1M, 1A","model_answer":"","max_mark":2}]}
        """
        let decoded = try AIMarkingJSON.decode(SchemeExtraction.self, from: json)
        XCTAssertEqual(decoded.questions[0].questionKind, .auto)
        XCTAssertNil(decoded.questions[0].answerKey)
    }

    // MARK: - What the marker is told

    func testTheSchemePromptAsksForTheKindAndReadsChineseMarks() {
        let prompt = AIMarkingPrompts.scheme(
            blankPages: [page()],
            schemePages: [page()],
            paperLanguage: .traditionalChinese
        )
        XCTAssertTrue(prompt.system.contains("question_kind"), "The extractor must declare the kind")
        XCTAssertTrue(prompt.system.contains("answer_key"))
        XCTAssertTrue(prompt.system.contains("分"), "「2分」 must be read as marks")
        XCTAssertTrue(prompt.system.contains("得分點"))
        XCTAssertTrue(prompt.system.contains("Traditional Chinese"))
        XCTAssertTrue(prompt.user.contains("Traditional Chinese"))
    }

    func testTheMarkingPromptCarriesTheChoiceRuleAndTheShortAnswerRule() {
        let prompt = AIMarkingPrompts.marking(
            studentPages: [page()],
            layoutMode: "on_worksheet",
            rubric: [question("1", kind: .multipleChoice, answerKey: "B")],
            profileMarkdown: "",
            feedbackLanguage: "zh-Hant",
            studentName: "陳大文",
            paperLanguage: .traditionalChinese
        )
        XCTAssertTrue(prompt.system.contains("MULTIPLE CHOICE"))
        XCTAssertTrue(prompt.system.contains("never method marks"))
        XCTAssertTrue(prompt.system.contains("marking point"), "Short answers are marked point by point")
        XCTAssertTrue(prompt.system.contains("Traditional and Simplified equivalents"))
        XCTAssertTrue(prompt.system.contains("Traditional Chinese"))
        XCTAssertTrue(prompt.cachedPrefix.contains("\"answer_key\":\"B\""), "The key travels in the rubric JSON")
        XCTAssertTrue(prompt.system.contains("Feedback language: zh-Hant"))
    }
}
