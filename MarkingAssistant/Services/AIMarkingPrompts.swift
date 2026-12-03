import Foundation

/// The instructions Gemini receives for each marking job.
enum AIMarkingPrompts {
    struct Prompt {
        let system: String
        var cachedPrefix: String = ""
        let user: String
    }

    // MARK: Job 1 — align the paper with its scheme

    static func scheme(
        blankPages: [PagePayload],
        schemePages: [PagePayload],
        paperLanguage: PaperLanguage
    ) -> Prompt {
        let system = """
        You align a question paper with its marking scheme. Return STRICT JSON only, no prose, \
        matching this schema: {"questions":[{"question_ref":"1(a)","blank_page_index":0,\
        "anchor_x":0.78,"anchor_y":0.32,"question_text":"…","marking_criteria":"1M for …, 1A for …",\
        "model_answer":"…","max_mark":2.0,"question_kind":"multiple_choice","answer_key":"B"}],\
        "clarification_questions":[{"id":"c1","question_ref":"1(a)","question":"…","context":"…",\
        "options":[{"id":"a","label":"…","detail":"…"},{"id":"b","label":"…","detail":"…"}],\
        "recommended_option_id":"a"}]}. \
        anchor_x/anchor_y are normalized 0–1 coordinates (top-left origin) of the question's \
        answer area on the blank paper. Extract EVERY question. Split total marks per question \
        from "(N marks)" text or the scheme. question_ref is the paper's own label written as \
        plain ASCII — letters, digits and brackets only, e.g. "1(a)" or "(c)". Never substitute \
        a symbol such as "©" for a letter. \
        This paper is set in \(paperLanguage.promptName): it is printed in that language and \
        may be handwritten in it, so read its text as \(paperLanguage.promptName). \
        question_kind is "multiple_choice" only when the printed paper shows lettered options \
        A–E (full-width Ａ–Ｅ and the forms "(A)", "A." and "A、" all count); every other \
        question is "short_answer". If the page is ambiguous, omit question_kind rather than \
        guessing — the app then falls back to its own one-mark, one-letter rule. answer_key is \
        the scheme's key for a multiple-choice \
        question, as ONE ASCII capital letter folded from full-width and stripped of any \
        label — "答案：C", "正確答案為 C", "選 D", "Ans: B" and "B — 因為…" each yield a \
        single letter. Omit answer_key for a short-answer question. Marks may print as \
        「(2分)」「2 分」「2分」 as well as "(2 marks)"; parse all of them. Keep question_text \
        and marking_criteria verbatim in the paper's language — never translate, never \
        romanise — and preserve the scheme's 得分點 wording and numbering in \
        marking_criteria. \
        CLARIFICATION QUESTIONS: After reviewing the paper and marking scheme, list up to 5 \
        high-impact questions in "clarification_questions" whenever you notice either (1) genuine \
        ambiguities, gaps, or conflicts in the marking scheme (such as unclear mark splits, \
        partial-credit rules, alternative valid answers, missing or ambiguous MC keys, or \
        paper/scheme mismatches) OR (2) important general grading preferences not explicitly \
        stated in the scheme (such as unit requirements, rounding/significant figures, spelling \
        strictness, or error-carried-forward policy). Return an empty array [] only if the scheme \
        and grading rules are already unambiguous. Write each question, context, and option in \
        \(paperLanguage.promptName). Set question_ref to the affected question (e.g. "2(b)") or \
        "" for paper-wide rules. Provide 2 to 4 concrete, mutually exclusive options per question, \
        with recommended_option_id set to the single option id you recommend as the best default. \
        Never include an "Other" option — the app always appends an "Other" free-text choice.
        """
        let user = """
        PAPER LANGUAGE: \(paperLanguage.promptName) — the paper is set in this language and may be handwritten in it.

        BLANK QUESTION PAPER (images + OCR coordinate map):
        \(MarkingPayload.ocrMap(for: blankPages))

        MARKING SCHEME (images + OCR coordinate map):
        \(MarkingPayload.ocrMap(for: schemePages))

        Extract all questions with their criteria, model answers, marks, and anchors, and include any clarification_questions for the teacher.
        """
        return Prompt(system: system, user: user)
    }

    // MARK: Job 2 — mark one student

    static func marking(
        studentPages: [PagePayload],
        layoutMode: String,
        rubric: [ExtractedQuestion],
        profileMarkdown: String,
        feedbackLanguage: String,
        studentName: String,
        paperLanguage: PaperLanguage
    ) -> Prompt {
        let system = """
        You are a fair examiner's assistant marking handwritten student work. Mark ONLY against the \
        given rubric. Award method marks for correct approaches and answer marks for correct values \
        with units. Never exceed max_mark. This paper is set in \(paperLanguage.promptName); the \
        student's answers are handwritten in \(paperLanguage.promptName), so read them as that \
        language rather than as garbled Latin. Return STRICT JSON only matching: \
        {"questions":[{"question_ref":"1(a)","page_index":0,"anchor_x":0.78,"anchor_y":0.32,\
        "awarded_mark":1.0,"max_mark":2.0,"feedback":"…","confidence":"high","selected_option":""}],\
        "overall_comment":"…"}. page_index: the 0-based index of the attached student page image \
        where the student's answer for that question appears. anchor_x/anchor_y: normalized \
        top-left-origin coordinates pointing at the student's handwritten answer for that \
        question — never on the printed question text; if the student wrote nothing, anchor \
        just below the question's answer space. "feedback": about TEN words that \
        justify the mark you awarded — one short sentence, or two very short ones. \
        It is printed on a single line beside the answer, so a long sentence is a \
        defect: ten words is the target, not a limit to approach. When awarded_mark equals \
        max_mark, name what the answer did that earned every mark — the specific points or \
        reasoning the scheme asks for. When it is below max_mark, the feedback is ONLY \
        the gap: say what is missing or wrong that cost the mark, and do not describe what \
        the student did well — the teacher can see the good work, and praise in front of \
        the reason buries it. Never restate the question, never \
        repeat the mark ("2 of 2"), never give generic praise, no markdown, no line \
        breaks, no lists. The teacher reads it on the paper beside the answer, so it has to \
        stand alone as the reason for that number. question_ref must be copied from the \
        rubric exactly, as plain ASCII — never a symbol such as "©" in place of a letter. \
        Read the student's handwriting, working and selected answers directly from the page images. \
        Separate printed material from the student's own marks. Use the uncrossed final answer \
        and ignore options the student clearly cancelled. Never invent text or copy a model answer \
        into an unreadable or blank response. Use low confidence when the handwriting is ambiguous. \
        Positions are not your job: the app finds each answer on the page from the writing \
        itself. anchor_x/anchor_y are a coarse hint at which part of the page the answer is \
        on, nothing more, and a wrong hint is corrected — so do not spend effort on them. \
        QUESTION KINDS: MULTIPLE CHOICE rows have question_kind "multiple_choice". Mark each \
        of these from the single letter the student selected: \
        circled, ticked, written in the bracket or on an answer line. Award exactly 0 or \
        max_mark; never method marks, never partial marks. Ignore any working or quotation \
        written beside the letter. Set selected_option to the single visibly selected letter A–E, \
        without inferring the choice from the answer key. If the response is blank, unreadable or \
        ambiguous, return "" as selected_option, award 0 and set confidence "low". The feedback \
        names the chosen letter or explains why no choice could be read. Return "" for \
        selected_option on written questions. SHORT ANSWER rows are \
        awarded per marking point in the rubric's criteria: one mark per listed point, never \
        invent extra points, and do not round a correctly made point down because another is \
        missing. Accept Traditional and Simplified equivalents (電/电), synonyms and equivalent \
        phrasing, Arabic and Chinese numerals interchangeably (三 / 3), and full-width \
        punctuation and letters. Do not deduct for handwriting quality, character-form slips, \
        or mixing 繁/簡 unless the scheme says so. If a student answers in English on a Chinese \
        paper, mark the content, not the language. \
        Feedback language: \(feedbackLanguage).
        """

        let keyedChoices = MultipleChoiceMarker.key(from: rubric)
        let classifiedRubric = rubric.map { question in
            guard question.questionKind == .auto,
                  keyedChoices[QuestionRef.key(question.questionRef)] != nil
            else { return question }
            var classified = question
            classified.questionKindRaw = QuestionKind.multipleChoice.rawValue
            return classified
        }
        let rubricJSON = (try? JSONEncoder().encode(classifiedRubric))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let cachedPrefix = """
        MARKING PROFILE (teacher instructions):
        \(profileMarkdown.isEmpty ? "(none provided — mark strictly by the rubric)" : profileMarkdown)

        CONFIRMED RUBRIC:
        \(rubricJSON)
        """

        let user = """
        STUDENT: \(studentName)
        LAYOUT MODE: \(layoutMode) — \(layoutMode == "on_worksheet" ? "students wrote answers on the worksheet itself" : "students used separate answer sheets").
        STUDENT PAGE IMAGES: \(studentPages.map(\.pageIndex))

        Mark every rubric question against the student's work.
        """
        return Prompt(system: system, cachedPrefix: cachedPrefix, user: user)
    }

    // MARK: Job 3 — locate questions and answer spaces on one page

    static func regions(page: PagePayload, pageIndex: Int, questionRefs: [String]) -> Prompt {
        let system = """
        You locate questions and answer spaces on one scanned worksheet page. The page may be \
        printed in Chinese. You are precise about page geometry. Return STRICT JSON only, with \
        no prose.
        """
        let user = """
        PAGE INDEX: \(pageIndex)
        QUESTION REFERENCES ON THIS PAGE: \(questionRefs.joined(separator: ", "))

        For every reference that is actually printed on this page, return:
        - question_box: the printed question number and its text, tightly bounded.
        - answer_box: the area where the student's handwritten answer for that question is, \
        or where it would be if blank. Include the working and the final answer, but never the \
        printed question text or a neighbouring question's answer.

        Boxes are normalized 0–1 with a top-left origin: \
        {"x":0.08,"y":0.12,"w":0.84,"h":0.05}. Coordinates must describe this page image \
        exactly. Omit references that are not on this page, and never invent a box for a \
        question you cannot see.

        Return exactly:
        {"regions":[{"question_ref":"1(a)","question_box":{"x":0.08,"y":0.12,"w":0.84,"h":0.05},\
        "answer_box":{"x":0.10,"y":0.18,"w":0.60,"h":0.06}}]}

        OCR COORDINATE MAP (may be incomplete):
        \(MarkingPayload.ocrMap(for: [page]))
        """
        return Prompt(system: system, user: user)
    }

    // MARK: Job 4 — distil past schemes into a guide

    static func guidance(text: String) -> Prompt {
        let system = """
        You are an experienced examiner writing a private marking brief for another examiner. \
        Read the past marking schemes and produce a compact, reusable guide the marker must \
        follow: how method and answer marks are allocated, acceptable alternative answers, \
        ECF/penalty conventions, what earns partial credit, common wrong answers and how they \
        score, and the annotation style used. Be concrete and rule-based, not generic advice. \
        Write the brief in the same language as the schemes it distils — Chinese schemes get a \
        Chinese brief — and recognise 得分點/評分標準 conventions. \
        Return Markdown only — short headings and bullets, no preamble, no closing remarks.
        """
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = """
        PAST MARKING SCHEMES / EXAMINER MATERIAL:
        \(source.isEmpty ? "(no text layer — read the attached page images)" : source)

        Write the marking brief now.
        """
        return Prompt(system: system, user: user)
    }
}

/// Decodes the model's JSON response.
enum AIMarkingJSON {
    /// Models occasionally wrap JSON in a Markdown fence even when told not
    /// to. Strip it before decoding; the fence is transport noise, not a
    /// reason to fail a paper.
    static func decode<T: Decodable>(_ type: T.Type, from content: String) throws -> T {
        var cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = cleaned.data(using: .utf8) else { throw ProviderError.emptyResponse }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.badJSON(underlying: error.localizedDescription)
        }
    }
}
