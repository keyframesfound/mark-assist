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
            .map { smoothed(resample($0, count: 24)) }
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

    /// Two strokes with a pen lift between them, judged as the one gesture
    /// the hand actually made. A V tick is a tick; the two strokes of a "2"
    /// are not, even though they meet at an endpoint — the concatenated
    /// polyline ends low, like any digit.
    static func classify(joined first: [CGPoint], _ second: [CGPoint]) -> Verdict {
        let path = smoothed(resample(first + second, count: 24))
        guard path.count >= 8, boundingSize(path).width > 8, boundingSize(path).height > 8
        else { return .none }
        return isTickShape(path) ? .tick : .none
    }

    /// Every tick drawn in this ink, by centre.
    ///
    /// Used when the teacher erases: the number of ticks still on the page is
    /// the score, so a deleted tick has to take its mark with it.
    static func tickCentres(in strokes: [[CGPoint]]) -> [CGPoint] {
        var centres: [CGPoint] = []
        var index = 0
        while index < strokes.count {
            let single = strokes[index]
            if classify(strokes: [single]) == .tick {
                centres.append(center(of: [single]))
                index += 1
                continue
            }
            if index + 1 < strokes.count,
               classify(joined: single, strokes[index + 1]) == .tick {
                centres.append(center(of: [single, strokes[index + 1]]))
                index += 2
                continue
            }
            index += 1
        }
        return centres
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
              angle(at: lowest, in: points) > 30
        else { return false }

        // A hurried hand shows a wobble or two; digits and zigzags show more.
        let sharpCorners = (1..<(points.count - 1))
            .filter { angle(at: $0, in: points) > 55 }
            .count
        return sharpCorners <= 3
    }

    /// Turn angle in degrees at `index`, measured across `span` samples either
    /// side. A single-sample span reads the jitter of a real Pencil stroke as a
    /// corner, which is how a clean tick got rejected for wobbling.
    private static func angle(at index: Int, in points: [CGPoint], span: Int = 2) -> CGFloat {
        let before = max(0, index - span)
        let after = min(points.count - 1, index + span)
        guard before < index, index < after else { return 0 }
        let previous = points[before]
        let current = points[index]
        let next = points[after]
        let v1 = CGVector(dx: current.x - previous.x, dy: current.y - previous.y)
        let v2 = CGVector(dx: next.x - current.x, dy: next.y - current.y)
        let l1 = sqrt(v1.dx * v1.dx + v1.dy * v1.dy)
        let l2 = sqrt(v2.dx * v2.dx + v2.dy * v2.dy)
        guard l1 > 0.01, l2 > 0.01 else { return 0 }
        let cosine = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
        return acos(max(-1, min(1, cosine))) * 180 / .pi
    }

    /// Two strokes that cross like an X. Intersection alone is not enough —
    /// the strokes of a handwritten "2" also meet, and reading them as a cross
    /// zeroed the question. The arms of an X cover the same patch of paper;
    /// a digit's strokes stack.
    static func isCross(_ first: [CGPoint], _ second: [CGPoint]) -> Bool {
        guard isDiagonalSweep(first), isDiagonalSweep(second),
              let a1 = first.first, let a2 = first.last,
              let b1 = second.first, let b2 = second.last,
              let (tA, tB) = segmentIntersection(a1, a2, b1, b2)
        else { return false }
        guard !(tA < 0.22 || tA > 0.78), !(tB < 0.22 || tB > 0.78) else { return false }
        return boundingOverlap(first, second) > 0.45
    }

    /// Intersection-over-union of the two strokes' bounding boxes.
    private static func boundingOverlap(_ a: [CGPoint], _ b: [CGPoint]) -> CGFloat {
        let ra = boundingRect(a)
        let rb = boundingRect(b)
        let intersection = ra.intersection(rb)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        let union = ra.width * ra.height + rb.width * rb.height
            - intersection.width * intersection.height
        guard union > 0 else { return 0 }
        return (intersection.width * intersection.height) / union
    }

    private static func boundingRect(_ points: [CGPoint]) -> CGRect {
        guard let minX = points.map(\.x).min(),
              let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(),
              let maxY = points.map(\.y).max() else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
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

    /// Uniform arc-length resampling. The old version dropped every Nth raw
    /// point, so a quick flick with six samples failed the `>= 8` guard and was
    /// silently not a tick, while a slow stroke kept hundreds of jittery
    /// points that made the corner test arbitrary. Every stroke now arrives as
    /// the same even polyline.
    private static func resample(_ raw: [CGPoint], count: Int) -> [CGPoint] {
        guard raw.count > 1 else { return raw }
        var cumulative: [CGFloat] = [0]
        cumulative.reserveCapacity(raw.count)
        for index in 1..<raw.count {
            let dx = raw[index].x - raw[index - 1].x
            let dy = raw[index].y - raw[index - 1].y
            cumulative.append(cumulative[index - 1] + sqrt(dx * dx + dy * dy))
        }
        guard let total = cumulative.last, total > 0 else { return raw }

        let steps = max(count, 16)
        var samples: [CGPoint] = []
        samples.reserveCapacity(steps + 1)
        var segment = 1
        for step in 0...steps {
            let target = total * CGFloat(step) / CGFloat(steps)
            while segment < raw.count - 1, cumulative[segment] < target { segment += 1 }
            let start = cumulative[segment - 1]
            let end = cumulative[segment]
            let t = end > start ? min(max((target - start) / (end - start), 0), 1) : 0
            let p0 = raw[segment - 1]
            let p1 = raw[segment]
            samples.append(CGPoint(
                x: p0.x + (p1.x - p0.x) * t,
                y: p0.y + (p1.y - p0.y) * t
            ))
        }
        return samples
    }

    /// A light 1-2-1 pass: a Pencil stroke wobbles by a point or two, and the
    /// corner test should see the shape, not the tremor.
    private static func smoothed(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 4 else { return points }
        var out = points
        for index in 1..<(points.count - 1) {
            out[index] = CGPoint(
                x: (points[index - 1].x + points[index].x * 2 + points[index + 1].x) / 4,
                y: (points[index - 1].y + points[index].y * 2 + points[index + 1].y) / 4
            )
        }
        return out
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
