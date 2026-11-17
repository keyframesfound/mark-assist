import XCTest
@testable import MarkingAssistant

/// Tick recognition is what turns ink into a score, so the common shapes are
/// pinned down: a one-stroke tick, a V drawn in two strokes, a cross, and the
/// fact that a line which is neither stays plain ink.
final class MarkGestureClassifierTests: XCTestCase {
    private func tickPath() -> [CGPoint] {
        var points: [CGPoint] = []
        for index in 0...12 {
            let t = CGFloat(index) / 12
            points.append(CGPoint(x: 40 * t, y: 50 * t))
        }
        for index in 1...12 {
            let t = CGFloat(index) / 12
            points.append(CGPoint(x: 40 + 60 * t, y: 50 - 90 * t))
        }
        return points
    }

    private func straight(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        (0...12).map { index in
            let t = CGFloat(index) / 12
            return CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
        }
    }

    func testOneStrokeTickIsATick() {
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [tickPath()]), .tick)
    }

    /// A flick is a tick too: a fast Pencil stroke can carry five raw samples.
    /// The old resampler kept them as five points and the classifier's
    /// "at least eight points" guard threw the tick away.
    func testAFastFlickWithFivePointsIsStillATick() {
        let points = [
            CGPoint(x: 0, y: 4),
            CGPoint(x: 8, y: 26),
            CGPoint(x: 20, y: 44),
            CGPoint(x: 60, y: 10),
            CGPoint(x: 96, y: -30),
        ]
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [points]), .tick)
    }

    /// A Pencil stroke trembles. Jitter of a point or two is not a second
    /// corner, and it must not turn a tick into plain ink.
    func testATremblingTickIsStillATick() {
        var points: [CGPoint] = []
        for index in 0...20 {
            let t = CGFloat(index) / 20
            let jitter = CGFloat(index % 2 == 0 ? 1.2 : -1.2)
            points.append(CGPoint(x: 8 * t + jitter, y: 26 * t + jitter))
        }
        for index in 1...20 {
            let t = CGFloat(index) / 20
            let jitter = CGFloat(index % 2 == 0 ? -1.4 : 1.4)
            points.append(CGPoint(x: 8 + 110 * t + jitter, y: 26 - 74 * t + jitter))
        }
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [points]), .tick)
    }

    /// The ticks teachers actually draw in a marking pass: a very short
    /// opening hook, then a long rising arm. The old "first third must sweep
    /// down" rule rejected these — it was the reason one tick in three was
    /// silently ignored.
    func testTickWithAShortOpeningHookIsStillATick() {
        var points: [CGPoint] = []
        for index in 0...3 {
            let t = CGFloat(index) / 3
            points.append(CGPoint(x: 6 * t, y: 18 * t))
        }
        for index in 1...16 {
            let t = CGFloat(index) / 16
            points.append(CGPoint(x: 6 + 120 * t, y: 18 - 70 * t))
        }
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [points]), .tick)
    }

    /// A rising slash is what sits between the two halves of "2/3" — it must
    /// never be read as a tick that adds a mark.
    func testARisingSlashIsNotATick() {
        XCTAssertEqual(
            MarkGestureClassifier.classify(strokes: [straight(from: CGPoint(x: 0, y: 60), to: CGPoint(x: 60, y: 0))]),
            .none
        )
    }

    func testADigitShapeIsNotATick() {
        // A "7": top bar, then a leg down and to the left.
        let seven = straight(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 60, y: 0))
            + straight(from: CGPoint(x: 60, y: 0), to: CGPoint(x: 10, y: 80))
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [seven]), .none)

        // A "3": two right-hand bowls, ending back on the left.
        let three = straight(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 55, y: 25))
            + straight(from: CGPoint(x: 55, y: 25), to: CGPoint(x: 5, y: 55))
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [three]), .none)
    }

    func testEachQuickTickCountsOnItsOwn() {
        // The coordinator settles single-stroke ticks immediately, so three
        // ticks drawn quickly are three classifications, not one batch.
        let tick = tickPath()
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [tick]), .tick)
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [tick]), .tick)
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [tick]), .tick)
    }

    func testVShapedTwoStrokeTickIsOneTick() {
        let a = straight(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 45, y: 60))
        let b = straight(from: CGPoint(x: 45, y: 60), to: CGPoint(x: 110, y: -10))
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [a, b]), .tick)
    }

    func testCrossIsACross() {
        let a = straight(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 100, y: 100))
        let b = straight(from: CGPoint(x: 10, y: 100), to: CGPoint(x: 100, y: 10))
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [a, b]), .cross)
    }

    func testAStraightLineIsNotAMark() {
        XCTAssertEqual(
            MarkGestureClassifier.classify(strokes: [straight(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 80, y: 80))]),
            .none
        )
    }

    func testLargeHandwrittenScoreIsStillRead() {
        // A quickly written "2" beside a big answer. The old gates rejected
        // anything above 240 x 170 points, which is why scores were missed.
        var points: [CGPoint] = []
        for index in 0...30 {
            let t = CGFloat(index) / 30
            points.append(CGPoint(x: 20 + 180 * t, y: 30 + 260 * sin(t * .pi)))
        }
        XCTAssertTrue(WrittenMarkRecognizer.isCompactCluster([points]))
    }

    func testAWideLineIsNotAScore() {
        let line = straight(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 700, y: 50))
        XCTAssertFalse(
            WrittenMarkRecognizer.isCompactCluster([line]),
            "A 700-point underline must never be read as a number"
        )
    }
}

/// The four segments the UI test traces for "2", at page scale. None of them
/// is a mark on its own, and no pair of them is either — a digit that settled
/// itself as a tick (or worse, a cross) is a wrong mark on a real paper.
extension MarkGestureClassifierTests {
    private func blockyTwo() -> [[CGPoint]] {
        func segment(_ from: CGPoint, _ to: CGPoint) -> [CGPoint] {
            (0...14).map { index in
                let t = CGFloat(index) / 14
                return CGPoint(
                    x: from.x + (to.x - from.x) * t,
                    y: from.y + (to.y - from.y) * t
                )
            }
        }
        let points: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 60, y: 90), CGPoint(x: 92, y: 26)),
            (CGPoint(x: 92, y: 26), CGPoint(x: 148, y: 70)),
            (CGPoint(x: 148, y: 70), CGPoint(x: 92, y: 184)),
            (CGPoint(x: 92, y: 184), CGPoint(x: 168, y: 196)),
        ]
        return points.map { segment($0.0, $0.1) }
    }

    func testNoSegmentOfADigitIsAMark() {
        for (index, stroke) in blockyTwo().enumerated() {
            XCTAssertEqual(
                MarkGestureClassifier.classify(strokes: [stroke]),
                .none,
                "segment \(index) of a \"2\" is not a tick"
            )
        }
    }

    func testNoPairOfADigitIsAMark() {
        let strokes = blockyTwo()
        for first in 0..<strokes.count {
            for second in (first + 1)..<strokes.count {
                XCTAssertNotEqual(
                    MarkGestureClassifier.classify(joined: strokes[first], strokes[second]),
                    .tick,
                    "segments \(first)+\(second) of a \"2\" are not a tick"
                )
                XCTAssertFalse(
                    MarkGestureClassifier.isCross(strokes[first], strokes[second]),
                    "segments \(first)+\(second) of a \"2\" are not a cross"
                )
            }
        }
    }
}

/// Erasing has to take the mark with it, so the page is re-read after ink is
/// removed: the ticks left are the score.
extension MarkGestureClassifierTests {
    func testCountsEveryTickLeftOnThePage() {
        let strokes = [tickPath(), tickPath(), tickPath(), straight(from: CGPoint(x: 300, y: 40), to: CGPoint(x: 380, y: 90))]
        XCTAssertEqual(MarkGestureClassifier.tickCentres(in: strokes).count, 3)
    }

    func testAVPairsCountsAsOneTick() {
        let a = straight(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 45, y: 60))
        let b = straight(from: CGPoint(x: 45, y: 60), to: CGPoint(x: 110, y: -10))
        XCTAssertEqual(MarkGestureClassifier.tickCentres(in: [a, b]).count, 1)
    }

    func testADigitLeftOnThePageIsNotATick() {
        let two = [
            straight(from: CGPoint(x: 60, y: 90), to: CGPoint(x: 92, y: 26)),
            straight(from: CGPoint(x: 92, y: 26), to: CGPoint(x: 148, y: 70)),
            straight(from: CGPoint(x: 148, y: 70), to: CGPoint(x: 92, y: 184)),
            straight(from: CGPoint(x: 92, y: 184), to: CGPoint(x: 168, y: 196)),
        ]
        XCTAssertEqual(MarkGestureClassifier.tickCentres(in: two).count, 0)
    }
}
