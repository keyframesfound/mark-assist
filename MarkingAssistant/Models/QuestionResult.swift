import Foundation
import SwiftData

enum MarkingConfidence: String, Codable, CaseIterable {
    case high
    case medium
    case low
}

enum QuestionResultState: String, Codable, CaseIterable {
    /// Violet "ghost ink": AI suggestion awaiting the teacher's decision.
    case suggested
    /// Red "pen ink": teacher confirmed the mark.
    case confirmed
    /// Rejected — teacher disagreed (finalMark may still be set by hand).
    case rejected
}

@Model
final class QuestionResult {
    var id: UUID
    var questionRef: String
    var questionSpecId: UUID?
    var pageIndex: Int
    /// Normalized anchor on the student page, 0.0…1.0, draggable by the teacher.
    var anchorX: Double
    var anchorY: Double
    var aiMark: Double
    var maxMark: Double
    var aiFeedback: String
    var confidenceRaw: String
    var stateRaw: String
    var finalMark: Double
    var teacherFeedback: String
    /// True once ink settled this question (ticks / a cross / a number in the
    /// score box) rather than the Accept/Reject buttons. Hand-marked questions
    /// stay open to further ink — more ticks keep counting up — while
    /// button-settled ones leave drawn marks as plain annotations.
    var markedByHand: Bool
    /// The mark came from a number the teacher wrote in the question's score
    /// box, not from ticks. A written score is final: later ticks beside it
    /// are annotation only.
    var markedByNumber: Bool = false
    /// The AI's number the teacher approved with Accept. Recorded so a score
    /// written later that disagrees can be shown as a conflict rather than
    /// silently replacing the AI's mark. Nil when the AI's mark was never
    /// accepted, or was declined.
    var aiApprovedMark: Double?

    var submission: Submission?

    var confidence: MarkingConfidence {
        get { MarkingConfidence(rawValue: confidenceRaw) ?? .medium }
        set { confidenceRaw = newValue.rawValue }
    }

    var state: QuestionResultState {
        get { QuestionResultState(rawValue: stateRaw) ?? .suggested }
        set { stateRaw = newValue.rawValue }
    }

    /// A teacher-decided mark: accepted, or a rejection the teacher then gave
    /// a mark by hand. A rejection on its own means "AI declined — I'll mark
    /// it myself", never an automatic zero.
    var hasDecidedMark: Bool {
        state == .confirmed || (state == .rejected && markedByHand)
    }

    /// The AI mark a hand-written score replaced, when that mark had already
    /// been approved. Non-nil exactly when the teacher should be warned that
    /// their score box disagrees with the AI they accepted.
    var aiMarkConflict: Double? {
        guard markedByNumber,
              let approved = aiApprovedMark,
              abs(finalMark - approved) > 0.001
        else { return nil }
        return approved
    }

    init(
        id: UUID = UUID(),
        questionRef: String,
        questionSpecId: UUID?,
        pageIndex: Int,
        anchorX: Double,
        anchorY: Double,
        aiMark: Double,
        maxMark: Double,
        aiFeedback: String,
        confidence: MarkingConfidence = .medium,
        state: QuestionResultState = .suggested,
        finalMark: Double = 0,
        teacherFeedback: String = ""
    ) {
        self.id = id
        self.questionRef = questionRef
        self.questionSpecId = questionSpecId
        self.pageIndex = pageIndex
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.aiMark = aiMark
        self.maxMark = maxMark
        self.aiFeedback = aiFeedback
        self.confidenceRaw = confidence.rawValue
        self.stateRaw = state.rawValue
        self.finalMark = finalMark
        self.teacherFeedback = teacherFeedback
        self.markedByHand = false
        self.markedByNumber = false
    }
}
