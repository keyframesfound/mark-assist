import XCTest
@testable import MarkingAssistant

/// The crop that shows a class's answers to one question has to satisfy two
/// things at once: the question number must be in frame, and the band must not
/// swallow the neighbouring questions. Those two constraints fight, so they
/// are pinned down here rather than tuned by eye on a simulator.
final class CropBandCalculatorTests: XCTestCase {
    private func block(_ text: String, y: Double, height: Double = 0.02) -> OCRTextBlock {
        OCRTextBlock(text: text, x: 0.08, y: y, width: 0.5, height: height)
    }

    func testBandStartsAtTheQuestionNumberLine() {
        let blocks = [
            block("1(a) A car accelerates…", y: 0.150),
            block("1(b) A cyclist accelerates from rest.", y: 0.240),
            block("2(a) Draw a velocity-time graph.", y: 0.390),
        ]
        let band = CropBandCalculator.band(
            for: "1(b)",
            anchorY: 0.287,
            otherAnchorsOnPage: [0.207, 0.469],
            blocks: blocks
        )

        // The crop opens just above the printed "1(b)" line…
        XCTAssertLessThanOrEqual(band.top, 0.240, "The number must sit inside the crop")
        XCTAssertGreaterThan(band.top, 0.207, "…without reaching back into 1(a)'s answer")
        // …and stops short of 2(a)'s answer.
        XCTAssertLessThan(band.bottom, 0.469)
        XCTAssertGreaterThan(band.bottom, 0.287, "The answer itself must be visible")
        XCTAssertTrue(band.sawLabel)
    }

    func testBandClosesAtTheNextQuestionWhenThereIsRoom() {
        // The next question is far enough below that the crop reaches the
        // readable minimum before it: the gap is still respected.
        let band = CropBandCalculator.band(
            for: "1(a)",
            anchorY: 0.207,
            otherAnchorsOnPage: [0.60],
            blocks: []
        )
        XCTAssertEqual(band.bottom, 0.60 - CropBandCalculator.nextQuestionGap, accuracy: 0.0001)
        XCTAssertFalse(band.sawLabel, "No OCR means no label guarantee")
    }

    /// A question on a tight page used to get a sliver of a card. The band now
    /// grows to the readable minimum by opening equally above and below, so
    /// the question sits in the middle — the next question showing below is
    /// the accepted cost.
    func testAShortBandStillReachesTheReadableMinimum() {
        let band = CropBandCalculator.band(
            for: "1(a)",
            anchorY: 0.207,
            otherAnchorsOnPage: [0.287, 0.368, 0.469],
            blocks: []
        )
        XCTAssertGreaterThanOrEqual(band.height, CropBandCalculator.minHeight - 0.0001)
        XCTAssertTrue(band.contains(0.207))
        let middle = (band.top + band.bottom) / 2
        XCTAssertEqual(middle, (0.122 + 0.265) / 2, accuracy: 0.02,
                       "The question stays in the middle of the card")
    }

    /// The page-1 shape, from a real worksheet: three printed lines of
    /// question, one answer line written hard against the next number. The
    /// crop used to end inside the answer's glyph box and cut the mark beside
    /// it, because the gap meant to separate two answers was applied to this
    /// one.
    func testAnswerAndItsMarkFitAboveTheNextQuestionNumber() {
        let blocks = [
            block("1(a) A 4.0 kg block rests on a frictionless table.", y: 0.1185),
            block("is applied to it. State the equation linking force, mass and", y: 0.1356),
            block("acceleration. (2 marks)", y: 0.1506),
            block("F= ma", y: 0.2004),
            block("1(b) Calculate the acceleration of the block. (2 marks)", y: 0.2369),
        ]
        let anchor = 0.208
        let band = CropBandCalculator.band(
            for: "1(a)",
            anchorY: anchor,
            otherAnchorsOnPage: [0.288, 0.370],
            blocks: blocks
        )

        XCTAssertLessThan(band.top, 0.1185, "The question's own number stays in frame")
        XCTAssertGreaterThan(band.bottom, 0.2004 + 0.0152,
                             "The answer's last line must be whole")
        XCTAssertGreaterThan(band.bottom, anchor + 0.018,
                             "The mark trailing the answer must fit too")
        // The readable minimum wins over hiding the next number: a card too
        // short to read is the worse trade.
        XCTAssertGreaterThanOrEqual(band.height, CropBandCalculator.minHeight - 0.0001)
    }

    func testBandNeverGrowsPastItsCeiling() {
        // Nothing follows this question, so only the ceiling stops the band.
        let band = CropBandCalculator.band(
            for: "4",
            anchorY: 0.426,
            otherAnchorsOnPage: [],
            blocks: []
        )
        XCTAssertLessThanOrEqual(band.height, CropBandCalculator.maxHeight + 0.0001)
        XCTAssertLessThanOrEqual(band.bottom, 0.99)
    }

    func testBandKeepsAReadableMinimum() {
        // The next question starts almost immediately below the answer.
        let band = CropBandCalculator.band(
            for: "2(a)",
            anchorY: 0.300,
            otherAnchorsOnPage: [0.310],
            blocks: []
        )
        XCTAssertGreaterThanOrEqual(band.height, CropBandCalculator.minHeight - 0.0001)
        XCTAssertTrue(band.contains(0.300))
    }

    func testBandDoesNotOverlapTheQuestionAbove() {
        let band = CropBandCalculator.band(
            for: "1(c)",
            anchorY: 0.368,
            otherAnchorsOnPage: [0.207, 0.287],
            blocks: [block("1(c) Find the displacement.", y: 0.330)]
        )
        XCTAssertGreaterThan(band.top, 0.287 + 0.01)
    }

    func testSubQuestionsEachGetAReadableCentredBand() {
        let anchors = [0.54, 0.61, 0.68, 0.76]
        let refs = ["5(a)", "5(b)", "5(c)", "5(d)"]
        let bands = zip(refs, anchors).map { ref, anchor in
            CropBandCalculator.band(
                for: ref,
                anchorY: anchor,
                otherAnchorsOnPage: anchors.filter { $0 != anchor },
                blocks: []
            )
        }
        for (band, anchor) in zip(bands, anchors) {
            XCTAssertTrue(band.contains(anchor), "The band must show its own answer")
            XCTAssertGreaterThanOrEqual(band.height, CropBandCalculator.minHeight - 0.0001)
        }
    }

    func testLongestRefWinsItsOwnLabel() {
        // "1" also prefixes "1(b)" — the precise ref must take the line.
        let blocks = [
            block("1 Total momentum is conserved.", y: 0.10),
            block("1(b) Calculate the acceleration.", y: 0.30),
        ]
        let band = CropBandCalculator.band(
            for: "1(b)",
            anchorY: 0.35,
            otherAnchorsOnPage: [0.14],
            blocks: blocks
        )
        XCTAssertLessThanOrEqual(band.top, 0.30)
        XCTAssertGreaterThan(band.top, 0.14, "The previous answer bounds it")
    }

    func testFallbackBandCoversTheAnchor() {
        let band = CropBand.fallback(around: 0.44)
        XCTAssertTrue(band.contains(0.44))
        XCTAssertFalse(band.sawLabel)
        XCTAssertGreaterThanOrEqual(band.height, 0.10)
    }

    func testFallbackBandRunsTheRightWayFromItsAnchor() {
        // A rubric anchor is the question's printed line: the answer space is
        // below it. A mark's anchor is the last line of the answer: the
        // question is above it. Framing both the same way shows the page
        // heading on one and the next question on the other.
        let question = CropBand.fallback(around: 0.30, meaning: .questionLine)
        XCTAssertLessThan(question.top, 0.30)
        XCTAssertGreaterThan(question.bottom, 0.30)

        let answer = CropBand.fallback(around: 0.30, meaning: .answerEnd)
        XCTAssertLessThan(answer.top, 0.30)
        XCTAssertGreaterThan(answer.bottom, 0.30)
        XCTAssertGreaterThan(
            question.bottom - 0.30,
            answer.bottom - 0.30,
            "A question line keeps more space below it than an answer end does"
        )
    }

    func testFallbackBandStaysOnThePage() {
        let top = CropBand.fallback(around: 0.02)
        XCTAssertGreaterThanOrEqual(top.top, 0.0)
        let bottom = CropBand.fallback(around: 0.99)
        XCTAssertLessThanOrEqual(bottom.bottom, 1.0)
    }
}
