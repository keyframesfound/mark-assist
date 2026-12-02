import Foundation

/// The prompt text every provider sends.
///
/// One builder per job, shared by the OpenAI-compatible and Gemini adapters,
/// so switching providers changes the transport and nothing else. The wording
/// is part of the app's behaviour: the marking JSON schema, the anchor rules
/// and the brevity instruction are what the rest of the pipeline decodes and
/// displays, so they live here rather than being written twice.
enum AIMarkingPrompts {
    struct Prompt {
        let system: String
        var cachedPrefix: String = ""
        let user: String
    }

    // MARK: Job 1 — align the paper with its scheme

    static func scheme(blankPages: [PagePayload], schemePages: [PagePayload]) -> Prompt {
        let system = """
        You align a question paper with its marking scheme. Return STRICT JSON only, no prose, \
        matching this schema: {"questions":[{"question_ref":"1(a)","blank_page_index":0,\
        "anchor_x":0.78,"anchor_y":0.32,"question_text":"…","marking_criteria":"1M for …, 1A for …",\
        "model_answer":"…","max_mark":2.0}]}. anchor_x/anchor_y are normalized 0–1 coordinates \
        (top-left origin) of the question's answer area on the blank paper. Extract EVERY question. \
        Split total marks per question from "(N marks)" text or the scheme. question_ref is the \
        paper's own label written as plain ASCII — letters, digits and brackets only, e.g. "1(a)" \
        or "(c)". Never substitute a symbol such as "©" for a letter.
        """
        let user = """
        BLANK QUESTION PAPER (images + OCR coordinate map):
        \(MarkingPayload.ocrMap(for: blankPages))

        MARKING SCHEME (images + OCR coordinate map):
        \(MarkingPayload.ocrMap(for: schemePages))

        Extract all questions with their criteria, model answers, marks, and anchors.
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
        studentName: String
    ) -> Prompt {
        let system = """
        You are a fair examiner's assistant marking handwritten student work. Mark ONLY against the \
        given rubric. Award method marks for correct approaches and answer marks for correct values \
        with units. Never exceed max_mark. Return STRICT JSON only matching: \
        {"questions":[{"question_ref":"1(a)","page_index":0,"anchor_x":0.78,"anchor_y":0.32,\
        "awarded_mark":1.0,"max_mark":2.0,"feedback":"…","confidence":"high|medium|low"}],\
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
        Each page arrives as an image plus a TRANSCRIPT, a high-accuracy reading of what \
        is written on it. Words, letters, digits, working and answers come from those two \
        and nothing else. A small on-device recogniser also runs on the page, but its text \
        is unreliable on handwriting — it writes an isolated multiple-choice letter with \
        lookalike punctuation ("1. (" for "1. C") and can lose a letter entirely — so it \
        is never shown to you and must never be inferred from. \
        Positions are not your job: the app finds each answer on the page from the writing \
        itself. anchor_x/anchor_y are a coarse hint at which part of the page the answer is \
        on, nothing more, and a wrong hint is corrected — so do not spend effort on them. \
        Feedback language: \(feedbackLanguage).
        """

        let rubricJSON = (try? JSONEncoder().encode(rubric)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let cachedPrefix = """
        MARKING PROFILE (teacher instructions):
        \(profileMarkdown.isEmpty ? "(none provided — mark strictly by the rubric)" : profileMarkdown)

        CONFIRMED RUBRIC:
        \(rubricJSON)
        """

        let user = """
        STUDENT: \(studentName)
        LAYOUT MODE: \(layoutMode) — \(layoutMode == "on_worksheet" ? "students wrote answers on the worksheet itself" : "students used separate answer sheets").
        STUDENT PAGE TRANSCRIPT:
        \(MarkingPayload.transcriptSection(for: studentPages))

        Mark every rubric question against the student's work.
        """
        return Prompt(system: system, cachedPrefix: cachedPrefix, user: user)
    }

    // MARK: Job 3 — locate questions and answer spaces on one page

    static func regions(page: PagePayload, pageIndex: Int, questionRefs: [String]) -> Prompt {
        let system = """
        You locate questions and answer spaces on one scanned worksheet page. You are precise \
        about page geometry. Return STRICT JSON only, with no prose.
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

/// Decoding for the JSON shapes both adapters ask the model to return.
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
