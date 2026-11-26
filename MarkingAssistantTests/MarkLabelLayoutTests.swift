import CoreGraphics
import XCTest
@testable import MarkingAssistant

/// The AI's note on the paper is a hint, so it may never cover the printed
/// text, a score box, another note, or run off the sheet. These pin down the
/// shortening rules and the candidate/accepted placement loop so a note either
/// lands somewhere safe or does not appear at all.
final class MarkLabelLayoutTests: XCTestCase {
    // MARK: Shortening

    func testShorteningTakesTheFirstSentenceOnly() {
        XCTAssertEqual(
            MarkLabelLayout.shortened("Great depth here. Needs a clearer conclusion."),
            "Great depth here."
        )
        XCTAssertEqual(
            MarkLabelLayout.shortened("Correct method! The arithmetic slips."),
            "Correct method!"
        )
    }

    func testItKeepsADecimalPointInsideTheNumber() {
        // "2.5" is not the end of a sentence; a mark's value must survive.
        XCTAssertEqual(
            MarkLabelLayout.shortened("Answer is 2.5 not 3.6. Check the units."),
            "Answer is 2.5 not 3.6."
        )
    }

    func testItCapsByWords() {
        XCTAssertEqual(
            MarkLabelLayout.shortened("one two three four five", maxWords: 2),
            "one two…"
        )
    }

    func testItCapsByCharacters() {
        let result = MarkLabelLayout.shortened(
            "alpha bravo charlie delta",
            maxWords: 10,
            maxCharacters: 12
        )
        XCTAssertEqual(result, "alpha bravo…")
        XCTAssertLessThanOrEqual(result.count, 12)
    }

    func testItCollapsesWhitespace() {
        XCTAssertEqual(
            MarkLabelLayout.shortened("  Deep   work\n  now \t"),
            "Deep work now"
        )
    }

    func testEmptyStaysEmpty() {
        XCTAssertEqual(MarkLabelLayout.shortened(""), "")
        XCTAssertEqual(MarkLabelLayout.shortened("   \n\t "), "")
        XCTAssertEqual(MarkLabelLayout.shortened("anything", maxWords: 0), "")
    }

    // MARK: Placement

    func testALabelSitsClearOfThePrintedLines() throws {
        let box = ScoreBox.placement(for: "1(a)", anchorY: 0.5)
        let block = line(x: 0.12, y: 0.492, width: 0.72, height: 0.016)
        let labels = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: [box],
            texts: ["1(a)": "Clear working, but state the unit."],
            ocrBlocks: [block],
            pageMargins: (0.06, 0.06)
        )
        let placement = try XCTUnwrap(labels["1(a)"])

        XCTAssertFalse(grown(block.rect).intersects(placement.frame))
        XCTAssertFalse(box.rect.insetBy(dx: -0.004, dy: -0.004).intersects(placement.frame))
        // The side is printed through, so it had to go under the box.
        XCTAssertGreaterThanOrEqual(placement.frame.minY, box.rect.maxY - 0.0001)
    }

    func testALabelNeverOverlapsAnotherLabel() throws {
        // Two boxes closer than a note is tall: the first takes the free
        // side, the second must not be drawn on top of it.
        let boxA = ScoreBox(questionRef: "1(a)", rect: rightRect(anchorY: 0.5))
        let boxB = ScoreBox(questionRef: "1(b)", rect: rightRect(anchorY: 0.51))
        let texts = [
            "1(a)": "A clear explanation that reaches the right answer but omits the unit check.",
            "1(b)": "The method is sound and the substitution is correct throughout the work.",
        ]
        let labels = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: [boxA, boxB],
            texts: texts,
            ocrBlocks: [],
            pageMargins: (0.06, 0.06)
        )
        let first = try XCTUnwrap(labels["1(a)"])
        let second = try XCTUnwrap(labels["1(b)"])

        XCTAssertFalse(grown(first.frame).intersects(second.frame))
        XCTAssertFalse(boxB.rect.insetBy(dx: -0.004, dy: -0.004).intersects(second.frame))
    }

    func testALabelFallsBackToTheOtherSideOfTheBox() throws {
        // A left-margin box has no room to its left, so the note goes right.
        let box = ScoreBox.placement(for: "2(a)", anchorY: 0.4, margin: .left)
        let labels = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: [box],
            texts: ["2(a)": "Shows the method clearly."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06)
        )
        let placement = try XCTUnwrap(labels["2(a)"])
        XCTAssertGreaterThanOrEqual(placement.frame.minX, box.rect.maxX - 0.0001)
    }

    func testALabelIsOmittedWhenThereIsNoRoom() {
        // A page that is printed edge to edge leaves nowhere safe.
        let box = ScoreBox.placement(for: "1(a)", anchorY: 0.5)
        let full = OCRTextBlock(text: "text", x: -0.1, y: -0.1, width: 1.2, height: 1.2)
        let labels = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: [box],
            texts: ["1(a)": "Great answer overall."],
            ocrBlocks: [full],
            pageMargins: (0.01, 0.01)
        )
        XCTAssertTrue(labels.isEmpty)
    }

    func testEveryLabelStaysInsideThePage() {
        let boxes = [
            ScoreBox.placement(for: "1(a)", anchorY: 0.1),
            ScoreBox.placement(for: "1(b)", anchorY: 0.5),
            ScoreBox.placement(for: "1(c)", anchorY: 0.9),
        ]
        let labels = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: boxes,
            texts: [
                "1(a)": "Good start.",
                "1(b)": "The reasoning is right but the final line is rushed.",
                "1(c)": "Missing the conclusion, so the answer stops short of full marks here.",
            ],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06)
        )
        let page = CGRect(x: 0.01, y: 0.01, width: 0.98, height: 0.98)
        for placement in labels.values {
            XCTAssertTrue(page.contains(placement.frame), "\(placement.frame) left the page")
        }
    }

    func testPlacementIsDeterministicWhateverTheInputOrder() {
        let boxes = [
            ScoreBox.placement(for: "1(c)", anchorY: 0.75),
            ScoreBox.placement(for: "1(a)", anchorY: 0.2),
            ScoreBox.placement(for: "1(b)", anchorY: 0.5),
        ]
        let texts = [
            "1(a)": "Shows the formula.",
            "1(b)": "Substitution is correct.",
            "1(c)": "Final answer needs a unit.",
        ]
        let one = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: boxes,
            texts: texts,
            ocrBlocks: [],
            pageMargins: (0.06, 0.06)
        )
        let two = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: Array(boxes.reversed()),
            texts: texts,
            ocrBlocks: [],
            pageMargins: (0.06, 0.06)
        )
        XCTAssertEqual(one, two)
    }

    func testScoreBoxesOnAnA4PageGiveTheLabelsSomewhereToGo() throws {
        // The real geometry: boxes allocated together down one margin.
        let boxes = ScoreBox.placements(
            for: [
                (questionRef: "1(a)", anchorY: 0.2),
                (questionRef: "1(b)", anchorY: 0.5),
                (questionRef: "1(c)", anchorY: 0.8),
            ]
        )
        XCTAssertEqual(boxes.count, 3)

        let labels = MarkLabelLayout.placements(
            pageAspect: ScoreBox.referenceAspect,
            boxes: boxes,
            texts: [
                "1(a)": "States the formula.",
                "1(b)": "Correct substitution.",
                "1(c)": "Final answer needs a unit.",
            ],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06)
        )
        XCTAssertEqual(labels.count, 3)
        for box in boxes {
            let placement = try XCTUnwrap(labels[box.questionRef])
            XCTAssertFalse(
                box.rect.insetBy(dx: -0.004, dy: -0.004).intersects(placement.frame)
            )
        }
    }

    // MARK: Helpers

    /// A box hugging the right margin at a standard size on an A4 page.
    private func rightRect(anchorY: CGFloat) -> CGRect {
        ScoreBox.placement(for: "x", anchorY: anchorY).rect
    }

    private func line(x: Double, y: Double, width: Double, height: Double) -> OCRTextBlock {
        OCRTextBlock(text: "printed", x: x, y: y, width: width, height: height)
    }

    private func grown(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: -0.003, dy: -0.003)
    }
}

private extension OCRTextBlock {
    var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
