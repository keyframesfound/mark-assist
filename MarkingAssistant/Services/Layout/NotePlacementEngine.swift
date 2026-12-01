import CoreGraphics
import Foundation

/// Seats AI notes where they cover nothing worth reading.
///
/// A note has no coordinates: it knows the writing it comments on and nothing
/// else. The page already knows where the printed text, the student's ink, the
/// highlights and the score gutter are, so placement is a small optimisation
/// over that map instead of a guess. The cost grid is coarse (48 x 64 cells),
/// its integral image makes any candidate four lookups, and each placement is
/// stamped so later notes avoid it.
enum NotePlacementEngine {
    struct Request: Equatable, Sendable {
        let id: String
        let text: String
        let verdict: GradingVerdict
        let targetHighlightRect: NormalizedRect
        /// The question this note belongs to. A note's own id is unique per
        /// note, not per question, so the canvas would lose the link back to
        /// the mark it explains if it had only the id.
        var questionID: String? = nil
    }

    // Weights per grid cell. Student ink and other notes dominate distance,
    // so a further slot is always worth taking over a covered one.
    static let printedWeight = 800
    static let inkWeight = 1200
    static let highlightWeight = 400
    static let gutterWeight = 1000
    static let marginWeight = 1000
    static let occupiedWeight = 1500
    static let placementWeight = 1500
    /// One page fraction of centre distance costs this much: far enough to
    /// prefer an adjacent slot over a distant one, close enough that a free
    /// slot always beats a one-cell ink overlap.
    static let distanceWeight: Double = 350

    static let maxWidth: CGFloat = 0.24
    static let minWidth: CGFloat = 0.14
    static let lineHeight: CGFloat = 0.019
    static let padding: CGFloat = 0.008
    static let maxHeight: CGFloat = 0.26
    static let gap: CGFloat = 0.008
    static let glyphWidth: CGFloat = 0.0098

    /// Zone order is also tie-break order: right, below, left, above.
    static let zoneBonuses: [Double] = [0, 15, 25, 40]
    /// Beyond this centre distance from its target, a note draws a leader.
    static let leaderThreshold: CGFloat = 0.025

    static func resolve(
        requests: [Request],
        ink: InkMaskGrid,
        occupied: [NormalizedRect],
        pageIndex: Int
    ) -> [ResolvedAINote] {
        guard !requests.isEmpty else { return [] }

        let cols = max(ink.occupancyCols, 1)
        let rows = max(ink.occupancyRows, 1)
        let targets = requests.map(\.targetHighlightRect)
        var weights = baseWeights(cols: cols, rows: rows, ink: ink, targets: targets)
        for rect in occupied {
            stamp(rect, in: &weights, cols: cols, rows: rows, buffer: 0, weight: occupiedWeight)
        }
        var integral = IntegralImage(weights: weights, cols: cols, rows: rows)

        // Top-to-bottom order means a note placed earlier can only push a
        // later one downwards or sideways, never into ground it never saw.
        let ordered = requests.enumerated()
            .sorted { lhs, rhs in
                let left = lhs.element.targetHighlightRect
                let right = rhs.element.targetHighlightRect
                if left.minY != right.minY { return left.minY < right.minY }
                if left.minX != right.minX { return left.minX < right.minX }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var notes: [ResolvedAINote] = []
        notes.reserveCapacity(ordered.count)
        var placed: [NormalizedRect] = []
        for request in ordered {
            let size = sizeFor(text: request.text)
            let candidates = candidateRects(for: request.targetHighlightRect, size: size)
            var best: (rect: NormalizedRect, cost: Double, violations: Int)?
            for (index, candidate) in candidates.enumerated() {
                let cells = cellRange(candidate, cols: cols, rows: rows, buffer: 0)
                let overlap = Double(integral.sum(cells))
                let distance = Double(candidate.distance(to: request.targetHighlightRect))
                let bonus = index < zoneBonuses.count ? zoneBonuses[index] : zoneBonuses.last ?? 0
                let cost = overlap + distanceWeight * distance + bonus
                // Cost alone ranks a distant free slot above a near covered
                // one. A slot that sits on writing or another note is worse
                // than any cost difference, so it is only taken when nothing
                // clean exists.
                let violations = (obstructsInk(candidate, ink: ink) ? 1 : 0)
                    + (placed.contains { $0.intersects(candidate) } ? 1 : 0)
                if best == nil
                    || violations < best!.violations
                    || (violations == best!.violations && cost < best!.cost) {
                    best = (candidate, cost, violations)
                }
            }
            guard let chosen = best?.rect else { continue }

            stamp(chosen, in: &weights, cols: cols, rows: rows, buffer: 1, weight: placementWeight)
            integral = IntegralImage(weights: weights, cols: cols, rows: rows)
            placed.append(chosen)

            let leader = leaderEndpoints(target: request.targetHighlightRect, note: chosen)
            notes.append(
                ResolvedAINote(
                    id: request.id,
                    questionID: request.questionID ?? request.id,
                    text: request.text,
                    verdict: request.verdict,
                    rect: chosen,
                    targetHighlightRect: request.targetHighlightRect,
                    leaderStart: leader?.start,
                    leaderEnd: leader?.end
                )
            )
        }
        return notes
    }

    // MARK: - Sizing

    static func sizeFor(text: String) -> CGSize {
        let length = max(text.count, 1)
        let width = min(maxWidth, max(minWidth, 0.055 + 0.0011 * CGFloat(length)))
        let usable = max(width - padding * 2, glyphWidth)
        let charactersPerLine = max(Int(usable / glyphWidth), 1)
        let lines = max(Int((Double(length) / Double(charactersPerLine)).rounded(.up)), 1)
        let height = min(maxHeight, CGFloat(lines) * lineHeight + padding * 2)
        return CGSize(width: width, height: height)
    }

    // MARK: - Candidates

    /// The score-box gutter. A note that reaches past this is drawn underneath
    /// the marks column, so no candidate may end here.
    static let gutterLimit: CGFloat = 0.865

    /// Vertical offsets searched beside the answer. Four slots were too few:
    /// on a dense worksheet the answer fills the column and every one of them
    /// lands on ink. Scoring is four array reads per candidate, so the search
    /// can afford a ring.
    static let verticalOffsets: [CGFloat] = [0, -0.03, 0.03, -0.06, 0.06, -0.10, 0.10, -0.15, 0.15]
    /// Horizontal offsets searched above and below the answer.
    private static let horizontalOffsets: [CGFloat] = [0, -0.5, 0.5, -1.0, 1.0]

    /// Around the target, in the order the eye looks for a margin note:
    /// beside it, then below, then above.
    static func candidateRects(for target: NormalizedRect, size: CGSize) -> [NormalizedRect] {
        let width = min(size.width, 1)
        let height = min(size.height, 1)
        var rects: [NormalizedRect] = []
        rects.reserveCapacity(28)

        // Beside the answer. Each side is searched down the page so a note can
        // step past the line it belongs to and land in the gap beyond it.
        for offset in verticalOffsets {
            rects.append(place(x: target.maxX + gap, y: target.minY + offset, width: width, height: height))
            rects.append(place(x: target.minX - gap - width, y: target.minY + offset, width: width, height: height))
        }
        // Below, then above, sliding sideways when the column under the answer
        // is occupied.
        for offset in horizontalOffsets {
            let shift = offset * width
            rects.append(place(x: target.minX + shift, y: target.maxY + gap, width: width, height: height))
            rects.append(place(x: target.minX + shift, y: target.minY - gap - height, width: width, height: height))
        }
        return rects
    }

    private static func place(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> NormalizedRect {
        // The page edge is not the limit on the right: the marks column is.
        let maxX = max(min(1 - width, gutterLimit - width), 0)
        let maxY = max(1 - height, 0)
        return NormalizedRect(
            x: min(max(x, 0), maxX),
            y: min(max(y, 0), maxY),
            width: width,
            height: height
        )
    }

    /// True when any student-ink cell of the fine mask falls inside the rect.
    private static func obstructsInk(_ rect: NormalizedRect, ink: InkMaskGrid) -> Bool {
        let width = max(ink.maskWidth, 1)
        let height = max(ink.maskHeight, 1)
        let c0 = min(max(Int((rect.minX * CGFloat(width)).rounded(.down)), 0), width)
        let c1 = min(max(Int((rect.maxX * CGFloat(width)).rounded(.up)), 0), width)
        let r0 = min(max(Int((rect.minY * CGFloat(height)).rounded(.down)), 0), height)
        let r1 = min(max(Int((rect.maxY * CGFloat(height)).rounded(.up)), 0), height)
        guard c0 < c1, r0 < r1 else { return false }
        for row in r0..<r1 {
            for column in c0..<c1 where ink.ink(row: row, column: column) {
                return true
            }
        }
        return false
    }

    // MARK: - Leader

    /// The shortest line from the note to its answer, or nil when they are
    /// close enough to read as one unit.
    static func leaderEndpoints(
        target: NormalizedRect,
        note: NormalizedRect
    ) -> (start: CGPoint, end: CGPoint)? {
        // Edge to edge, not centre to centre: a wide note parked just beside
        // a wide answer has distant centres but no gap to bridge, and drawing
        // a leader there is noise.
        guard gapDistance(note, target) > leaderThreshold else { return nil }
        // Each end sits on the edge facing the other box. Anchoring the start
        // to the target's own centre put a line through the middle of the
        // student's writing — the one place it must never be drawn.
        let start = clampedPoint(note.center, to: target)
        let end = clampedPoint(target.center, to: note)
        return (start, end)
    }

    /// The empty space between two rects; zero when they touch or overlap.
    static func gapDistance(_ a: NormalizedRect, _ b: NormalizedRect) -> CGFloat {
        let dx = max(max(b.minX - a.maxX, a.minX - b.maxX), 0)
        let dy = max(max(b.minY - a.maxY, a.minY - b.maxY), 0)
        return hypot(dx, dy)
    }

    private static func clampedPoint(_ point: CGPoint, to rect: NormalizedRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, rect.minX), rect.maxX),
            y: min(max(point.y, rect.minY), rect.maxY)
        )
    }

    // MARK: - Grid

    private static func baseWeights(
        cols: Int,
        rows: Int,
        ink: InkMaskGrid,
        targets: [NormalizedRect]
    ) -> [Int] {
        var weights = [Int](repeating: 0, count: cols * rows)
        for row in 0..<rows {
            let cellTop = CGFloat(row) / CGFloat(rows)
            let cellBottom = CGFloat(row + 1) / CGFloat(rows)
            for column in 0..<cols {
                let cellLeft = CGFloat(column) / CGFloat(cols)
                let cellRight = CGFloat(column + 1) / CGFloat(cols)
                var weight = 0

                if ink.printedOccupancy(row: row, column: column) { weight += printedWeight }
                if ink.occupancy(row: row, column: column) { weight += inkWeight }
                if cellRight > 0.87 { weight += gutterWeight }
                if cellLeft < 0.02 || cellRight > 0.98 || cellTop < 0.02 || cellBottom > 0.98 {
                    weight += marginWeight
                }
                let cell = NormalizedRect(
                    x: cellLeft,
                    y: cellTop,
                    width: cellRight - cellLeft,
                    height: cellBottom - cellTop
                )
                if targets.contains(where: { $0.intersects(cell) }) {
                    weight += highlightWeight
                }
                weights[row * cols + column] = weight
            }
        }
        return weights
    }

    private static func stamp(
        _ rect: NormalizedRect,
        in weights: inout [Int],
        cols: Int,
        rows: Int,
        buffer: Int,
        weight: Int
    ) {
        let cells = cellRange(rect, cols: cols, rows: rows, buffer: buffer)
        guard cells.c0 < cells.c1, cells.r0 < cells.r1 else { return }
        for row in cells.r0..<cells.r1 {
            for column in cells.c0..<cells.c1 {
                weights[row * cols + column] += weight
            }
        }
    }

    private static func cellRange(
        _ rect: NormalizedRect,
        cols: Int,
        rows: Int,
        buffer: Int
    ) -> (c0: Int, c1: Int, r0: Int, r1: Int) {
        let c0 = min(max(Int((rect.minX * CGFloat(cols)).rounded(.down)) - buffer, 0), cols)
        let c1 = min(max(Int((rect.maxX * CGFloat(cols)).rounded(.up)) + buffer, 0), cols)
        let r0 = min(max(Int((rect.minY * CGFloat(rows)).rounded(.down)) - buffer, 0), rows)
        let r1 = min(max(Int((rect.maxY * CGFloat(rows)).rounded(.up)) + buffer, 0), rows)
        return (c0, c1, r0, r1)
    }

    /// Summed-area table: any rectangle's weight is four lookups.
    private struct IntegralImage {
        let cols: Int
        let rows: Int
        let stride: Int
        let sums: [Int]

        init(weights: [Int], cols: Int, rows: Int) {
            self.cols = cols
            self.rows = rows
            self.stride = cols + 1
            var sums = [Int](repeating: 0, count: (cols + 1) * (rows + 1))
            for row in 0..<rows {
                var rowSum = 0
                for column in 0..<cols {
                    rowSum += weights[row * cols + column]
                    sums[(row + 1) * stride + column + 1] =
                        sums[row * stride + column + 1] + rowSum
                }
            }
            self.sums = sums
        }

        func sum(_ cells: (c0: Int, c1: Int, r0: Int, r1: Int)) -> Int {
            let c0 = min(max(cells.c0, 0), cols)
            let c1 = min(max(cells.c1, 0), cols)
            let r0 = min(max(cells.r0, 0), rows)
            let r1 = min(max(cells.r1, 0), rows)
            guard c0 < c1, r0 < r1 else { return 0 }
            return sums[r1 * stride + c1]
                - sums[r0 * stride + c1]
                - sums[r1 * stride + c0]
                + sums[r0 * stride + c0]
        }
    }
}
