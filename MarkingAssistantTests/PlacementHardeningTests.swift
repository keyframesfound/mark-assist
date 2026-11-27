import XCTest
@testable import MarkingAssistant

/// Grounding and column tests for the placement hardening pass: off-page
/// region rejection, image-fingerprint cache keys, numbered-working zones,
/// fallback snapping, and the page gutter.
final class PlacementHardeningTests: XCTestCase {
    private func block(
        _ text: String,
        x: Double,
        y: Double,
        w: Double = 0.40,
        h: Double = 0.02
    ) -> OCRTextBlock {
        OCRTextBlock(text: text, x: x, y: y, width: w, height: h)
    }

    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> NormalizedBox {
        NormalizedBox(x: x, y: y, w: w, h: h)
    }

    private func spec(_ ref: String, page: Int = 0) -> ExtractedQuestion {
        ExtractedQuestion(
            questionRef: ref,
            blankPageIndex: page,
            anchorX: 0.5,
            anchorY: 0.5,
            questionText: "",
            markingCriteria: "",
            modelAnswer: "",
            maxMark: 1
        )
    }

    private func marked(_ ref: String, page: Int = 0, x: Double = 0.5, y: Double = 0.5) -> MarkedQuestion {
        MarkedQuestion(
            questionRef: ref,
            pageIndex: page,
            anchorX: x,
            anchorY: y,
            awardedMark: 1,
            maxMark: 1,
            feedback: "",
            confidence: "high"
        )
    }

    private func page(_ index: Int, _ blocks: [OCRTextBlock]) -> OCRPageResult {
        OCRPageResult(pageIndex: index, blocks: blocks, fullText: "", meanConfidence: 0.9)
    }

    // MARK: - Vision region grounding

    func testFilterGroundedRejectsOffPageRefWhenOCRPresent() {
        let onPage = QuestionRegion(
            questionRef: "1(a)",
            questionBox: box(0.05, 0.10, 0.40, 0.04),
            answerBox: box(0.05, 0.16, 0.40, 0.08)
        )
        let hallucinated = QuestionRegion(
            questionRef: "2(a)",
            questionBox: box(0.55, 0.10, 0.40, 0.04),
            answerBox: box(0.55, 0.16, 0.40, 0.08)
        )
        let ocrBlocks = [
            block("1(a) Explain the CPU", x: 0.05, y: 0.10),
            block("1(b) Explain the RAM", x: 0.05, y: 0.40)
        ]

        let kept = QuestionRegion.filterGrounded([onPage, hallucinated], ocrBlocks: ocrBlocks)
        XCTAssertEqual(kept.map(\.questionRef), ["1(a)"])
    }

    func testFilterGroundedKeepsBoxesWhenThePageUsesADifferentLabelFormat() {
        // The rubric says 1(a); the paper prints "a)" under "Question 1".
        // Grounding cannot judge that page, so it must not reject every box.
        let region = QuestionRegion(
            questionRef: "1(a)",
            questionBox: box(0.05, 0.10, 0.40, 0.04),
            answerBox: box(0.05, 0.18, 0.40, 0.08)
        )
        let ocrBlocks = [
            block("a) Explain the CPU", x: 0.05, y: 0.10),
            block("b) Explain the RAM", x: 0.05, y: 0.40)
        ]
        XCTAssertEqual(
            QuestionRegion.filterGrounded([region], ocrBlocks: ocrBlocks).count,
            1
        )
    }

    func testFilterGroundedAllowsAllWhenOCREmpty() {
        let region = QuestionRegion(
            questionRef: "2(a)",
            questionBox: box(0.05, 0.10, 0.40, 0.04),
            answerBox: box(0.05, 0.16, 0.40, 0.08)
        )
        XCTAssertEqual(QuestionRegion.filterGrounded([region], ocrBlocks: []), [region])
    }

    // MARK: - Cache fingerprint

    func testImageFingerprintIsDeterministicAndDetectsRescan() {
        let scanA = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let scanB = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x03])

        XCTAssertEqual(
            QuestionRegionSet.fingerprint(for: scanA),
            QuestionRegionSet.fingerprint(for: scanA)
        )
        XCTAssertNotEqual(
            QuestionRegionSet.fingerprint(for: scanA),
            QuestionRegionSet.fingerprint(for: scanB)
        )
        XCTAssertEqual(QuestionRegionSet.fingerprint(for: scanA).count, 64)
    }

    func testRegionSetRoundTripPreservesFingerprint() throws {
        let original = QuestionRegionSet(
            version: QuestionRegionSet.currentVersion,
            pageIndex: 0,
            refsSignature: QuestionRegionSet.signature(for: ["1(a)"]),
            imageFingerprint: QuestionRegionSet.fingerprint(for: Data("jpeg".utf8)),
            regions: []
        )
        let decoded = try JSONDecoder().decode(
            QuestionRegionSet.self,
            from: JSONEncoder().encode(original)
        )
        XCTAssertEqual(decoded, original)
    }

    // MARK: - Zones and fallback

    func testNumberedWorkingDoesNotCollapseAnswerZone() {
        let blocks = [
            block("1(a) Explain two benefits", x: 0.05, y: 0.10),
            block("1. Faster read speed", x: 0.05, y: 0.18),
            block("2. No moving parts", x: 0.05, y: 0.24),
            block("1(b) Explain RAM", x: 0.05, y: 0.40)
        ]

        let placements = AnchorPlacementService.place(
            questions: [marked("1(a)")],
            rubric: [spec("1(a)"), spec("1(b)")],
            ocrPages: [page(0, blocks)],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(
            placements[0].anchorY,
            0.25,
            accuracy: 0.02,
            "Numbered working must stay inside 1(a)'s zone"
        )
        XCTAssertFalse(AnchorPlacementService.looksLikePrintedRef("1. Faster read speed"))
        XCTAssertTrue(AnchorPlacementService.looksLikePrintedRef("3(b)"))
        XCTAssertTrue(AnchorPlacementService.looksLikePrintedRef("4."))
        XCTAssertTrue(AnchorPlacementService.looksLikePrintedRef("4a"))
    }

    func testFallbackAnchorSnapsToNearestSameColumnBlock() {
        let blocks = [
            block("Left column answer line", x: 0.05, y: 0.30),
            block("Right column closer in Y", x: 0.55, y: 0.25)
        ]
        let placements = AnchorPlacementService.place(
            questions: [marked("9(z)", x: 0.20, y: 0.24)],
            rubric: [spec("9(z)")],
            ocrPages: [page(0, blocks)],
            pageCount: 1,
            layoutMode: .onWorksheet
        )

        XCTAssertEqual(placements[0].anchorX, 0.05 + 0.40 + 0.022, accuracy: 0.005)
        XCTAssertEqual(placements[0].anchorY, 0.31, accuracy: 0.005)
    }

    // MARK: - Columns

    func testNarrowMarginLabelSharesColumnWithIndentedAnswer() {
        let label = block("1(a)", x: 0.03, y: 0.10, w: 0.05)
        let answer = block("The student's answer", x: 0.10, y: 0.20, w: 0.35)
        let rightLabel = block("1(d)", x: 0.55, y: 0.10, w: 0.05)
        let rightAnswer = block("Right answer", x: 0.55, y: 0.35, w: 0.35)
        let leftTwo = block("1(b)", x: 0.03, y: 0.50, w: 0.05)
        let rightTwo = block("2(e)", x: 0.55, y: 0.60, w: 0.05)

        let columns = PageColumns(ocrBlocks: [label, answer, rightLabel, rightAnswer, leftTwo, rightTwo])
        XCTAssertNotNil(columns.gutter)
        XCTAssertTrue(columns.isSameColumn(label, answer), "Indented handwriting belongs to the label's column")
        XCTAssertFalse(columns.isSameColumn(label, rightAnswer), "The other column is not the same column")
    }

    func testSingleColumnPageTreatsEveryBlockAsSameColumn() {
        let blocks = (0..<6).map { i in
            block("line \(i)", x: 0.05, y: Double(i) * 0.1, w: 0.40)
        }
        let columns = PageColumns(ocrBlocks: blocks)
        XCTAssertNil(columns.gutter)
        XCTAssertTrue(columns.isSameColumn(blocks[0], blocks[5]))
    }
}
