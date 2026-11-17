import PencilKit
import XCTest
@testable import MarkingAssistant

/// The harvest gate decides whether freshly reported ink gets read as a tick or
/// a written score. Latching a stroke before it was finished is what made ink
/// register "sometimes" — the finished glyph was never looked at again.
final class InkHarvestTests: XCTestCase {
    private func shouldReRead(
        strokes: Int,
        tailPoints: Int,
        settled: Int = 0,
        harvested: Int = 0,
        harvestedTail: Int = -1
    ) -> Bool {
        InkHarvest.shouldReRead(
            strokes: strokes,
            tailPoints: tailPoints,
            settledStrokes: settled,
            harvestedStrokes: harvested,
            harvestedTailPoints: harvestedTail
        )
    }

    func testAFreshStrokeIsRead() {
        XCTAssertTrue(shouldReRead(strokes: 1, tailPoints: 40))
    }

    /// The bug: a stroke paused halfway was harvested, then the finished stroke
    /// arrived with the same count and was ignored.
    func testAStrokeThatGrowsAfterBeingReadIsReadAgain() {
        // Read at 12 points (a pause mid-glyph)…
        XCTAssertTrue(shouldReRead(strokes: 1, tailPoints: 12))
        // …then the pen continues: same stroke, more points.
        XCTAssertTrue(
            shouldReRead(strokes: 1, tailPoints: 90, harvested: 1, harvestedTail: 12),
            "A stroke that grew is not the stroke that was already read"
        )
    }

    func testTheSameStrokeUnchangedIsNotReadTwice() {
        XCTAssertFalse(shouldReRead(strokes: 1, tailPoints: 90, harvested: 1, harvestedTail: 90))
    }

    /// A settled tick keeps its stroke in the count; PencilKit's later
    /// "still growing" notifications must not count it a second time.
    func testInkAlreadyDecidedIsNotReadAgain() {
        XCTAssertFalse(shouldReRead(strokes: 3, tailPoints: 80, settled: 3, harvested: 3, harvestedTail: 80))
    }

    func testANewStrokeAfterADecisionIsRead() {
        XCTAssertTrue(shouldReRead(strokes: 4, tailPoints: 30, settled: 3, harvested: 3, harvestedTail: 80))
    }

    // MARK: End to end, against a real PencilKit canvas

    /// The bug the teacher sees: draw a tick with a pause halfway through it —
    /// the first arm goes down, the pen hesitates, then the long arm goes up.
    /// The paused stroke was harvested and latched, so the finished tick was
    /// never classified and no mark appeared.
    func testATickThatPausesMidStrokeStillLands() {
        let ticked = expectation(description: "the finished tick settles")
        let coordinator = CanvasPageView.Coordinator(
            onDrawingChanged: { _ in },
            onMarkGesture: { verdict, _, _ in
                if verdict == .tick { ticked.fulfill() }
            },
            onWrittenMark: { _, _, _ in },
            scoreBoxes: []
        )
        let canvas = PKCanvasView(frame: CGRect(x: 0, y: 0, width: 1200, height: 1600))
        coordinator.canvas = canvas
        coordinator.pageID = UUID()
        coordinator.primeStrokeCounts()

        let raw = tickStroke().path.interpolatedPoints(by: .distance(4)).map(\.location)
        XCTAssertEqual(MarkGestureClassifier.classify(strokes: [raw]), .tick, "the test's own tick should classify")

        // The pen stops after the down-stroke (the pause), long enough for the
        // coordinator's own pause harvest to read it.
        canvas.drawing = PKDrawing(strokes: [stroke(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 74, y: 108))])
        coordinator.canvasViewDrawingDidChange(canvas)

        let tooEarly = expectation(description: "a half-drawn arm is not a tick")
        tooEarly.isInverted = true
        wait(for: [tooEarly], timeout: 1.4)

        // The pen continues: same stroke, now the full tick.
        canvas.drawing = PKDrawing(strokes: [tickStroke()])
        coordinator.canvasViewDrawingDidChange(canvas)
        coordinator.canvasViewDidEndUsingTool(canvas)

        wait(for: [ticked], timeout: 4)
    }

    private func stroke(from start: CGPoint, to end: CGPoint) -> PKStroke {
        let points = (0...11).map { index -> CGPoint in
            let t = CGFloat(index) / 11
            return CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        }
        return stroke(points: points)
    }

    private func tickStroke() -> PKStroke {
        var points: [CGPoint] = []
        for index in 0...14 {
            let t = CGFloat(index) / 14
            points.append(CGPoint(x: 40 + 34 * t, y: 40 + 68 * t))
        }
        for index in 1...22 {
            let t = CGFloat(index) / 22
            points.append(CGPoint(x: 74 + 96 * t, y: 108 - 96 * t))
        }
        return stroke(points: points)
    }

    private func stroke(points: [CGPoint]) -> PKStroke {
        let controlPoints = points.enumerated().map { index, point in
            PKStrokePoint(
                location: point,
                timeOffset: TimeInterval(index) * 0.01,
                size: CGSize(width: 3, height: 3),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: controlPoints, creationDate: Date())
        )
    }
}
