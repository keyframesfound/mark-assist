import Foundation

/// Which question owns a piece of ink on the full-page canvas.
///
/// Ticks split the page into contiguous vertical bands at the midpoints
/// between neighbouring marks, so a tick anywhere in a question's own row
/// attaches to it. The old rule — a small radius around the mark — meant a
/// teacher who ticked slightly to the side of the mark was ignored.
///
/// Written scores no longer use this: they are read only from the question's
/// red score box, which names its question exactly.
enum MarkTargeting {
    static func target(
        atY y: Double,
        results: [QuestionResult],
        includeConfirmed: Bool
    ) -> QuestionResult? {
        let ordered = results.sorted { $0.anchorY < $1.anchorY }
        guard !ordered.isEmpty else { return nil }

        for (index, result) in ordered.enumerated() {
            let top = index == 0 ? 0 : (ordered[index - 1].anchorY + result.anchorY) / 2
            let bottom = index == ordered.count - 1
                ? 1
                : (result.anchorY + ordered[index + 1].anchorY) / 2
            guard y >= top, y <= bottom else { continue }
            // A button decision is closed to ticks and crosses, but a written
            // score from the box may still correct it.
            if includeConfirmed || result.state != .confirmed || result.markedByHand {
                return result
            }
            return nil
        }
        return nil
    }
}
