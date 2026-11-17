import Foundation

/// How the teacher's ink settles a question's mark.
///
/// One rulebook for both marking screens: the whole paper and the
/// question-by-question feed used to carry separate copies of this logic, and
/// they drifted. A tick means the same thing wherever it is drawn.
enum MarkSettlement {
    enum Outcome: Equatable {
        case incremented
        case crossedOut
        case marked(Double)
        case ignored
    }

    /// A tick is one mark. Three ticks beside a 3-mark question earn three
    /// marks, whatever the AI suggested or approved. The precedence is the
    /// teacher's own: a written score first, then the number of ticks, then the
    /// AI's mark.
    ///
    /// Once a score has been written by hand, further ticks are annotation and
    /// leave the written number alone.
    @discardableResult
    static func applyTick(to result: QuestionResult) -> Outcome {
        if result.markedByNumber {
            return .ignored
        }
        if result.markedByHand, result.state == .confirmed {
            // Continuing the teacher's tick count.
            result.finalMark = min(result.finalMark + 1, result.maxMark)
        } else {
            // The first tick starts the count at one: ticks outrank both a
            // suggestion and an approved AI mark, so the AI's number is
            // replaced rather than added to.
            result.finalMark = min(1, result.maxMark)
        }
        result.state = .confirmed
        result.markedByHand = true
        result.markedByNumber = false
        return .incremented
    }

    /// A cross: an explicit zero, settled by hand so later ink can still
    /// move it.
    @discardableResult
    static func applyCross(to result: QuestionResult) -> Outcome {
        result.state = .rejected
        result.finalMark = 0
        result.markedByHand = true
        result.markedByNumber = false
        return .crossedOut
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
