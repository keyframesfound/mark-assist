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

    /// A tick: sweeps down-right, turns once, then sweeps up-and-right.
    private static func isTickShape(_ points: [CGPoint]) -> Bool {
        guard points.count >= 8 else { return false }
        let (first, last) = sweep(points)
        // Starts sweeping downward, finishes sweeping up-and-right.
        guard first.dy > 0, last.dy < 0, last.dx > 0 else { return false }

        // A sloppy tick can show two or three corners — a hurried Pencil
        // stroke wobbles, and rejecting it because it wobbled is how ticks
        // appeared to be ignored.
        var corners = 0
        for index in 1..<(points.count - 1) {
            let previous = points[index - 1]
            let current = points[index]
            let next = points[index + 1]
            let v1 = CGVector(dx: current.x - previous.x, dy: current.y - previous.y)
            let v2 = CGVector(dx: next.x - current.x, dy: next.y - current.y)
            let l1 = sqrt(v1.dx * v1.dx + v1.dy * v1.dy)
            let l2 = sqrt(v2.dx * v2.dx + v2.dy * v2.dy)
            guard l1 > 1, l2 > 1 else { continue }
            let cosine = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
            let angle = acos(max(-1, min(1, cosine))) * 180 / .pi
            if angle > 50 { corners += 1 }
        }
        return (1...3).contains(corners)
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

    /// Net direction of the first / last third of the stroke.
    private static func sweep(_ points: [CGPoint]) -> (first: CGVector, last: CGVector) {
        let n = max(3, points.count / 3)
        func vector(_ slice: ArraySlice<CGPoint>) -> CGVector {
            guard let first = slice.first, let last = slice.last else { return .zero }
            return CGVector(dx: last.x - first.x, dy: last.y - first.y)
        }
        return (vector(points.prefix(n)), vector(points.suffix(n)))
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
