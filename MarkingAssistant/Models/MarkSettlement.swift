import Foundation

/// How the teacher's ink settles a question's mark.
///
/// One rulebook for both marking screens: the whole paper and the
/// question-by-question feed used to carry separate copies of this logic, and
/// they drifted. A tick means the same thing wherever it is drawn.
enum MarkSettlement {
    enum Outcome: Equatable {
        /// A tick on an undecided question drops the AI's suggestion and
        /// leaves the question for the teacher to mark.
        case declinedSuggestion
        /// A tick on a declined question puts the AI's mark back.
        case restoredMark
        /// A further tick on a hand-marked question counts one more mark.
        case incremented
        case crossedOut
        case marked(Double)
        case ignored
    }

    /// A tick. The AI's suggestion is not the teacher's mark: the first tick
    /// on an undecided question rejects that suggestion, then later ticks
    /// count the mark up from the restored value.
    @discardableResult
    static func applyTick(to result: QuestionResult) -> Outcome {
        switch result.state {
        case .suggested:
            result.state = .rejected
            result.finalMark = 0
            result.markedByHand = false
            return .declinedSuggestion

        case .rejected:
            result.state = .confirmed
            if result.markedByHand {
                // Rejected with a cross or an explicit zero — the tick is a
                // fresh mark, so it starts from one.
                result.finalMark = min(result.finalMark + 1, result.maxMark)
                result.markedByHand = true
                return .incremented
            }
            // Declined from the decision card. "Add the mark back" means the
            // mark that was there: the AI's.
            result.finalMark = min(result.aiMark, result.maxMark)
            result.markedByHand = true
            return .restoredMark

        case .confirmed:
            result.finalMark = min(result.finalMark + 1, result.maxMark)
            result.markedByHand = true
            return .incremented
        }
    }

    /// A cross: an explicit zero, settled by hand so later ink can still
    /// move it.
    @discardableResult
    static func applyCross(to result: QuestionResult) -> Outcome {
        result.state = .rejected
        result.finalMark = 0
        result.markedByHand = true
        return .crossedOut
    }

    /// A hand-written number beside the mark. It wins outright — the teacher
    /// wrote the mark they want, whatever the AI suggested — as long as it
    /// fits the question's maximum. A value above the maximum is ink the
    /// recogniser misread, so it is left alone rather than clamped into a
    /// mark the teacher never wrote.
    @discardableResult
    static func applyWritten(_ value: Double, to result: QuestionResult) -> Outcome {
        guard value >= 0, value <= result.maxMark + 0.001 else { return .ignored }
        result.finalMark = min(value, result.maxMark)
        result.state = .confirmed
        result.markedByHand = true
        return .marked(result.finalMark)
    }
}
