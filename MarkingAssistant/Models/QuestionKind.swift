import Foundation

/// What kind of question a rubric row is.
///
/// `auto` keeps rubrics extracted before this existed behaving exactly as they
/// did: one mark and a one-letter scheme answer means multiple choice, which is
/// the rule `MultipleChoiceMarker` already applies. Declaring a kind
/// explicitly is what makes a Chinese paper exact — the scheme writes
/// 「答案：C」 rather than a bare letter, and a Section A row is compared as a
/// letter instead of being marked as prose — and it is what keeps a one-mark
/// written answer from being scored as a multiple-choice guess.
enum QuestionKind: String, Codable, CaseIterable, Identifiable {
    /// Infer from the mark and the scheme answer (the pre-existing rule).
    case auto = ""
    /// One letter out of A–E, compared exactly against the scheme's key.
    case multipleChoice = "multiple_choice"
    /// Marked against the scheme's points: 得分點, method/answer marks, credit.
    case shortAnswer = "short_answer"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Auto"
        case .multipleChoice: "Multiple choice"
        case .shortAnswer: "Short answer"
        }
    }

    /// Short label for the rubric row's picker.
    var shortTitle: String {
        switch self {
        case .auto: "Auto"
        case .multipleChoice: "MC"
        case .shortAnswer: "Short"
        }
    }

    /// True once the teacher (or the extractor) has committed to a kind, as
    /// opposed to leaving it to the one-mark-one-letter heuristic.
    var isExplicit: Bool { self != .auto }
}
