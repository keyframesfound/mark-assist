import Foundation

/// Which question owns a piece of ink on the full-page canvas.
///
/// Ticks split the page into contiguous vertical bands at the midpoints
/// between neighbouring marks, so a tick anywhere in a question's own row
/// attaches to it. The old rule — a small radius around the mark — meant a
/// teacher who ticked slightly to the side of the mark was ignored.
///
/// Every question is a target, whatever the AI suggested and whatever the
/// teacher decided before. Ink is the final word: a paper the AI marked is
/// still a paper the teacher marks over, so a tick must never be swallowed
/// because the question already says "confirmed" or "rejected".
///
/// Written scores no longer demand the red box: a number written beside the
/// answer belongs to the question whose row it sits in, like a tick.
enum MarkTargeting {
    static func target(atY y: Double, results: [QuestionResult]) -> QuestionResult? {
        let ordered = results.sorted { $0.anchorY < $1.anchorY }
        guard !ordered.isEmpty else { return nil }

        for (index, result) in ordered.enumerated() {
            let top = index == 0 ? 0 : (ordered[index - 1].anchorY + result.anchorY) / 2
            let bottom = index == ordered.count - 1
                ? 1
                : (result.anchorY + ordered[index + 1].anchorY) / 2
            if y >= top, y <= bottom {
                return result
            }
        }
        return nil
    }
}
