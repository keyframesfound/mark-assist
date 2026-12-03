import Foundation
import SwiftData

/// One question extracted from the blank paper + marking scheme pair.
@Model
final class QuestionSpec {
    var id: UUID
    var sortOrder: Int
    /// e.g. "1a" or "2(b)(i)".
    var questionRef: String
    /// 0-based page on the blank paper.
    var blankPageIndex: Int
    /// Normalized anchor on the blank paper, 0.0…1.0.
    var anchorX: Double
    var anchorY: Double
    var questionText: String
    /// e.g. "1M for substitution, 1A for 9.8 m/s^2".
    var markingCriteria: String
    var modelAnswer: String
    var maxMark: Double

    /// `QuestionKind.rawValue`. Empty means "infer" — the pre-existing rule
    /// that a one-mark question whose scheme answer is a single letter is
    /// multiple choice — so rubrics extracted before this field existed keep
    /// marking exactly as they did.
    var questionKindRaw: String = ""

    /// The scheme's key letter for a multiple-choice row ("B"), "" otherwise.
    /// Declared separately from `modelAnswer` because a Chinese scheme writes
    /// the key inside a sentence (「答案：C」) or explains it (「B — 因為…」),
    /// and the letter is the only part that may be compared.
    var answerKey: String = ""

    var assignment: Assignment?

    var questionKind: QuestionKind {
        get { QuestionKind(rawValue: questionKindRaw) ?? .auto }
        set { questionKindRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        sortOrder: Int,
        questionRef: String,
        blankPageIndex: Int,
        anchorX: Double,
        anchorY: Double,
        questionText: String,
        markingCriteria: String,
        modelAnswer: String,
        maxMark: Double,
        questionKind: QuestionKind = .auto,
        answerKey: String = ""
    ) {
        self.id = id
        self.sortOrder = sortOrder
        self.questionRef = questionRef
        self.blankPageIndex = blankPageIndex
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.questionText = questionText
        self.markingCriteria = markingCriteria
        self.modelAnswer = modelAnswer
        self.maxMark = maxMark
        self.questionKindRaw = questionKind.rawValue
        self.answerKey = answerKey
    }
}
