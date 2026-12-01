import CoreGraphics
import Foundation

/// Lays a page's score boxes out as one strict column.
///
/// The shipped ScoreBox.placements keeps every box beside its own answer. That
/// is right for a teacher writing marks by hand, but it cannot promise that
/// box 2 sits below box 1: when two answers share a row the boxes do too.
/// This engine is the other contract — canonical 1, 2, 3 straight down the
/// margin — for the feed and the exporter that will draw from resolved
/// geometry. It never touches ScoreBox.swift.
enum ScoreBoxLayoutEngine {
    struct Request: Equatable, Sendable {
        let questionID: String
        let canonicalIndex: Int
        let awardedMarks: Double
        let maxMarks: Double
        /// Where the answer ends, as a page fraction down the page.
        let anchorY: CGFloat
        /// The right edge of the question's highlight, when it has one. Used
        /// only as the connector's landing point.
        let highlightRightEdge: CGPoint?
    }

    static let boxX: CGFloat = 0.885
    static let boxWidth: CGFloat = 0.095
    static let boxHeight: CGFloat = 0.042
    /// The breathing room the column prefers between boxes.
    static let minGap: CGFloat = 0.012
    /// Tighter values used only when a full-height column cannot fit.
    static let tightGap: CGFloat = 0.005
    static let tightHeight: CGFloat = 0.032
    static let topMargin: CGFloat = 0.03
    static let bottomMargin: CGFloat = 0.97
    /// A box further than this from its answer needs a connector line.
    static let connectorThreshold: CGFloat = 0.045
    static let minimumGap: CGFloat = 0.0005

    static func resolve(requests: [Request], pageIndex: Int) -> [ResolvedScoreBox] {
        guard !requests.isEmpty else { return [] }

        // Canonical order is the whole contract. Ties fall back to the
        // reference itself so two runs over the same page agree.
        let ordered = requests.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.canonicalIndex != rhs.element.canonicalIndex {
                    return lhs.element.canonicalIndex < rhs.element.canonicalIndex
                }
                if lhs.element.questionID != rhs.element.questionID {
                    return lhs.element.questionID < rhs.element.questionID
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var height = boxHeight
        var gap = minGap
        var tops = stack(ordered, height: height, gap: gap)

        if let last = tops.last, last + height > bottomMargin {
            // Slide the whole column up first: every gap survives, and a
            // column that only just overflows needs nothing else.
            var overflow = last + height - bottomMargin
            let slack = max((tops.first ?? topMargin) - topMargin, 0)
            let shift = min(overflow, slack)
            if shift > 0 {
                tops = tops.map { $0 - shift }
                overflow -= shift
            }
            if overflow > 0 {
                height = tightHeight
                gap = tightGap
                tops = stack(ordered, height: height, gap: gap)
                let tighterOverflow = (tops.last ?? topMargin) + height - bottomMargin
                if tighterOverflow > 0 {
                    let tighterSlack = max((tops.first ?? topMargin) - topMargin, 0)
                    let tighterShift = min(tighterOverflow, tighterSlack)
                    if tighterShift > 0 {
                        tops = tops.map { $0 - tighterShift }
                    }
                    if tighterOverflow - tighterShift > 0 {
                        (height, gap, tops) = compressed(ordered, height: height, gap: gap)
                    }
                }
            }
        }

        return zip(ordered, tops).map { request, top in
            let rect = NormalizedRect(x: boxX, y: top, width: boxWidth, height: height)
            let needsConnector = abs(rect.midY - request.anchorY) > connectorThreshold
            let anchorX = min(max(request.highlightRightEdge?.x ?? 0.86, 0.01), 0.87)
            let anchorPoint = needsConnector
                ? CGPoint(x: anchorX, y: min(max(request.anchorY, 0.01), 0.99))
                : nil
            return ResolvedScoreBox(
                id: "score-" + request.questionID,
                questionID: request.questionID,
                canonicalIndex: request.canonicalIndex,
                awardedMarks: request.awardedMarks,
                maxMarks: request.maxMarks,
                rect: rect,
                anchorPoint: anchorPoint,
                needsConnector: needsConnector
            )
        }
    }

    /// Each box starts at its own answer or below the previous box, whichever
    /// is lower. The cursor is what makes the column strictly monotonic.
    private static func stack(
        _ requests: [Request],
        height: CGFloat,
        gap: CGFloat
    ) -> [CGFloat] {
        var tops: [CGFloat] = []
        tops.reserveCapacity(requests.count)
        var cursor = topMargin
        for request in requests {
            let top = max(request.anchorY, cursor)
            tops.append(top)
            cursor = top + height + gap
        }
        return tops
    }

    /// The last resort for a page too short for even the tightened column:
    /// spend the free height uniformly rather than let a box run off the page
    /// or land on its neighbour.
    private static func compressed(
        _ requests: [Request],
        height: CGFloat,
        gap: CGFloat
    ) -> (CGFloat, CGFloat, [CGFloat]) {
        let count = CGFloat(requests.count)
        let available = max(bottomMargin - topMargin, minimumGap)
        var effectiveGap = min(gap, minimumGap)
        var effectiveHeight = height
        if count > 1 {
            let needed = count * effectiveHeight + (count - 1) * effectiveGap
            if needed > available {
                effectiveGap = min(effectiveGap, minimumGap)
                effectiveHeight = max((available - (count - 1) * effectiveGap) / count, 0)
            }
        } else {
            effectiveHeight = min(effectiveHeight, available)
        }
        var tops: [CGFloat] = []
        var top = topMargin
        for _ in requests {
            tops.append(top)
            top += effectiveHeight + effectiveGap
        }
        return (effectiveHeight, effectiveGap, tops)
    }
}
