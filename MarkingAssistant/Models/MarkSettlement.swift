import Foundation

/// How the teacher's ink settles a question's mark.
///
/// Ticks and crosses are drafting: they stay on the page as ink and never
/// change a mark. The score comes from a number written in the question's
/// score box — writing it is the only way a box is settled.
enum MarkSettlement {
    enum Outcome: Equatable {
        case marked(Double)
        case ignored
    }

    /// A hand-written number inside the question's score box. It wins
    /// outright — the teacher wrote the mark they want — as long as it fits
    /// the question's maximum. A value above the maximum is ink the recogniser
    /// misread, so it is left alone rather than clamped into a mark the
    /// teacher never wrote.
    ///
    /// Only ink from the score box reaches this: the canvas refuses to read a
    /// number written anywhere else on the page. When the number replaces a
    /// mark the teacher had already approved from the AI, `aiApprovedMark`
    /// keeps that number so both marking screens can flag the conflict
    /// (`QuestionResult.aiMarkConflict`) instead of letting the AI's mark
    /// vanish without comment.
    @discardableResult
    static func applyWritten(_ value: Double, to result: QuestionResult) -> Outcome {
        guard value >= 0, value <= result.maxMark + 0.001 else { return .ignored }
        result.finalMark = min(value, result.maxMark)
        result.state = .confirmed
        result.markedByHand = true
        result.markedByNumber = true
        return .marked(result.finalMark)
    }
}
