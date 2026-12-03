import Foundation

/// Compares Gemini's reading of a selected option against the confirmed rubric.
enum MultipleChoiceMarker {
    /// The scheme's key, for the questions that have one.
    ///
    /// A key is one letter and no more: "B" qualifies, "B — because the
    /// licence forbids redistribution" does not, because that is a written
    /// answer wearing a letter.
    static func key(from rubric: [ExtractedQuestion]) -> [String: Character] {
        var keys: [String: Character] = [:]
        for question in rubric {
            // A row the extractor declared short-answer is never compared as a
            // letter, even when it is worth one mark and its key happens to be
            // a capital — a Chinese 「試舉一例。1分」 whose scheme answer is the
            // letter labelling a diagram looks exactly like a multiple-choice
            // row to the old heuristic.
            guard question.questionKind != .shortAnswer else { continue }

            // A declared key is authoritative at any mark: the extractor has
            // already decided that row is a letter comparison, and a scheme
            // that names it may still print the explanation beside it. Without
            // one, the old rule stands — one mark and a one-letter answer —
            // so every rubric written before the field existed keys the same.
            let declared = question.answerKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let keyLetter: Character?
            if question.questionKind == .multipleChoice {
                // Declared choice, key in prose or absent: the row still
                // compares a letter, so fall back to its printed answer.
                keyLetter = letter(in: declared) ?? letter(in: question.modelAnswer)
            } else if !declared.isEmpty {
                keyLetter = letter(in: declared)
            } else if question.maxMark <= 1.001 {
                keyLetter = letter(in: question.modelAnswer)
            } else {
                keyLetter = nil
            }
            guard let keyLetter else { continue }
            keys[QuestionRef.key(question.questionRef)] = keyLetter
        }
        return keys
    }

    /// The one option letter a string commits to, or nil when it commits to
    /// none.
    ///
    /// This is the same rule `key(from:)` applies to a scheme's model answer,
    /// exposed so the import can store a declared key as the single letter the
    /// marker will compare. One implementation means a form the scheme accepts
    /// — `(B)`, `Ｂ`, `答案：C`, `Ans: b` — is a form the import accepts too.
    static func letter(in text: String) -> Character? {
        var body = text
            .precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        body = strippingKeyLabels(body)

        // Leading punctuation before the letter — "(", "「", a space. A CJK
        // character stops the scan instead of being skipped: the only CJK that
        // may sit in front of a key is a label, and that is already gone.
        var index = body.startIndex
        while index < body.endIndex {
            let character = body[index]
            if character.isASCII, character.isLetter || character.isNumber { break }
            if !character.isASCII { return nil }
            index = body.index(after: index)
        }
        guard index < body.endIndex else { return nil }
        let letter = body[index]
        guard optionLetters.contains(letter) else { return nil }

        // What follows decides whether this is a key or the first letter of a
        // word: "B - reason" is a key, "BECAUSE" is not.
        let rest = body[body.index(after: index)...].drop(while: { $0 == " " })
        guard let next = rest.first else { return letter }
        return trailingPunctuation.contains(next) ? letter : nil
    }

    /// Removes the label a scheme writes in front of a key — 「答案」,
    /// 「正確答案為」, 「選」, "Ans", "Answer", "Key" — and the separator it
    /// leaves behind.
    ///
    /// Only a prefix is removed. A label after the letter is part of the
    /// explanation, and removing it would turn an answer's prose into a key.
    private static func strippingKeyLabels(_ text: String) -> String {
        // Longest first, so 「正確答案為」 is not read as 「正確答案」 + 「為」.
        let labels = ["正確答案為", "正確答案", "ANSWER", "答案", "ANS", "KEY", "選"]
        let separators = "：:＝=為是.、,，-–—"
        var body = text
        var progressed = true
        while progressed {
            progressed = false
            for label in labels where body.hasPrefix(label) {
                body.removeFirst(label.count)
                progressed = true
                break
            }
            while let first = body.first, separators.contains(first) || first == " " {
                body.removeFirst()
                progressed = true
            }
        }
        return body
    }

    static func apply(
        to output: MarkingOutput,
        rubric: [ExtractedQuestion],
        feedbackLanguage: PaperLanguage = .english
    ) -> MarkingOutput {
        let keys = key(from: rubric)
        guard !keys.isEmpty else { return output }
        let maximums = Dictionary(
            rubric.map { (QuestionRef.key($0.questionRef), $0.maxMark) },
            uniquingKeysWith: { first, _ in first }
        )
        let questions = output.questions.map { marked -> MarkedQuestion in
            let ref = QuestionRef.key(marked.questionRef)
            guard let keyLetter = keys[ref],
                  let maxMark = maximums[ref],
                  let selection = marked.selectedOption
            else { return marked }
            let option = selection.precomposedStringWithCompatibilityMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let chosen = option.count == 1 ? option.first : nil
            let validChoice = chosen.flatMap { optionLetters.contains($0) ? $0 : nil }

            let feedback: String
            if let validChoice {
                feedback = validChoice == keyLetter
                    ? correctFeedback(validChoice, language: feedbackLanguage)
                    : wrongFeedback(validChoice, key: keyLetter, language: feedbackLanguage)
            } else {
                feedback = marked.feedback
            }
            return MarkedQuestion(
                questionRef: marked.questionRef,
                pageIndex: marked.pageIndex,
                anchorX: marked.anchorX,
                anchorY: marked.anchorY,
                awardedMark: validChoice == keyLetter ? maxMark : 0,
                maxMark: maxMark,
                feedback: feedback,
                confidence: validChoice == nil ? "low" : marked.confidence,
                selectedOption: selection
            )
        }
        return MarkingOutput(questions: questions, overallComment: output.overallComment)
    }

    /// The line printed beside a correct answer.
    ///
    /// English keeps its exact wording — the paper, the tests and every past
    /// marked sheet use these two sentences, so changing them is a data change
    /// rather than a translation. The Chinese pairs say the same thing in the
    /// script the paper is set in, so a 繁體 class does not get a 简体 comment.
    private static func correctFeedback(_ chosen: Character, language: PaperLanguage) -> String {
        switch language {
        case .english:
            "Chose \(chosen) — the key answer, full mark."
        case .traditionalChinese:
            "選 \(chosen)，正確答案。"
        case .simplifiedChinese:
            "选 \(chosen)，正确答案。"
        }
    }

    /// The line printed beside a wrong answer: the letter the student chose
    /// and the key it should have been.
    private static func wrongFeedback(
        _ chosen: Character,
        key: Character,
        language: PaperLanguage
    ) -> String {
        switch language {
        case .english:
            "Chose \(chosen); the key is \(key)."
        case .traditionalChinese:
            "選 \(chosen)；正確答案為 \(key)。"
        case .simplifiedChinese:
            "选 \(chosen)；正确答案为 \(key)。"
        }
    }

    // MARK: - Small pieces

    /// The option letters the app can compare. A Chinese MC paper is A–D;
    /// E stays in the set only because an English paper may print a fifth
    /// option, and a scheme that never uses E can never match one.
    private static let optionLetters = "ABCDE"

    /// True when this question is multiple choice by the app's own rule: one
    /// mark, and the scheme's answer is a single letter. The margin groups a
    /// run only when every member answers this test — a column of one-mark
    /// written answers is left alone however cramped it looks.
    static func isMultipleChoice(modelAnswer: String, maxMark: Double) -> Bool {
        maxMark <= 1.001 && letter(in: modelAnswer) != nil
    }

    /// True when the marker should treat this rubric row as a letter
    /// comparison. A declared kind decides outright; `auto` falls back to the
    /// one-mark, one-letter rule so older rubrics keep marking as they did.
    static func isMultipleChoice(_ question: ExtractedQuestion) -> Bool {
        switch question.questionKind {
        case .multipleChoice: true
        case .shortAnswer: false
        case .auto: isMultipleChoice(modelAnswer: question.modelAnswer, maxMark: question.maxMark)
        }
    }

    /// The MCQ refs in a rubric, keyed the way results key them.
    ///
    /// The declared kind wins over the heuristic in both directions: a
    /// `shortAnswer` stays out even when it is one mark and happens to end in
    /// a capital, and a `multipleChoice` joins in even when the scheme writes
    /// the key in prose rather than as a bare letter.
    static func multipleChoiceRefs(in specs: [QuestionSpec]) -> Set<String> {
        Set(specs.compactMap { spec in
            let isChoice: Bool
            switch spec.questionKind {
            case .multipleChoice:
                isChoice = true
            case .shortAnswer:
                isChoice = false
            case .auto:
                isChoice = !spec.answerKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || isMultipleChoice(modelAnswer: spec.modelAnswer, maxMark: spec.maxMark)
            }
            return isChoice ? QuestionRef.key(spec.questionRef) : nil
        })
    }

    /// Punctuation that may follow a key letter: `B)`, `B.`, `B —`, `B：`,
    /// and the closing bracket or quote a scheme wraps it in.
    private static let trailingPunctuation = "-–—:.,)；，。、：）]｝}」』】"

}
