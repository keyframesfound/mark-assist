import CoreGraphics
import Foundation

/// Turns a verdict into one rectangle the page can draw.
///
/// The model never reports a highlight's coordinates. It names the writing it
/// read ("B4", "B5") and this engine resolves those names against the blocks
/// grounding already found. A block that no longer exists is dropped rather
/// than guessed at, so a stale grading response can never draw a mark over the
/// wrong answer — and it can never draw nothing where it claimed something.
enum HighlightLayoutEngine {
    struct Request: Equatable, Sendable {
        let questionID: String
        let verdict: GradingVerdict
        let blockIDs: [String]
    }

    /// Padding either side of the ink, in page fractions. The horizontal
    /// value is wider so a highlight clears the descender of a written line.
    static let paddingX: CGFloat = 0.008
    static let paddingY: CGFloat = 0.005
    /// How far a highlight may grow to catch ink the blocks narrowly missed.
    static let halo: CGFloat = 0.012
    /// ...but never more than this many mask cells, so a stray mark two
    /// questions away cannot stretch the highlight into it.
    static let maxHaloCells = 3
    /// The score-box gutter. A highlight that runs underneath the boxes makes
    /// both unreadable.
    static let gutterLimit: CGFloat = 0.87
    static let minEdge: CGFloat = 0.01
    static let maxEdge: CGFloat = 0.99
    /// Two fragments join when the gap between them is within this multiple of
    /// the group's median line height.
    static let mergeGapFactor: CGFloat = 1.6
    /// ...and their horizontal spans overlap or sit this close.
    static let mergeSpanTolerance: CGFloat = 0.08
    /// Used when a group has no measurable line height.
    static let fallbackLineHeight: CGFloat = 0.02
    static let minimumExtent: CGFloat = 0.001

    static func resolve(
        questions: [GradedQuestion],
        blocks: [GroundedBlock],
        ink: InkMaskGrid,
        pageIndex: Int
    ) -> [ResolvedHighlight] {
        var requests: [Request] = []
        for question in questions {
            // Per-answer highlights and a question-level verdict describe the
            // same writing. Emitting both stacked a "partial" box on top of
            // its own green and red boxes. The per-answer detail wins; the
            // question-level evidence is the fallback for a response that
            // carries no breakdown.
            if question.highlights.isEmpty, !question.evidenceBlockIDs.isEmpty {
                requests.append(
                    Request(
                        questionID: question.questionID,
                        verdict: question.verdict,
                        blockIDs: question.evidenceBlockIDs
                    )
                )
            }
            for highlight in question.highlights {
                requests.append(
                    Request(
                        questionID: question.questionID,
                        verdict: highlight.verdict,
                        blockIDs: highlight.evidenceBlockIDs
                    )
                )
            }
        }
        return resolve(requests: requests, blocks: blocks, ink: ink, pageIndex: pageIndex)
    }

    static func resolve(
        requests: [Request],
        blocks: [GroundedBlock],
        ink: InkMaskGrid,
        pageIndex: Int
    ) -> [ResolvedHighlight] {
        guard !requests.isEmpty else { return [] }

        var blocksByID: [String: GroundedBlock] = [:]
        for block in blocks where block.pageIndex == pageIndex {
            if blocksByID[block.id] == nil { blocksByID[block.id] = block }
        }

        // Group by (question, verdict) while keeping the first-seen order of
        // the group's block IDs, so the union does not depend on input order.
        var groups: [GroupKey: [String]] = [:]
        var groupOrder: [GroupKey] = []
        for request in requests {
            let key = GroupKey(questionID: request.questionID, verdict: request.verdict)
            if groups[key] == nil {
                groups[key] = []
                groupOrder.append(key)
            }
            for id in request.blockIDs where !(groups[key]!.contains(id)) {
                groups[key]!.append(id)
            }
        }

        var resolved: [ResolvedHighlight] = []
        for key in groupOrder {
            let groupBlocks = (groups[key] ?? [])
                .compactMap { blocksByID[$0] }
                .sorted {
                    if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
                    if $0.rect.minX != $1.rect.minX { return $0.rect.minX < $1.rect.minX }
                    return $0.id < $1.id
                }
            guard !groupBlocks.isEmpty else { continue }
            let rects = rects(for: groupBlocks, ink: ink)
            for (index, rect) in rects.enumerated() {
                resolved.append(
                    ResolvedHighlight(
                        // One answer is one highlight. Two lines a paragraph
                        // apart are two, and each keeps an id the canvas can
                        // use without colliding with its sibling.
                        id: rects.count == 1
                            ? key.identifier
                            : key.identifier + "-" + String(index + 1),
                        questionID: key.questionID,
                        verdict: key.verdict,
                        rect: rect
                    )
                )
            }
        }

        return resolved.sorted {
            if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
            if $0.rect.minX != $1.rect.minX { return $0.rect.minX < $1.rect.minX }
            return $0.id < $1.id
        }
    }

    // MARK: - One group

    /// One rect per cluster of blocks that belong together.
    ///
    /// Merging everything in a group into one union would frame the blank
    /// paper between two separate attempts as if it were writing — the exact
    /// "fragmented / oversized box" defect this engine exists to remove.
    private static func rects(for blocks: [GroundedBlock], ink: InkMaskGrid) -> [NormalizedRect] {
        let heights = blocks.map(\.rect.height).sorted()
        let median = heights.isEmpty
            ? fallbackLineHeight
            : heights[heights.count / 2]
        let allowedGap = max(median, fallbackLineHeight) * mergeGapFactor

        var clusters: [[GroundedBlock]] = []
        for block in blocks {
            if let merged = unionRect(of: clusters.last ?? []) {
                let gap = block.rect.minY - merged.maxY
                let spansMeet = block.rect.minX <= merged.maxX + mergeSpanTolerance
                    && block.rect.maxX >= merged.minX - mergeSpanTolerance
                if gap <= allowedGap && spansMeet {
                    clusters[clusters.count - 1].append(block)
                    continue
                }
            }
            clusters.append([block])
        }

        return clusters.compactMap { cluster -> NormalizedRect? in
            guard let union = unionRect(of: cluster) else { return nil }
            let snapped = snap(union, to: ink)
            let padded = NormalizedRect(
                x: snapped.minX - paddingX,
                y: snapped.minY - paddingY,
                width: snapped.width + paddingX * 2,
                height: snapped.height + paddingY * 2
            )
            return clamped(padded)
        }
    }

    private static func unionRect(of blocks: [GroundedBlock]) -> NormalizedRect? {
        blocks.reduce(nil as NormalizedRect?) { partial, block in
            partial.map { $0.union(block.rect) } ?? block.rect
        }
    }

    /// Grow the rect to the ink it narrowly missed, by at most a three-cell
    /// halo on each side.
    private static func snap(_ rect: NormalizedRect, to ink: InkMaskGrid) -> NormalizedRect {
        let haloX = min(halo, CGFloat(maxHaloCells) / CGFloat(max(ink.maskWidth, 1)))
        let haloY = min(halo, CGFloat(maxHaloCells) / CGFloat(max(ink.maskHeight, 1)))
        let search = NormalizedRect(
            x: rect.minX - haloX,
            y: rect.minY - haloY,
            width: rect.width + haloX * 2,
            height: rect.height + haloY * 2
        ).clamped()
        guard let found = ink.inkBounds(in: search) else { return rect }
        return rect.union(found)
    }

    /// Keep the highlight on the page and out of the score gutter, without
    /// ever returning an empty rectangle.
    private static func clamped(_ rect: NormalizedRect) -> NormalizedRect {
        var minX = max(rect.minX, minEdge)
        var maxX = min(rect.maxX, gutterLimit)
        if maxX - minX < minimumExtent { minX = max(minEdge, maxX - minimumExtent) }
        if maxX - minX < minimumExtent { maxX = minX + minimumExtent }
        var minY = max(rect.minY, minEdge)
        var maxY = min(rect.maxY, maxEdge)
        if maxY - minY < minimumExtent { minY = max(minEdge, maxY - minimumExtent) }
        if maxY - minY < minimumExtent { maxY = minY + minimumExtent }
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private struct GroupKey: Hashable {
        let questionID: String
        let verdict: GradingVerdict

        var identifier: String { questionID + "-" + verdict.rawValue }
    }
}
