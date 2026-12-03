import Foundation

/// One selectable option in an AI clarifying question about the marking scheme.
struct SchemeQuestionOption: Codable, Hashable, Identifiable {
    let id: String
    let label: String
    var detail: String? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case detail
    }
}

/// A clarifying question raised by the AI after reviewing the blank paper and marking scheme.
struct SchemeQuestion: Codable, Hashable, Identifiable {
    let id: String
    /// Optional question reference (e.g. "2(b)"). Empty or nil for paper-wide grading preferences.
    var questionRef: String? = nil
    let question: String
    /// Brief reason why the AI is asking (e.g. missing mark split or unstated unit policy).
    var context: String? = nil
    let options: [SchemeQuestionOption]
    let recommendedOptionId: String

    enum CodingKeys: String, CodingKey {
        case id
        case questionRef = "question_ref"
        case question
        case context
        case options
        case recommendedOptionId = "recommended_option_id"
    }

    var trimmedQuestionRef: String? {
        let trimmed = questionRef?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var trimmedContext: String? {
        let trimmed = context?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var recommendedOption: SchemeQuestionOption? {
        options.first(where: { $0.id == recommendedOptionId }) ?? options.first
    }

    func isRecommended(_ option: SchemeQuestionOption) -> Bool {
        if let rec = recommendedOption {
            return option.id == rec.id
        }
        return false
    }
}

/// The teacher's recorded answer to one `SchemeQuestion`.
struct SchemeQuestionAnswer: Codable, Hashable {
    let questionId: String
    /// Matches a `SchemeQuestionOption.id`, or nil when the teacher chose "Other".
    var selectedOptionId: String?
    /// Free-text answer entered when the teacher chose "Other".
    var customText: String?

    var isOther: Bool {
        selectedOptionId == nil
    }

    var trimmedCustomText: String {
        customText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var isComplete: Bool {
        if let selectedOptionId, !selectedOptionId.isEmpty {
            return true
        }
        return !trimmedCustomText.isEmpty
    }

    /// Human-readable decision passed to the marking prompt and shown in the read-only summary.
    func resolvedText(for question: SchemeQuestion) -> String {
        if let selectedOptionId,
           let option = question.options.first(where: { $0.id == selectedOptionId }) {
            if let detail = option.detail?.trimmingCharacters(in: .whitespacesAndNewlines),
               !detail.isEmpty {
                return "\(option.label) — \(detail)"
            }
            return option.label
        }
        return trimmedCustomText
    }
}

/// Persisted Q&A session attached to an `Assignment`.
///
/// Once `submittedAt` is set, answers are locked and treated as read-only.
struct SchemeClarificationSession: Codable, Hashable {
    var questions: [SchemeQuestion]
    var answers: [SchemeQuestionAnswer]
    var submittedAt: Date?

    var isPending: Bool {
        !questions.isEmpty && submittedAt == nil
    }

    var isSubmitted: Bool {
        !questions.isEmpty && submittedAt != nil
    }

    func answer(for questionId: String) -> SchemeQuestionAnswer? {
        answers.first(where: { $0.questionId == questionId })
    }

    /// Cleans raw AI output so malformed items cannot trap the teacher on an
    /// unanswerable card. Returns nil if no valid questions remain.
    static func sanitized(from rawQuestions: [SchemeQuestion]?) -> SchemeClarificationSession? {
        guard let rawQuestions, !rawQuestions.isEmpty else { return nil }
        var seenIds: Set<String> = []
        var valid: [SchemeQuestion] = []

        for (index, item) in rawQuestions.enumerated() {
            let prompt = item.question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { continue }

            var seenOptionIds: Set<String> = []
            var cleanOptions: [SchemeQuestionOption] = []
            for (optIndex, opt) in item.options.enumerated() {
                let label = opt.label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { continue }
                let rawOptId = opt.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let baseOptId = rawOptId.isEmpty ? "opt_\(optIndex + 1)" : rawOptId
                let uniqueOptId = seenOptionIds.insert(baseOptId).inserted
                    ? baseOptId
                    : "\(baseOptId)_\(optIndex + 1)"
                let detail = opt.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
                cleanOptions.append(SchemeQuestionOption(
                    id: uniqueOptId,
                    label: label,
                    detail: (detail?.isEmpty == false) ? detail : nil
                ))
            }
            guard !cleanOptions.isEmpty else { continue }

            let rawId = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseId = rawId.isEmpty ? "q\(index + 1)" : rawId
            let uniqueId = seenIds.insert(baseId).inserted ? baseId : "\(baseId)_\(index + 1)"

            let recommendedId = cleanOptions.contains(where: { $0.id == item.recommendedOptionId })
                ? item.recommendedOptionId
                : cleanOptions[0].id

            let ref = item.trimmedQuestionRef
            let context = item.trimmedContext
            valid.append(SchemeQuestion(
                id: uniqueId,
                questionRef: ref,
                question: prompt,
                context: context,
                options: cleanOptions,
                recommendedOptionId: recommendedId
            ))
        }

        guard !valid.isEmpty else { return nil }
        return SchemeClarificationSession(questions: valid, answers: [], submittedAt: nil)
    }

    /// Formats submitted answers into a structured prompt block for Job 2 marking.
    func formattedPromptSection() -> String {
        guard isSubmitted else { return "" }
        var lines: [String] = []
        for question in questions {
            guard let answer = answer(for: question.id), answer.isComplete else { continue }
            let scope = question.trimmedQuestionRef.map { "Question \($0)" } ?? "Whole paper"
            let decision = answer.resolvedText(for: question)
            lines.append("- [\(scope)] \(question.question)\n  Teacher decision: \(decision)")
        }
        guard !lines.isEmpty else { return "" }
        return """
        ## TEACHER CLARIFICATIONS ON THE MARKING SCHEME
        Follow these teacher-confirmed decisions whenever they apply. They clarify ambiguities \
        and grading preferences for this assignment alongside the confirmed rubric.

        \(lines.joined(separator: "\n"))
        """
    }
}
