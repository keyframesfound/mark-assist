import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The score column's contract is not "near the answer" but "1 above 2 above
/// 3", every time. These pin the hard invariant the feed and the exporter will
/// rely on.
final class ScoreBoxLayoutEngineTests: XCTestCase {
    private func request(
        _ questionID: String,
        _ canonicalIndex: Int,
        anchorY: CGFloat,
        highlightRightEdge: CGPoint? = nil
    ) -> ScoreBoxLayoutEngine.Request {
        ScoreBoxLayoutEngine.Request(
            questionID: questionID,
            canonicalIndex: canonicalIndex,
            awardedMarks: 1,
            maxMarks: 2,
            anchorY: anchorY,
            highlightRightEdge: highlightRightEdge
        )
    }

    private func assertMonotonic(
        _ boxes: [ResolvedScoreBox],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for index in 1..<boxes.count {
            let previous = boxes[index - 1]
            let next = boxes[index]
            XCTAssertLessThan(
                previous.rect.maxY,
                next.rect.minY,
                "box \(previous.canonicalIndex) and box \(next.canonicalIndex) overlap",
                file: file,
                line: line
            )
            XCTAssertLessThan(
                previous.canonicalIndex,
                next.canonicalIndex,
                "boxes out of canonical order",
                file: file,
                line: line
            )
        }
        // A hair of tolerance for the floating-point shift: the engine's
        // arithmetic is what decides the page, not a 1e-16 rounding.
        let tolerance: CGFloat = 1e-9
        for box in boxes {
            XCTAssertGreaterThanOrEqual(
                box.rect.minY,
                ScoreBoxLayoutEngine.topMargin - tolerance,
                file: file,
                line: line
            )
            XCTAssertLessThanOrEqual(
                box.rect.maxY,
                ScoreBoxLayoutEngine.bottomMargin + tolerance,
                file: file,
                line: line
            )
        }
    }

    func testShuffledQuestionsStillRunDownInCanonicalOrder() {
        // Q3 was answered above Q2: the paper's physics says 3, 2; the
        // column must still read 1, 2, 3 downwards.
        let boxes = ScoreBoxLayoutEngine.resolve(
            requests: [
                request("Q3", 2, anchorY: 0.30),
                request("Q1", 0, anchorY: 0.10),
                request("Q2", 1, anchorY: 0.60),
            ],
            pageIndex: 0
        )

        XCTAssertEqual(boxes.map(\.canonicalIndex), [0, 1, 2])
        XCTAssertEqual(boxes.map(\.questionID), ["Q1", "Q2", "Q3"])
        assertMonotonic(boxes)
    }

    func testEighteenQuestionsFitInsideTheMarginsWithoutOverlap() {
        let requests = (0..<18).map { index in
            request("Q\(index + 1)", index, anchorY: 0.03 + CGFloat(index) * 0.05)
        }

        let boxes = ScoreBoxLayoutEngine.resolve(requests: requests, pageIndex: 0)

        XCTAssertEqual(boxes.count, 18)
        assertMonotonic(boxes)
        XCTAssertEqual(boxes.last?.canonicalIndex, 17)
    }

    func testAnchorsAllAtTheBottomStillFit() {
        // Every answer ends at the foot of the page. The column is pushed up
        // whole, never left hanging off the paper.
        let requests = (0..<12).map { index in
            request("Q\(index + 1)", index, anchorY: 0.95)
        }

        let boxes = ScoreBoxLayoutEngine.resolve(requests: requests, pageIndex: 0)

        assertMonotonic(boxes)
    }

    func testBoxGeometryIsTheAgreedGutterColumn() {
        let boxes = ScoreBoxLayoutEngine.resolve(
            requests: [request("Q1", 0, anchorY: 0.2)],
            pageIndex: 0
        )

        XCTAssertEqual(boxes[0].rect.minX, 0.885, accuracy: 0.0001)
        XCTAssertEqual(boxes[0].rect.width, 0.095, accuracy: 0.0001)
        XCTAssertEqual(boxes[0].rect.height, 0.042, accuracy: 0.0001)
        XCTAssertEqual(boxes[0].id, "score-Q1")
        XCTAssertEqual(boxes[0].awardedMarks, 1)
        XCTAssertEqual(boxes[0].maxMarks, 2)
    }

    func testConnectorAppearsWhenTheBoxIsPushedAwayFromItsAnswer() {
        // Both answers end at 0.10: the second box is pushed below the first
        // and is far enough from its own answer to need a line.
        let boxes = ScoreBoxLayoutEngine.resolve(
            requests: [
                request("Q1", 0, anchorY: 0.10, highlightRightEdge: CGPoint(x: 0.60, y: 0.10)),
                request("Q2", 1, anchorY: 0.10, highlightRightEdge: CGPoint(x: 0.62, y: 0.10)),
            ],
            pageIndex: 0
        )

        XCTAssertFalse(boxes[0].needsConnector)
        XCTAssertNil(boxes[0].anchorPoint)
        XCTAssertTrue(boxes[1].needsConnector)
        XCTAssertEqual(boxes[1].anchorPoint?.y ?? -1, 0.10, accuracy: 0.0001)
        XCTAssertEqual(boxes[1].anchorPoint?.x ?? -1, 0.62, accuracy: 0.0001)
    }

    func testNoConnectorWhenTheBoxSitsBesideItsAnswer() {
        let boxes = ScoreBoxLayoutEngine.resolve(
            requests: [request("Q1", 0, anchorY: 0.50)],
            pageIndex: 0
        )

        XCTAssertFalse(boxes[0].needsConnector)
        XCTAssertNil(boxes[0].anchorPoint)
    }

    func testEmptyInputProducesNoBoxes() {
        XCTAssertTrue(ScoreBoxLayoutEngine.resolve(requests: [], pageIndex: 0).isEmpty)
    }
}
