import CoreGraphics
import Foundation

/// Classifies teacher strokes drawn on the paper as a tick or a cross so the
/// nearest question can be accepted or rejected without touching UI.
///
/// Heuristics (deliberately conservative — unrecognized strokes stay as ink):
///   - one stroke sweeping down then sharply up-and-right (one corner) → tick
///   - two roughly-diagonal strokes whose main segments intersect → cross
enum MarkGestureClassifier {
    enum Verdict: Equatable {
        case tick
        case cross
        case none
    }

    static func classify(strokes: [[CGPoint]]) -> Verdict {
        let cleaned = strokes
            .map { resample($0, count: 24) }
            .filter { $0.count >= 8 && boundingSize($0).width > 8 && boundingSize($0).height > 8 }
        guard !cleaned.isEmpty else { return .none }

        switch cleaned.count {
        case 1:
            return isTickShape(cleaned[0]) ? .tick : .none
        case 2:
            return twoStrokeVerdict(cleaned[0], cleaned[1])
        default:
            return .none
        }
    }

    static func center(of strokes: [[CGPoint]]) -> CGPoint {
        let all = strokes.flatMap { $0 }
        guard !all.isEmpty else { return .zero }
        let xs = all.map(\.x), ys = all.map(\.y)
        return CGPoint(x: (xs.min()! + xs.max()!) / 2, y: (ys.min()! + ys.max()!) / 2)
    }

    // MARK: - Tick

    /// A tick ends higher and further right than it started, with one sharp
    /// turn low in the stroke. The old test read the *net* direction of the
    /// first third, which a tick drawn with a short opening hook — i.e. most
    /// ticks — fails, so roughly one in three was ignored.
    private static func isTickShape(_ points: [CGPoint]) -> Bool {
        guard points.count >= 8,
              let first = points.first,
              let last = points.last
        else { return false }
        let size = boundingSize(points)
        guard size.width > 8, size.height > 8 else { return false }

        // Rises: finishes to the right of where it began, and higher.
        guard last.x - first.x > size.width * 0.25,
              last.y < first.y - size.height * 0.15
        else { return false }

        // The bottom of the stroke is the turn, and it has to be a real one.
        guard let lowest = points.enumerated().max(by: { $0.element.y < $1.element.y })?.offset,
              lowest > 0, lowest < points.count - 2,
              angle(at: lowest, in: points) > 35
        else { return false }

        // A hurried hand shows a wobble or two; digits and zigzags show more.
        let sharpCorners = (1..<(points.count - 1))
            .filter { angle(at: $0, in: points) > 55 }
            .count
        return sharpCorners <= 3
    }

    /// Turn angle in degrees at `index`, over a one-point span either side.
    private static func angle(at index: Int, in points: [CGPoint]) -> CGFloat {
        guard index > 0, index < points.count - 1 else { return 0 }
        let previous = points[index - 1]
        let current = points[index]
        let next = points[index + 1]
        let v1 = CGVector(dx: current.x - previous.x, dy: current.y - previous.y)
        let v2 = CGVector(dx: next.x - current.x, dy: next.y - current.y)
        let l1 = sqrt(v1.dx * v1.dx + v1.dy * v1.dy)
        let l2 = sqrt(v2.dx * v2.dx + v2.dy * v2.dy)
        guard l1 > 0.01, l2 > 0.01 else { return 0 }
        let cosine = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
        return acos(max(-1, min(1, cosine))) * 180 / .pi
    }

    // MARK: - Two-stroke gestures

    /// Teachers draw two-stroke marks: a V-shaped tick (the two segments share
    /// an endpoint) or a cross (the segments cross mid-way). The parametric
    /// intersection position tells them apart.
    private static func twoStrokeVerdict(_ a: [CGPoint], _ b: [CGPoint]) -> Verdict {
        guard isDiagonalSweep(a), isDiagonalSweep(b) else { return .none }
        guard let a1 = a.first, let a2 = a.last, let b1 = b.first, let b2 = b.last else { return .none }
        guard let (tA, tB) = segmentIntersection(a1, a2, b1, b2) else { return .none }

        let endNearA = tA < 0.22 || tA > 0.78
        let endNearB = tB < 0.22 || tB > 0.78
        if endNearA && endNearB { return .tick }   // V shape, joined at an end
        if !endNearA && !endNearB { return .cross } // meets in the middle
        return .none
    }

    // MARK: - Geometry helpers

    private static func resample(_ raw: [CGPoint], count: Int) -> [CGPoint] {
        guard raw.count > 1 else { return raw }
        var samples: [CGPoint] = []
        let step = max(1, raw.count / count)
        var index = 0
        while index < raw.count {
            samples.append(raw[index])
            index += step
        }
        if let last = raw.last, samples.last != last {
            samples.append(last)
        }
        return samples
    }

    private static func boundingSize(_ points: [CGPoint]) -> CGSize {
        guard let minX = points.map(\.x).min(),
              let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(),
              let maxY = points.map(\.y).max() else { return .zero }
        return CGSize(width: maxX - minX, height: maxY - minY)
    }

    private static func isDiagonalSweep(_ points: [CGPoint]) -> Bool {
        let size = boundingSize(points)
        guard size.width > 12, size.height > 12 else { return false }
        let ratio = size.width / max(size.height, 1)
        return ratio > 0.35 && ratio < 2.8
    }

    /// Parametric intersection of two segments, where t runs along the first
    /// segment and u along the second (0…1). nil when parallel or disjoint.
    private static func segmentIntersection(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ p4: CGPoint) -> (CGFloat, CGFloat)? {
        let d1x = p2.x - p1.x
        let d1y = p2.y - p1.y
        let d2x = p4.x - p3.x
        let d2y = p4.y - p3.y
        let denom = d1x * d2y - d1y * d2x
        guard abs(denom) > 1e-6 else { return nil }
        let t = ((p3.x - p1.x) * d2y - (p3.y - p1.y) * d2x) / denom
        let u = ((p3.x - p1.x) * d1y - (p3.y - p1.y) * d1x) / denom
        guard t >= 0, t <= 1, u >= 0, u <= 1 else { return nil }
        return (t, u)
    }
}
