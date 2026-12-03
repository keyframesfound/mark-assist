import CoreGraphics
import Foundation

/// A score box that displays the total for several questions on a page.
struct ScoreBoxGroup: Identifiable, Equatable {
    /// "1–15" — the range the box stands for.
    let id: String
    let refs: [String]
    /// Where the first question of the run sits on the page, so the box lines
    /// up with the question itself rather than with the top of the margin.
    let anchorY: Double
    let awarded: Double
    let total: Double
    var customLabel: String? = nil

    var label: String { customLabel ?? id }

    /// The membership identifies configuration even if the displayed label changes.
    static func positionKey(for refs: [String]) -> String {
        "group:" + refs.sorted().map { "\($0.utf8.count):\($0)" }.joined()
    }

    var positionKey: String { Self.positionKey(for: refs) }

    static func manual(results: [QuestionResult], boxes: [ScoreBox]) -> ScoreBoxGroup? {
        guard let firstResult = results.first, boxes.count > 1 else { return nil }
        let refs = boxes.map(\.questionRef)
        let displayRefs = refs.map(QuestionRef.display)
        let numbers = displayRefs.filter { $0.allSatisfy(\.isNumber) }.compactMap(Int.init).sorted()
        let label = if numbers.count == refs.count,
                       let first = numbers.first, let last = numbers.last,
                       Set(numbers).count == numbers.count, last - first == numbers.count - 1 {
            "\(first)–\(last)"
        } else {
            displayRefs.joined(separator: ", ")
        }
        return ScoreBoxGroup(
            id: positionKey(for: refs),
            refs: refs,
            anchorY: firstResult.anchorY,
            awarded: awardedMarks(results),
            total: results.reduce(0) { $0 + $1.maxMark },
            customLabel: label
        )
    }

    static func awardedMarks(_ results: [QuestionResult]) -> Double {
        results.reduce(0) { total, result in
            total + (result.hasDecidedMark ? result.finalMark : result.aiMark)
        }
    }
}

enum ScoreBoxMerge {
    /// The smallest run worth merging. Two boxes read fine as two; three is
    /// where a column starts to look like clutter.
    static let minimumRun = 3
    /// Multiple-choice runs whose answers are closer together than the boxes.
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
        let eligible = results.filter {
            multipleChoiceRefs.contains(QuestionRef.key($0.questionRef))
        }
        guard eligible.count >= minimumRun else { return [] }
        let byRef = Dictionary(eligible.map { ($0.questionRef, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = boxes.sorted { $0.rect.minY < $1.rect.minY }
        guard ordered.count >= minimumRun else { return [] }

        var groups: [ScoreBoxGroup] = []
        var run: [ScoreBox] = []

        func flush() {
            defer { run.removeAll() }
            guard run.count >= minimumRun,
                  let first = run.first, let last = run.last,
                  let firstResult = byRef[first.questionRef]
            else { return }

            let members = run.compactMap { byRef[$0.questionRef] }
            groups.append(
                ScoreBoxGroup(
                    id: rangeLabel(from: first.questionRef, to: last.questionRef),
                    refs: run.map(\.questionRef),
                    anchorY: firstResult.anchorY,
                    awarded: ScoreBoxGroup.awardedMarks(members),
                    total: members.reduce(0) { $0 + $1.maxMark }
                )
            )
        }

        for box in ordered {
            guard let result = byRef[box.questionRef] else {
                flush()
                continue
            }
            guard let previous = run.last,
                  let previousResult = byRef[previous.questionRef]
            else {
                run = [box]
                continue
            }

            let slotHeight = max(previous.rect.height, box.rect.height) + ScoreBox.tickRowFraction
            let crowded = abs(result.anchorY - previousResult.anchorY) < slotHeight
            let sameSection = !breaksSection(
                from: previousResult,
                to: result,
                headingYs: sectionHeadingYs
            )
            if crowded, sameSection {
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
        let top = min(previous.anchorY, next.anchorY)
        let bottom = max(previous.anchorY, next.anchorY)
        if headingYs.contains(where: { $0 > top && $0 < bottom }) {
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
