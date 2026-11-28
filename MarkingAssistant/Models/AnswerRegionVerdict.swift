import Foundation

/// Whether a decided answer region earned every mark available.
///
/// Drives the review canvas filter: a teacher can hide the regions that lost
/// marks, or the full-mark ones, but never a region still waiting on a
/// decision.
enum AnswerRegionVerdict: Equatable {
    case fullMarks
    case lostMarks
    case undecided

    static func of(_ result: QuestionResult) -> AnswerRegionVerdict {
        guard result.hasDecidedMark else { return .undecided }
        if abs(result.finalMark - result.maxMark) <= 0.001 { return .fullMarks }
        return .lostMarks
    }
}
