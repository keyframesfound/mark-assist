import CoreGraphics
import Foundation

struct ScoreBoxCustomization: Codable, Hashable {
    var groups: [[String]] = []
    var keptSeparate: Set<String> = []
    var questionFrames: [String: CGRect] = [:]
    var groupFrames: [String: CGRect] = [:]
    /// Where the teacher put the paper's full score, page-normalized.
    ///
    /// Nil means the default: the paper's own printed marks field, or the
    /// top-right whitespace when it prints none. Stored beside the score boxes
    /// because it is the same decision — where the numbers go on this sheet.
    var totalFrame: CGRect? = nil
    /// Once a layout has changed, old ink can overlap a different score box.
    var hasLayoutEdits = false

    var isEmpty: Bool {
        groups.isEmpty && keptSeparate.isEmpty && questionFrames.isEmpty
            && groupFrames.isEmpty && totalFrame == nil
    }

    init(
        groups: [[String]] = [],
        keptSeparate: Set<String> = [],
        questionFrames: [String: CGRect] = [:],
        groupFrames: [String: CGRect] = [:],
        totalFrame: CGRect? = nil,
        hasLayoutEdits: Bool = false
    ) {
        self.groups = groups
        self.keptSeparate = keptSeparate
        self.questionFrames = questionFrames
        self.groupFrames = groupFrames
        self.totalFrame = totalFrame
        self.hasLayoutEdits = hasLayoutEdits
    }

    // Hand-written, not synthesised: a layout is stored as JSON on the
    // assignment, and synthesised decoding throws on a missing key — so a
    // layout written before a field existed would fail the whole decode and
    // the assignment's getter would quietly answer "no layout". Every key is
    // optional here, which is what makes an older save still a save.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groups = try container.decodeIfPresent([[String]].self, forKey: .groups) ?? []
        keptSeparate = try container.decodeIfPresent(Set<String>.self, forKey: .keptSeparate) ?? []
        questionFrames = try container.decodeIfPresent(
            [String: CGRect].self, forKey: .questionFrames
        ) ?? [:]
        groupFrames = try container.decodeIfPresent(
            [String: CGRect].self, forKey: .groupFrames
        ) ?? [:]
        totalFrame = try container.decodeIfPresent(CGRect.self, forKey: .totalFrame)
        hasLayoutEdits = try container.decodeIfPresent(Bool.self, forKey: .hasLayoutEdits) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case groups
        case keptSeparate
        case questionFrames
        case groupFrames
        case totalFrame
        case hasLayoutEdits
    }

    mutating func ungroup(_ group: ScoreBoxGroup) {
        groups.removeAll { Set($0) == Set(group.refs) }
        keptSeparate.formUnion(group.refs)
        groupFrames.removeValue(forKey: group.positionKey)
    }
}

/// One implementation of a page's score-box column, shared by the canvas and
/// the flattened PDF.
///
/// These used to be two functions that were meant to agree: the canvas passed
/// the page's OCR lines and merged runs, the exporter passed an empty line list
/// and no merge, so the PDF's squares were larger and its column longer than
/// what the teacher had just looked at. Keeping the maths in one place is what
/// makes the two agree by construction rather than by review.
enum ScoreBoxColumn {

    /// The column as the page draws it: one box per question or merged run.
    struct Layout {
        let boxes: [ScoreBox]
        let groups: [ScoreBoxGroup]
    }

    /// Provisional boxes → merged runs → final column.
    ///
    /// A merged run takes one row, at the first question it covers; its
    /// members no longer reserve rows of their own.
    static func layout(
        results: [QuestionResult],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat,
        margin: ScoreBox.Margin = .right,
        multipleChoiceRefs: Set<String>,
        customization: ScoreBoxCustomization = .init()
    ) -> Layout {
        let provisional = place(
            results: results,
            groups: [],
            blocks: blocks,
            pageAspect: pageAspect,
            margin: margin
        )
        let resultsByRef = Dictionary(results.map { ($0.questionRef, $0) }, uniquingKeysWith: { first, _ in first })
        var manuallyGrouped: Set<String> = []
        let manualGroups = customization.groups.compactMap { refs -> ScoreBoxGroup? in
            let members = Set(refs)
            guard members.isDisjoint(with: manuallyGrouped) else { return nil }
            let boxes = provisional.filter { members.contains($0.questionRef) }
                .sorted { $0.rect.minY < $1.rect.minY }
            let groupResults = boxes.compactMap { resultsByRef[$0.questionRef] }
            guard boxes.count == members.count, groupResults.count == members.count,
                  let group = ScoreBoxGroup.manual(results: groupResults, boxes: boxes)
            else { return nil }
            manuallyGrouped.formUnion(members)
            return group
        }
        let individuallyPlaced = customization.keptSeparate.union(customization.questionFrames.keys)
        let autoEligible = results.filter {
            !manuallyGrouped.contains($0.questionRef) && !individuallyPlaced.contains($0.questionRef)
        }
        let groups = manualGroups + ScoreBoxMerge.groups(
            results: autoEligible,
            boxes: provisional,
            sectionHeadingYs: sectionHeadingYs(blocks),
            multipleChoiceRefs: multipleChoiceRefs
        )
        let merged = Set(groups.flatMap(\.refs))
        let groupsByID = Dictionary(
            groups.map { ($0.positionKey, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let defaults = place(
            results: results.filter { !merged.contains($0.questionRef) },
            groups: groups,
            blocks: blocks,
            pageAspect: pageAspect,
            margin: margin
        )
        var fixed: [String: ScoreBox] = [:]
        for box in defaults {
            let frame = if let group = groupsByID[box.questionRef] {
                customization.groupFrames[group.positionKey]
            } else {
                customization.questionFrames[box.questionRef]
            }
            if let frame { fixed[box.questionRef] = ScoreBox(questionRef: box.questionRef, rect: frame) }
        }
        let boxes = preservingPositions(fixed, among: defaults)
        return Layout(boxes: boxes, groups: groups)
    }

    static func moved(_ box: ScoreBox, to center: CGPoint) -> ScoreBox {
        let size = box.rect.size
        let x = min(max(center.x - size.width / 2, 0), max(1 - size.width, 0))
        let y = min(max(center.y - size.height / 2, 0), max(1 - size.height - ScoreBox.tickRowFraction, 0))
        return ScoreBox(questionRef: box.questionRef, rect: CGRect(origin: CGPoint(x: x, y: y), size: size))
    }

    /// A pin may land on another box on a different student's scan. Give the
    /// pin priority and move the affected automatic box to the nearest free spot.
    private static func preservingPositions(_ fixed: [String: ScoreBox], among defaults: [ScoreBox]) -> [ScoreBox] {
        guard !fixed.isEmpty else { return defaults }
        var occupied = Array(fixed.values.map(\.rect))
        var placements = fixed
        var displaced: [ScoreBox] = []
        for box in defaults where fixed[box.questionRef] == nil {
            if occupied.contains(where: { $0.intersects(box.rect) }) {
                displaced.append(box)
            } else {
                occupied.append(box.rect)
                placements[box.questionRef] = box
            }
        }
        for box in displaced {
            let halfHeight = box.rect.height / 2
            let halfWidth = box.rect.width / 2
            let candidates = occupied.flatMap { rect in
                [
                    CGPoint(x: box.rect.midX, y: rect.minY - halfHeight - ScoreBox.gap),
                    CGPoint(x: box.rect.midX, y: rect.maxY + halfHeight + ScoreBox.gap),
                    CGPoint(x: rect.minX - halfWidth - ScoreBox.gap, y: box.rect.midY),
                    CGPoint(x: rect.maxX + halfWidth + ScoreBox.gap, y: box.rect.midY),
                ]
            }
            let placement = candidates.map { moved(box, to: $0) }
                .filter { candidate in !occupied.contains { $0.intersects(candidate.rect) } }
                .min {
                    distance($0.rect, from: box.rect) < distance($1.rect, from: box.rect)
                } ?? box
            placements[box.questionRef] = placement
            occupied.append(placement.rect)
        }
        return defaults.map { placements[$0.questionRef] ?? $0 }
    }

    private static func distance(_ rect: CGRect, from origin: CGRect) -> CGFloat {
        hypot(rect.midX - origin.midX, rect.midY - origin.midY)
    }

    /// Allocates one column. The square is sized from the margin the printed
    /// lines leave free, then every box sits as close to its own answer as its
    /// neighbours allow.
    static func place(
        results: [QuestionResult],
        groups: [ScoreBoxGroup],
        blocks: [OCRTextBlock],
        pageAspect: CGFloat,
        margin: ScoreBox.Margin = .right
    ) -> [ScoreBox] {
        let size = ScoreBox.sizeForMargin(
            blocks: blocks,
            margin: margin,
            pageAspect: pageAspect
        )
        var entries = results.map { ($0.questionRef, $0.anchorY) }
        // Each merged run is one row of the column, sitting at the first
        // question it covers.
        entries += groups.map { ($0.positionKey, $0.anchorY) }
        return ScoreBox.placements(
            for: entries,
            margin: margin,
            size: size,
            // Room for the accept bar in the column's gap. It is a page
            // fraction, not a point height, so the PDF lands on the same
            // square as the screen.
            minimumGap: ScoreBox.tickRowFraction,
            bottomReserve: ScoreBox.tickRowFraction
        )
    }

    /// A run never merges across a printed "Section"/"Part" heading.
    static func sectionHeadingYs(_ blocks: [OCRTextBlock]) -> [Double] {
        blocks
            .filter {
                let text = $0.text.lowercased().trimmingCharacters(in: .whitespaces)
                return text.hasPrefix("section") || text.hasPrefix("part")
            }
            .map(\.y)
    }
}
