import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// Builds blocks and ink rasters for the layout engines' tests. It lives in
/// this file and the other layout test files use it: the four engines are one
/// pipeline, and a second copy of the fixture would be a second definition of
/// what a page is.
enum LayoutFixture {
    static func block(
        _ id: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        page: Int = 0,
        order: Int = 0
    ) -> GroundedBlock {
        GroundedBlock(
            id: id,
            pageIndex: page,
            rect: NormalizedRect(x: x, y: y, width: width, height: height),
            readingOrderIndex: order,
            inkDensity: 0.5
        )
    }

    /// A page raster. Pass rects for the cells that are inked, or
    /// `inkEverywhereExcept` for a dense page with one free pocket.
    static func grid(
        pageIndex: Int = 0,
        ink: [NormalizedRect] = [],
        printed: [NormalizedRect] = [],
        inkEverywhereExcept free: NormalizedRect? = nil
    ) -> InkMaskGrid {
        let maskWidth = InkMaskGrid.maskWidth
        let maskHeight = InkMaskGrid.maskHeight
        let cols = InkMaskGrid.occupancyCols
        let rows = InkMaskGrid.occupancyRows

        var inkMask = [UInt8](repeating: 0, count: maskWidth * maskHeight)
        var printedMask = [UInt8](repeating: 0, count: maskWidth * maskHeight)
        for row in 0..<maskHeight {
            for column in 0..<maskWidth {
                let point = CGPoint(
                    x: (CGFloat(column) + 0.5) / CGFloat(maskWidth),
                    y: (CGFloat(row) + 0.5) / CGFloat(maskHeight)
                )
                inkMask[row * maskWidth + column] = inked(
                    point,
                    ink: ink,
                    free: free
                ) ? 1 : 0
                printedMask[row * maskWidth + column] = covers(printed, point) ? 1 : 0
            }
        }

        var occupancyInk = [UInt8](repeating: 0, count: cols * rows)
        var occupancyPrinted = [UInt8](repeating: 0, count: cols * rows)
        for row in 0..<rows {
            for column in 0..<cols {
                let point = CGPoint(
                    x: (CGFloat(column) + 0.5) / CGFloat(cols),
                    y: (CGFloat(row) + 0.5) / CGFloat(rows)
                )
                occupancyInk[row * cols + column] = inked(
                    point,
                    ink: ink,
                    free: free
                ) ? 1 : 0
                occupancyPrinted[row * cols + column] = covers(printed, point) ? 1 : 0
            }
        }

        return InkMaskGrid(
            pageIndex: pageIndex,
            inkMask: inkMask,
            printedMask: printedMask,
            occupancyInk: occupancyInk,
            occupancyPrinted: occupancyPrinted
        )
    }

    private static func inked(
        _ point: CGPoint,
        ink: [NormalizedRect],
        free: NormalizedRect?
    ) -> Bool {
        if let free { return !free.contains(point) }
        return covers(ink, point)
    }

    private static func covers(_ rects: [NormalizedRect], _ point: CGPoint) -> Bool {
        rects.contains { $0.contains(point) }
    }
}

/// A highlight is the model's verdict turned into geometry, so it must cover
/// the writing it was given and nothing else.
final class HighlightLayoutEngineTests: XCTestCase {
    func testThreeFragmentedBlocksCollapseToExactlyOneRect() throws {
        let blocks = [
            LayoutFixture.block("B4", x: 0.60, y: 0.20, width: 0.30, height: 0.03, order: 0),
            LayoutFixture.block("B5", x: 0.62, y: 0.235, width: 0.26, height: 0.03, order: 1),
            LayoutFixture.block("B6", x: 0.64, y: 0.270, width: 0.22, height: 0.03, order: 2),
        ]
        let request = HighlightLayoutEngine.Request(
            questionID: "Q4",
            verdict: .partial,
            blockIDs: ["B6", "B4", "B5"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: blocks,
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertEqual(resolved.count, 1, "one verdict draws one highlight")
        let rect = try XCTUnwrap(resolved.first).rect
        XCTAssertGreaterThan(rect.height, 0.09, "the three fragments' span is covered")
        XCTAssertLessThanOrEqual(rect.maxX, HighlightLayoutEngine.gutterLimit)
        XCTAssertEqual(resolved.first?.id, "Q4-partial")
    }

    func testUnknownBlockIDsAreDroppedWithoutEmittingAnEmptyRect() {
        let blocks = [LayoutFixture.block("B1", x: 0.2, y: 0.2, width: 0.2, height: 0.03)]
        let request = HighlightLayoutEngine.Request(
            questionID: "Q1",
            verdict: .incorrect,
            blockIDs: ["B1", "B99", "B404"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: blocks,
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertEqual(resolved.count, 1)
        XCTAssertGreaterThan(resolved[0].rect.width, 0)
        XCTAssertGreaterThan(resolved[0].rect.height, 0)
    }

    func testARequestWithOnlyUnknownBlocksDrawsNothing() {
        let request = HighlightLayoutEngine.Request(
            questionID: "Q9",
            verdict: .correct,
            blockIDs: ["B99"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: [LayoutFixture.block("B1", x: 0.2, y: 0.2, width: 0.2, height: 0.03)],
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertTrue(resolved.isEmpty)
    }

    func testBlocksOnAnotherPageAreIgnored() {
        let request = HighlightLayoutEngine.Request(
            questionID: "Q1",
            verdict: .correct,
            blockIDs: ["B1"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: [LayoutFixture.block("B1", x: 0.2, y: 0.2, width: 0.2, height: 0.03, page: 1)],
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertTrue(resolved.isEmpty)
    }

    func testBlocksTooFarApartStaySeparate() {
        // Two 0.03-tall lines with a 0.10 gap: well beyond 1.6 line heights,
        // so they are two thoughts and get two highlights.
        let blocks = [
            LayoutFixture.block("B1", x: 0.2, y: 0.20, width: 0.3, height: 0.03),
            LayoutFixture.block("B2", x: 0.2, y: 0.33, width: 0.3, height: 0.03),
        ]
        let request = HighlightLayoutEngine.Request(
            questionID: "Q1",
            verdict: .partial,
            blockIDs: ["B1", "B2"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: blocks,
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertEqual(resolved.count, 2)
        XCTAssertLessThan(resolved[0].rect.maxY, resolved[1].rect.minY)
    }

    func testHighlightNeverCrossesTheScoreGutter() {
        let blocks = [LayoutFixture.block("B1", x: 0.80, y: 0.4, width: 0.18, height: 0.03)]
        let request = HighlightLayoutEngine.Request(
            questionID: "Q2",
            verdict: .correct,
            blockIDs: ["B1"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: blocks,
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertEqual(resolved.count, 1)
        XCTAssertLessThanOrEqual(resolved[0].rect.maxX, 0.87)
        XCTAssertGreaterThan(resolved[0].rect.width, 0)
    }

    func testSnapCatchesInkJustOutsideTheBlock() {
        let block = LayoutFixture.block("B1", x: 0.40, y: 0.40, width: 0.10, height: 0.02)
        // A descender the block missed, inside the halo.
        let ink = LayoutFixture.grid(ink: [NormalizedRect(x: 0.395, y: 0.395, width: 0.11, height: 0.035)])
        let request = HighlightLayoutEngine.Request(
            questionID: "Q1",
            verdict: .partial,
            blockIDs: ["B1"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: [block],
            ink: ink,
            pageIndex: 0
        )

        XCTAssertEqual(resolved.count, 1)
        XCTAssertLessThan(resolved[0].rect.minX, 0.40)
        XCTAssertLessThan(resolved[0].rect.minY, 0.40)
    }

    func testDistantInkIsNeverGrabbed() {
        let block = LayoutFixture.block("B1", x: 0.40, y: 0.40, width: 0.10, height: 0.02)
        // Ink a whole question away must not stretch the highlight.
        let ink = LayoutFixture.grid(ink: [NormalizedRect(x: 0.40, y: 0.55, width: 0.10, height: 0.02)])
        let request = HighlightLayoutEngine.Request(
            questionID: "Q1",
            verdict: .partial,
            blockIDs: ["B1"]
        )

        let resolved = HighlightLayoutEngine.resolve(
            requests: [request],
            blocks: [block],
            ink: ink,
            pageIndex: 0
        )

        XCTAssertEqual(resolved.count, 1)
        XCTAssertLessThan(resolved[0].rect.maxY, 0.47)
    }

    func testOutputIsDeterministicForShuffledInput() {
        let blocks = [
            LayoutFixture.block("B4", x: 0.60, y: 0.20, width: 0.20, height: 0.03),
            LayoutFixture.block("B5", x: 0.60, y: 0.235, width: 0.20, height: 0.03),
            LayoutFixture.block("B6", x: 0.60, y: 0.270, width: 0.20, height: 0.03),
            LayoutFixture.block("B7", x: 0.20, y: 0.60, width: 0.30, height: 0.03),
        ]
        let requests = [
            HighlightLayoutEngine.Request(questionID: "Q2", verdict: .partial, blockIDs: ["B5", "B6"]),
            HighlightLayoutEngine.Request(questionID: "Q1", verdict: .correct, blockIDs: ["B7"]),
            HighlightLayoutEngine.Request(questionID: "Q2", verdict: .partial, blockIDs: ["B4"]),
        ]
        let shuffled = [
            HighlightLayoutEngine.Request(questionID: "Q1", verdict: .correct, blockIDs: ["B7"]),
            HighlightLayoutEngine.Request(questionID: "Q2", verdict: .partial, blockIDs: ["B4"]),
            HighlightLayoutEngine.Request(questionID: "Q2", verdict: .partial, blockIDs: ["B6", "B5"]),
        ]

        let first = HighlightLayoutEngine.resolve(
            requests: requests,
            blocks: blocks,
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )
        let second = HighlightLayoutEngine.resolve(
            requests: shuffled,
            blocks: blocks.reversed(),
            ink: LayoutFixture.grid(),
            pageIndex: 0
        )

        XCTAssertEqual(first, second)
    }

    func testCoordinatorResolvesHighlightsBoxesAndNotesTogether() {
        let grading = AIGradingResult(questions: [
            GradedQuestion(
                questionID: "Q1",
                awardedMarks: 2,
                maxMarks: 2,
                verdict: .correct,
                evidenceBlockIDs: ["B1"]
            ),
            GradedQuestion(
                questionID: "Q2",
                awardedMarks: 1,
                maxMarks: 2,
                verdict: .partial,
                evidenceBlockIDs: ["B2"],
                highlights: [
                    GradedHighlight(
                        verdict: .partial,
                        evidenceBlockIDs: ["B2"],
                        note: "Check the units."
                    )
                ]
            ),
        ])
        let blocks = [
            LayoutFixture.block("B1", x: 0.2, y: 0.10, width: 0.3, height: 0.03, order: 0),
            LayoutFixture.block("B2", x: 0.5, y: 0.50, width: 0.3, height: 0.03, order: 1),
        ]
        let anchors = [
            QuestionAnchor(
                questionID: "Q2",
                canonicalIndex: 1,
                pageIndex: 0,
                anchorRect: NormalizedRect(x: 0.5, y: 0.50, width: 0.3, height: 0.03)
            ),
            QuestionAnchor(
                questionID: "Q1",
                canonicalIndex: 0,
                pageIndex: 0,
                anchorRect: NormalizedRect(x: 0.2, y: 0.10, width: 0.3, height: 0.03)
            ),
        ]

        let layout = PageLayoutCoordinator.resolve(
            pageIndex: 0,
            grading: grading,
            blocks: blocks,
            anchors: anchors,
            ink: LayoutFixture.grid()
        )

        XCTAssertEqual(layout.highlights.count, 2)
        XCTAssertEqual(layout.scoreBoxes.count, 2)
        XCTAssertEqual(layout.scoreBoxes.map(\.canonicalIndex), [0, 1])
        XCTAssertLessThan(layout.scoreBoxes[0].rect.maxY, layout.scoreBoxes[1].rect.minY)
        XCTAssertEqual(layout.notes.count, 1)
        XCTAssertEqual(layout.notes.first?.questionID, "Q2")
    }
}
