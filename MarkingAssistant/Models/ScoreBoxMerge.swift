import CoreGraphics
import Foundation

/// One margin box standing in for a run of one-mark answers.
///
/// A fifteen-question MCQ grid would otherwise put fifteen boxes down the
/// margin, and on a full sheet they start landing on each other and on the next
/// question's space. The answers themselves are still decided one by one — this
/// is the *margin* that merges, not the marking: the red and green areas on the
/// paper stay per answer, which is what tells the teacher which option was
/// right.
struct ScoreBoxGroup: Identifiable, Equatable {
    /// "1–15" — the range the box stands for.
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
    /// The smallest run worth merging. Two boxes read fine as two; three is
    /// where a column starts to look like clutter.
    static let minimumRun = 3
    /// How far apart two boxes may be and still count as one run, as a
    /// multiple of their own height.
    static let adjacency: CGFloat = 2.4
    /// Room one box needs in the margin: the box itself plus the accept bar
    /// that sits under it. Expressed as a multiple of the box height so the
    /// comparison stays in page fractions.
    static let slotFactor: CGFloat = 1.7

    /// Runs of one-mark answers that do not fit their own part of the page.
    ///
    /// Merging is a remedy for cramped margins, not a style: if the boxes would
    /// fit beside the questions they belong to, they are all drawn. Only when
    /// the run needs more vertical room than the questions themselves occupy
    /// does it collapse into one box.
    static func groups(
        results: [QuestionResult],
        boxes: [ScoreBox],
        sectionHeadingYs: [Double] = [],
        minimumRun: Int = minimumRun,
        /// Only these refs may join a run. Callers pass the paper's multiple
        /// choice questions: a cramped column of written one-mark answers is
        /// not a grid, and collapsing it into one box hides marks the teacher
        /// needs to see individually.
        multipleChoiceRefs: Set<String>
    ) -> [ScoreBoxGroup] {
        let oneMark = results.filter {
            $0.maxMark == 1 && multipleChoiceRefs.contains(QuestionRef.key($0.questionRef))
        }
        guard oneMark.count >= minimumRun else { return [] }
        let byRef = Dictionary(oneMark.map { ($0.questionRef, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = boxes.sorted { $0.rect.minY < $1.rect.minY }
        guard ordered.count >= minimumRun else { return [] }

        var groups: [ScoreBoxGroup] = []
        var run: [ScoreBox] = []

        func flush() {
            defer { run.removeAll() }
            guard run.count >= minimumRun,
                  let first = run.first, let last = run.last,
                  let firstResult = byRef[first.questionRef],
                  let lastResult = byRef[last.questionRef]
            else { return }

            // Do the boxes fit beside their own questions? They only merge when
            // a neighbour is closer than the box plus the accept bar under it,
            // because that is the point at which the column would have to start
            // shoving them down the page. Plenty of papers print their options
            // far enough apart that every box sits comfortably — those keep
            // their own boxes.
            let minimumCentreDistance = Double(first.rect.height) * Double(slotFactor)
            let anchors = run.compactMap { byRef[$0.questionRef]?.anchorY }.sorted()
            let crowded = zip(anchors, anchors.dropFirst())
                .contains { $1 - $0 < minimumCentreDistance }
            guard crowded else { return }
            _ = firstResult
            _ = lastResult

            let union = run.reduce(first.rect) { $0.union($1.rect) }
            let awarded = run.reduce(0.0) { total, box in
                guard let result = byRef[box.questionRef] else { return total }
                return total + (result.markedByNumber || result.state != .suggested
                    ? result.finalMark
                    : result.aiMark)
            }
            groups.append(
                ScoreBoxGroup(
                    id: rangeLabel(from: first.questionRef, to: last.questionRef),
                    refs: run.map(\.questionRef),
                    rect: union,
                    unitHeight: first.rect.height,
                    anchorY: firstResult.anchorY,
                    awarded: awarded,
                    total: Double(run.count)
                )
            )
        }

        for box in ordered {
            guard let result = byRef[box.questionRef] else {
                // A question worth more than one mark is a decision of its own,
                // so it ends the run rather than joining it.
                flush()
                continue
            }
            guard let previous = run.last,
                  let previousResult = byRef[previous.questionRef]
            else {
                run = [box]
                continue
            }

            let gap = box.rect.minY - previous.rect.maxY
            let adjacent = gap <= previous.rect.height * adjacency
            let sameSection = !breaksSection(
                from: previousResult,
                to: result,
                headingYs: sectionHeadingYs
            )
            if adjacent, sameSection {
                run.append(box)
            } else {
                flush()
                run = [box]
            }
        }
        flush()
        return groups
    }

    /// "1–3" for plain numbers; otherwise the refs themselves. A plain-number
    /// grid is the common case and a reader wants the numbers, not whatever
    /// suffix the rubric happened to write.
    private static func rangeLabel(from first: String, to last: String) -> String {
        let leadingDigits: (String) -> String? = { ref in
            let digits = QuestionRef.display(ref).prefix { $0.isNumber }
            return digits.isEmpty ? nil : String(digits)
        }
        if let start = leadingDigits(first), let end = leadingDigits(last) {
            return start == end ? start : "\(start)–\(end)"
        }
        return "\(QuestionRef.display(first))–\(QuestionRef.display(last))"
    }

    /// The leading letters of a ref: "B4" is B, "C3(e)" is C, "16(a)" is
    /// empty because it starts with a number. A change means a new part of the
    /// paper.
    private static func sectionPrefix(of ref: String) -> String {
        let display = QuestionRef.display(ref)
        return String(display.prefix { $0.isLetter })
    }

    /// A printed "Section B" heading between two answers, or a change in what
    /// the answers look like — plain numbers becoming lettered refs — ends the
    /// run. A teacher never wants Q15 and 16(a) in one total.
    private static func breaksSection(
        from previous: QuestionResult,
        to next: QuestionResult,
        headingYs: [Double]
    ) -> Bool {
        if headingYs.contains(where: { $0 > previous.anchorY && $0 < next.anchorY }) {
            return true
        }
        // "B4" and "C3(e)" are different parts of the paper even though both
        // are lettered: the leading prefix is the section marker.
        if sectionPrefix(of: previous.questionRef) != sectionPrefix(of: next.questionRef) {
            return true
        }
        let previousShape = QuestionRef.display(previous.questionRef)
        let nextShape = QuestionRef.display(next.questionRef)
        let previousPlain = previousShape.allSatisfy(\.isNumber)
        let nextPlain = nextShape.allSatisfy(\.isNumber)
        return previousPlain != nextPlain
    }
}
