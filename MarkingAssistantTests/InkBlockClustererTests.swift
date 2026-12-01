import XCTest
@testable import MarkingAssistant

/// Block detection is the step the grader's evidence hangs off: the model names
/// `B7`, and the screen must highlight the thing the model meant. That only
/// holds if clustering is stable and its reading order is the reader's — so the
/// rules are pinned here on synthetic rasters rather than tuned against a real
/// paper where every change looks fine on one page and wrong on the next.
final class InkBlockClustererTests: XCTestCase {
    private let width = InkMaskGrid.maskWidth
    private let height = InkMaskGrid.maskHeight

    /// A grid with the given inclusive rectangles filled with ink.
    private func grid(
        _ fills: [(c0: Int, r0: Int, c1: Int, r1: Int)],
        pageIndex: Int = 0
    ) -> InkMaskGrid {
        var ink = [UInt8](repeating: 0, count: width * height)
        for fill in fills {
            for row in fill.r0...fill.r1 {
                for column in fill.c0...fill.c1 {
                    ink[row * width + column] = 1
                }
            }
        }
        let occupancyCols = InkMaskGrid.occupancyCols
        let occupancyRows = InkMaskGrid.occupancyRows
        var occupancy = [UInt8](repeating: 0, count: occupancyCols * occupancyRows)
        for row in 0..<height {
            for column in 0..<width where ink[row * width + column] != 0 {
                let cellRow = min(occupancyRows - 1, row * occupancyRows / height)
                let cellColumn = min(occupancyCols - 1, column * occupancyCols / width)
                occupancy[cellRow * occupancyCols + cellColumn] = 1
            }
        }
        return InkMaskGrid(
            pageIndex: pageIndex,
            inkMask: ink,
            printedMask: [UInt8](repeating: 0, count: width * height),
            occupancyInk: occupancy,
            occupancyPrinted: [UInt8](repeating: 0, count: occupancyCols * occupancyRows)
        )
    }

    // MARK: - Components

    func testSpeckSmallerThanTheMinimumIsDropped() {
        let ink = grid([
            (20, 40, 150, 50),      // a line of writing
            (180, 230, 181, 231),   // a four-cell speck near the foot of the page
        ])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 1, "Four cells is a dust fleck, not writing")
        XCTAssertEqual(blocks.first?.id, "B1")
    }

    func testEmptyPageHasNoBlocks() {
        let blocks = InkBlockClusterer.cluster(pageIndex: 3, ink: grid([]))
        XCTAssertTrue(blocks.isEmpty)
    }

    func testComponentLivingInTheMarginIsDropped() {
        let ink = grid([
            (80, 0, 99, 1),       // a crop guide along the top edge
            (20, 60, 150, 70),    // real writing
        ])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertGreaterThan(blocks[0].rect.minY, 0.1, "The margin strip must not become B1")
    }

    // MARK: - Merging

    func testTwoRunsOnOneLineMergeWhenTheGapIsSmall() {
        // Two words of one sentence: a gap the 5-cell closing cannot bridge on
        // its own.
        let ink = grid([
            (20, 40, 70, 50),
            (75, 40, 150, 50),
        ])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 1, "A word space is not a new block")
        let rect = blocks[0].rect
        XCTAssertEqual(rect.minX, 20.0 / 192.0, accuracy: 1e-9)
        XCTAssertEqual(rect.maxX, 151.0 / 192.0, accuracy: 1e-9)
    }

    func testTwoRunsStaySeparateWhenTheGapIsLarge() {
        // Two answer columns on one line — 29 cells apart, far past 0.04.
        let ink = grid([
            (20, 40, 60, 50),
            (90, 40, 150, 50),
        ])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].id, "B1")
        XCTAssertLessThan(blocks[0].rect.minX, blocks[1].rect.minX, "Reading order runs left to right")
        XCTAssertEqual(blocks[0].readingOrderIndex, 0)
        XCTAssertEqual(blocks[1].readingOrderIndex, 1)
    }

    func testStackedLinesDoNotMerge() {
        // Same column, no vertical overlap: a question and its answer.
        let ink = grid([
            (20, 40, 150, 50),
            (20, 70, 150, 80),
        ])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 2)
    }

    // MARK: - Reading order

    func testReadingOrderIsTopToBottomThenLeftToRight() {
        let ink = grid([
            (120, 30, 170, 40),   // upper right
            (20, 100, 60, 110),   // lower left
            (90, 100, 170, 110),  // lower right
        ])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.map(\.id), ["B1", "B2", "B3"])
        XCTAssertLessThan(blocks[0].rect.midY, blocks[1].rect.midY)
        XCTAssertLessThan(blocks[1].rect.minX, blocks[2].rect.minX)
    }

    func testIdsAndOrderAreDeterministic() {
        let ink = grid([
            (20, 40, 70, 50),
            (75, 40, 150, 50),
            (20, 90, 150, 100),
            (30, 140, 90, 150),
        ])
        let first = InkBlockClusterer.cluster(pageIndex: 1, ink: ink)
        let second = InkBlockClusterer.cluster(pageIndex: 1, ink: ink)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.map(\.id), (1...first.count).map { "B\($0)" })
    }

    func testBlockDensityIsMeasuredOnTheOriginalMask() {
        let ink = grid([(20, 40, 150, 50)])
        let blocks = InkBlockClusterer.cluster(pageIndex: 0, ink: ink)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertGreaterThan(blocks[0].inkDensity, 0.5)
        XCTAssertLessThanOrEqual(blocks[0].inkDensity, 1)
    }

    func testBlockKeepsThePageIndexItWasGiven() {
        let ink = grid([(20, 40, 150, 50)], pageIndex: 7)
        let blocks = InkBlockClusterer.cluster(pageIndex: 7, ink: ink)
        XCTAssertEqual(blocks.first?.pageIndex, 7)
    }

    // MARK: - Set-of-mark badges

    private func block(_ id: String, _ rect: NormalizedRect) -> GroundedBlock {
        GroundedBlock(id: id, pageIndex: 0, rect: rect, readingOrderIndex: 0, inkDensity: 0.2)
    }

    func testEveryBlockGetsABadgeThatStaysOnThePage() {
        let blocks = [
            block("B1", NormalizedRect(x: 0.05, y: 0.05, width: 0.5, height: 0.03)),
            block("B2", NormalizedRect(x: 0.60, y: 0.40, width: 0.3, height: 0.03)),
            block("B10", NormalizedRect(x: 0.02, y: 0.95, width: 0.4, height: 0.04)),
        ]
        let rects = SetOfMarkRenderer.badgeRects(for: blocks)
        XCTAssertEqual(rects.count, blocks.count)
        for rect in rects {
            XCTAssertGreaterThanOrEqual(rect.minX, 0)
            XCTAssertGreaterThanOrEqual(rect.minY, 0)
            XCTAssertLessThanOrEqual(rect.maxX, 1 + 1e-9)
            XCTAssertLessThanOrEqual(rect.maxY, 1 + 1e-9)
            XCTAssertGreaterThan(rect.width, 0)
            XCTAssertGreaterThan(rect.height, 0)
        }
    }

    func testBadgesNeverOverlapEvenWhenBlocksDo() {
        // Four blocks stacked on the same point near the bottom-right corner:
        // the worst case for placement, since the preferred slot is off-page
        // and every nudge lands on an earlier badge.
        let same = NormalizedRect(x: 0.90, y: 0.93, width: 0.08, height: 0.04)
        let blocks = (1...4).map { block("B\($0)", same) }
        let rects = SetOfMarkRenderer.badgeRects(for: blocks)
        XCTAssertEqual(rects.count, 4)

        for (index, rect) in rects.enumerated() {
            for other in rects[(index + 1)...] {
                XCTAssertFalse(rect.intersects(other), "\(rect) overlaps \(other)")
            }
            XCTAssertGreaterThanOrEqual(rect.minX, 0)
            XCTAssertGreaterThanOrEqual(rect.minY, 0)
            XCTAssertLessThanOrEqual(rect.maxX, 1 + 1e-9)
            XCTAssertLessThanOrEqual(rect.maxY, 1 + 1e-9)
        }
    }

    func testBadgeSitsAboveItsBlockWhenThereIsRoom() {
        let target = NormalizedRect(x: 0.2, y: 0.5, width: 0.4, height: 0.03)
        let rects = SetOfMarkRenderer.badgeRects(for: [block("B1", target)])
        XCTAssertEqual(rects.count, 1)
        XCTAssertLessThanOrEqual(rects[0].maxY, target.minY, "The badge must not sit on the writing")
    }

    func testBadgePlacementIsDeterministic() {
        let blocks = (1...5).map { block("B\($0)", NormalizedRect(x: 0.1, y: 0.2, width: 0.4, height: 0.03)) }
        XCTAssertEqual(
            SetOfMarkRenderer.badgeRects(for: blocks),
            SetOfMarkRenderer.badgeRects(for: blocks)
        )
    }

    func testBadgeIsWiderForLongerIds() {
        let page = CGSize(width: 1024, height: 1365)
        let short = SetOfMarkRenderer.badgeSize(for: "B1", pageSize: page)
        let long = SetOfMarkRenderer.badgeSize(for: "B100", pageSize: page)
        XCTAssertGreaterThan(long.width, short.width)
        XCTAssertEqual(long.height, short.height, accuracy: 1e-9)
    }
}
