import CoreGraphics
import Foundation

/// One margin box standing in for a run of one-mark answers.
///
/// A fifteen-question MCQ grid would otherwise put fifteen boxes down the
/// margin, and on a full sheet they start landing on each other and on the
/// next question's space. The answers themselves are still decided one by one —
/// this is the *margin* that merges, not the marking: the red and green areas
/// on the paper stay per answer, which is what tells the teacher which option
/// was right.
struct ScoreBoxGroup: Identifiable, Equatable {
    /// "1–5" — the range the box stands for.
    let id: String
    let refs: [String]
    /// Union of the member boxes, page-normalized.
    let rect: CGRect
    /// The height of one member box — what the merged box is drawn at, so it
    /// keeps the same footprint as any other mark in the margin.
    let unitHeight: CGFloat
    /// Where the first question of the run sits on the page, so the box lines
    /// up with the question itself rather than with the top of the margin.
    let anchorY: Double
    let awarded: Double
    let total: Double
}

enum ScoreBoxMerge {
    /// The smallest run worth merging. Two adjacent boxes read fine as two;
    /// three or more is a grid, and a grid is one thing to look at.
    static let minimumRun = 3
    /// How far apart two boxes may be and still count as one run, as a
    /// multiple of their own height.
    static let adjacency: CGFloat = 2.4

    /// Runs of consecutive one-mark answers, in page order.
    ///
    /// Only one-mark questions qualify: anything worth two or more is a piece
    /// of work of its own, and a merged box would hide which part earned what.
    static func groups(
        results: [QuestionResult],
        boxes: [ScoreBox],
        minimumRun: Int = minimumRun
    ) -> [ScoreBoxGroup] {
        let oneMark = results.filter { $0.maxMark == 1 }
        guard oneMark.count >= minimumRun else { return [] }
        let refs = Set(oneMark.map(\.questionRef))
        // Every box, in page order: a question that does not qualify sits
        // *between* its neighbours and breaks their run, even though it has no
        // box of its own in the group.
        let ordered = boxes.sorted { $0.rect.minY < $1.rect.minY }
        guard ordered.count >= minimumRun else { return [] }

        var groups: [ScoreBoxGroup] = []
        var run: [ScoreBox] = []

        func flush() {
            guard run.count >= minimumRun,
                  let first = run.first, let last = run.last
            else {
                run.removeAll()
                return
            }
            let union = run.reduce(first.rect) { $0.union($1.rect) }
            let awarded = run.reduce(0.0) { total, box in
                let result = oneMark.first { $0.questionRef == box.questionRef }
                guard let result else { return total }
                return total + (result.markedByNumber || result.state != .suggested
                    ? result.finalMark
                    : result.aiMark)
            }
            let anchor = oneMark.first { $0.questionRef == first.questionRef }?.anchorY
                ?? union.midY
            groups.append(
                ScoreBoxGroup(
                    id: "\(QuestionRef.display(first.questionRef))–\(QuestionRef.display(last.questionRef))",
                    refs: run.map(\.questionRef),
                    rect: union,
                    unitHeight: first.rect.height,
                    anchorY: anchor,
                    awarded: awarded,
                    total: Double(run.count)
                )
            )
            run.removeAll()
        }

        for box in ordered {
            guard refs.contains(box.questionRef) else {
                // A question worth more than one mark is a decision of its
                // own, so it ends the run rather than joining it.
                flush()
                continue
            }
            guard let previous = run.last else {
                run = [box]
                continue
            }
            let gap = box.rect.minY - previous.rect.maxY
            if gap <= previous.rect.height * adjacency {
                run.append(box)
            } else {
                flush()
                run = [box]
            }
        }
        flush()
        return groups
    }
}
