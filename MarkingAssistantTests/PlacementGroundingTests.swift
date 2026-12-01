import XCTest
@testable import MarkingAssistant

/// Where a mark lands and where a crop stops, when the page is a dense
/// two-column question paper. Both used to lean on a loose "a line starting
/// with a number is the next question" rule, which numbered working satisfies;
/// the result was a band collapsed to one line and a score box beside the
/// neighbouring column's answer.
final class PlacementGroundingTests: XCTestCase {
    private func block(
        _ text: String,
        x: Double,
        y: Double,
        width: Double,
        height: Double = 0.02
    ) -> OCRTextBlock {
        OCRTextBlock(text: text, x: x, y: y, width: width, height: height)
    }

    private func rubricQuestion(_ ref: String, page: Int = 0) -> ExtractedQuestion {
        ExtractedQuestion(
            questionRef: ref,
            blankPageIndex: page,
            anchorX: 0.1,
            anchorY: 0.2,
            questionText: "Question text",
            markingCriteria: "Criteria",
            modelAnswer: "Answer",
            maxMark: 2
        )
    }

    private func markedQuestion(
        _ ref: String,
        page: Int = 0,
        x: Double,
        y: Double
    ) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: page,
            anchorX: x,
            anchorY: y,
            awardedMark: 1,
            maxMark: 2,
            feedback: "Model sentence.",
            confidence: "high"
        )
    }

    private func page(_ index: Int, _ blocks: [OCRTextBlock]) -> OCRPageResult {
        OCRPageResult(pageIndex: index, blocks: blocks, fullText: "", meanConfidence: nil)
    }

    // MARK: - Printed refs vs numbered working

    /// The five shapes the pattern has to separate. "2. Multiply both sides"
    /// is the one that used to cap an answer zone; it is working, not a
    /// heading.
    func testPrintedRefRecognitionRejectsNumberedWorking() {
        let samples: [(line: String, isRef: Bool)] = [
            ("2. Multiply both sides", false),
            ("3(b) Evaluate the integral", true),
            ("4.", true),
            ("10 N of force", false),
            ("2", true),
        ]
        for sample in samples {
            XCTAssertEqual(
                CropBandCalculator.looksLikePrintedRef(sample.line),
                sample.isRef,
                "CropBandCalculator: \(sample.line)"
            )
            XCTAssertEqual(
                AnchorPlacementService.looksLikePrintedRef(sample.line),
                sample.isRef,
                "AnchorPlacementService: \(sample.line)"
            )
        }
    }

    /// The generic pattern is only for refs the rubric missed. A ref the
    /// rubric does list always bounds its own answer zone, however the line
    /// reads.
    func testARubricRefAlwaysBounds() {
        let variants = CropBandCalculator.refVariants(for: "2")
        XCTAssertTrue(
            CropBandCalculator.matches("2. Multiply both sides", variants: variants),
            "A rubric ref must bound even on a working line"
        )
    }

    /// The collapsed crop this guards: numbered working sat between the
    /// question and the answer, and the band stopped dead at it.
    func testNumberedWorkingDoesNotCollapseTheBand() {
        let blocks = [
            block("2(a) Work out the resultant force on the block. (2 marks)", x: 0.08, y: 0.20, width: 0.8),
            block("2. Multiply both sides by the mass", x: 0.08, y: 0.30, width: 0.5),
        ]
        let band = CropBandCalculator.band(
            for: "2(a)",
            anchorY: 0.34,
            otherAnchorsOnPage: [],
            blocks: blocks
        )

        XCTAssertLessThan(band.top, 0.20, "The question's own number stays in frame")
        XCTAssertTrue(band.contains(0.42), "The working below the false ref is still the answer")
        XCTAssertGreaterThanOrEqual(band.height, CropBandCalculator.minHeight - 0.0001)
    }

    // MARK: - Fallback anchor snapping

    /// No printed ref line: the model's anchor is pulled to the nearest line
    /// in its own column instead of being trusted where it landed.
    func testFallbackSnapsToTheNearestLineInItsColumn() {
        let placements = AnchorPlacementService.place(
            questions: [markedQuestion("1(a)", x: 0.34, y: 0.50)],
            rubric: [rubricQuestion("1(a)")],
            ocrPages: [page(0, [
                block("Half the class wrote this line", x: 0.10, y: 0.545, width: 0.30),
                block("Neighbour column text", x: 0.62, y: 0.50, width: 0.28),
            ])],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(placements.count, 1)
        XCTAssertEqual(placements[0].anchorX, 0.422, accuracy: 0.001,
                       "The mark trails the answer's last glyph")
        XCTAssertEqual(placements[0].anchorY, 0.555, accuracy: 0.001)
        XCTAssertEqual(placements[0].pageIndex, 0)
    }

    /// Nothing in the anchor's column: the guess is clamped, not moved onto a
    /// line that belongs to the other column.
    func testFallbackStaysPutWhenItsColumnIsEmpty() {
        let placements = AnchorPlacementService.place(
            questions: [markedQuestion("1(a)", x: 0.99, y: 0.50)],
            rubric: [rubricQuestion("1(a)")],
            ocrPages: [page(0, [
                block("Text in the other column", x: 0.10, y: 0.52, width: 0.30),
            ])],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(placements[0].anchorX, 0.97, accuracy: 0.001)
        XCTAssertEqual(placements[0].anchorY, 0.50, accuracy: 0.001)
    }

    /// A line half a page away is another answer's working; snapping to it
    /// would be worse than leaving the model's hint alone.
    func testFallbackNeverJumpsMoreThanAQuarterPage() {
        let placements = AnchorPlacementService.place(
            questions: [markedQuestion("1(a)", x: 0.34, y: 0.30)],
            rubric: [rubricQuestion("1(a)")],
            ocrPages: [page(0, [
                block("A line far below the anchor", x: 0.10, y: 0.79, width: 0.30),
            ])],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(placements[0].anchorY, 0.30, accuracy: 0.001,
                       "The 0.25 vertical limit holds")
        XCTAssertEqual(placements[0].anchorX, 0.34, accuracy: 0.001)
    }

    func testFallbackPicksTheNearestOfTwoLinesInTheColumn() {
        let placements = AnchorPlacementService.place(
            questions: [markedQuestion("1(a)", x: 0.34, y: 0.54)],
            rubric: [rubricQuestion("1(a)")],
            ocrPages: [page(0, [
                block("Upper line of the answer", x: 0.10, y: 0.51, width: 0.30),
                block("Lower line of the answer", x: 0.10, y: 0.59, width: 0.30),
            ])],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(placements[0].anchorY, 0.52, accuracy: 0.001)
    }
}
