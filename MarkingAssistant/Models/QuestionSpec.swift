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

    var assignment: Assignment?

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
        maxMark: Double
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
    }
}
