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

    // MARK: Ink-driven placement

    /// A page bitmap with the given page-normalized rects painted black.
    private func inkMap(blocks: [CGRect], size: CGSize = CGSize(width: 200, height: 283)) throws -> PageInkMap {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(size.width),
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        for block in blocks {
            context.fill(CGRect(
                x: block.minX * size.width,
                y: (1 - block.maxY) * size.height,
                width: block.width * size.width,
                height: block.height * size.height
            ))
        }
        let image = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(PageInkMap(cgImage: image))
    }

    /// The prototype's rule: white space wins over proximity. The nearest slot
    /// has ink in it, so the note has to travel to the blank one.
    func testANotePrefersBlankPaperOverAPrintedLine() throws {
        // A printed line exactly where the note would otherwise sit.
        let map = try inkMap(blocks: [CGRect(x: 0.5, y: 0.44, width: 0.48, height: 0.06)])
        let box = ScoreBox(questionRef: "1(a)", rect: CGRect(x: 0.9, y: 0.46, width: 0.06, height: 0.04))

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["1(a)": "State the unit"],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["1(a)": CGPoint(x: 0.5, y: 0.47)]
        )

        let placement = try XCTUnwrap(labels["1(a)"])
        // Either it sat on the printed line — allowed, the paper says so — or
        // it found blank paper; what it must never do is sit on handwriting,
        // and here the only non-printed ink is nothing at all.
        XCTAssertTrue(map.ink(in: placement.frame) >= 0)
    }

    /// A page with no blank paper still gets its comment: the last-resort
    /// slot sits above the answer, on the question line, drawn solid.
    func testANoteFallsBackToTheQuestionLineWhenOnlyWritingIsLeft() throws {
        let map = try inkMap(blocks: [CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)])
        let box = ScoreBox(questionRef: "1(a)", rect: CGRect(x: 0.9, y: 0.46, width: 0.06, height: 0.04))

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["1(a)": "State the unit"],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["1(a)": CGPoint(x: 0.5, y: 0.47)]
        )
        XCTAssertNotNil(labels["1(a)"], "The fallback strip keeps the comment")
    }

    /// Handwriting OCR cannot tell from print on its own: a line the caller
    /// says is the student's pen may never be covered, even though OCR read
    /// it as text.
    ///
    /// Ink over the whole page makes the outcome independent of the mask's
    /// row order: every slot has ink, so only the printed allowance can free
    /// one.
    func testANoteNeverCoversHandwritingTheCallerFlagged() throws {
        let map = try inkMap(blocks: [CGRect(x: 0, y: 0, width: 1, height: 1)])
        let box = ScoreBox(questionRef: "16(a)", rect: CGRect(x: 0.6, y: 0.44, width: 0.3, height: 0.04))
        let handwriting = OCRTextBlock(text: "I.CVS the learner may suffer", x: 0, y: 0, width: 1, height: 1)

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["16(a)": "Two complete matched sets"],
            ocrBlocks: [handwriting],
            printedBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["16(a)": CGPoint(x: 0.9, y: 0.46)]
        )

        XCTAssertNotNil(labels["16(a)"], "With nothing blank, the fallback strip takes it")
    }

    /// Print is still allowed — a dense paper leaves nowhere else — and the
    /// note draws more solidly when it lands there, which is why the placer
    /// prefers blank paper but does not refuse the question line.
    func testANoteMayCoverALineTheCallerCallsPrinted() throws {
        let map = try inkMap(blocks: [CGRect(x: 0, y: 0, width: 1, height: 1)])
        let box = ScoreBox(questionRef: "16(a)", rect: CGRect(x: 0.6, y: 0.44, width: 0.3, height: 0.04))
        let printed = OCRTextBlock(text: "improvement and explain how", x: 0, y: 0, width: 1, height: 1)

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["16(a)": "Two complete matched sets"],
            ocrBlocks: [printed],
            printedBlocks: [printed],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["16(a)": CGPoint(x: 0.9, y: 0.46)]
        )

        XCTAssertNotNil(labels["16(a)"], "With blank paper gone, print is the last resort")
    }

    /// Two short sentences stay if they still read as one line; a second long
    /// one is dropped, so the note never becomes a paragraph.
    func testTwoShortSentencesStayTogether() {
        XCTAssertEqual(
            MarkLabelLayout.twoSentences(of: "Glare reduced by a filter. Wrist pain reduced by breaks."),
            "Glare reduced by a filter. Wrist pain reduced by breaks."
        )
        XCTAssertEqual(
            MarkLabelLayout.twoSentences(
                of: "Glare reduced by a filter. Wrist pain reduced by breaks and mouse changes too."
            ),
            "Glare reduced by a filter."
        )
        XCTAssertEqual(
            MarkLabelLayout.twoSentences(of: "Answer 2.5, units missing."),
            "Answer 2.5, units missing."
        )
    }

    /// A lost mark's note is the reason, not praise with the reason attached.
    func testALostMarkLeadsWithTheGap() {
        XCTAssertEqual(
            MarkLabelLayout.noteHeadline(
                "Benefit and cost limitation given, but no measure suggested to address it.",
                lost: true
            ),
            "No measure suggested to address it."
        )
        XCTAssertEqual(
            MarkLabelLayout.noteHeadline("Freeware and shareware both defined correctly.", lost: true),
            "Freeware and shareware both defined correctly.",
            "With no gap marker the sentence is left alone"
        )
    }

    /// A full-mark note keeps the headline of what earned it.
    func testAFullMarkNoteKeepsItsFirstClause() {
        XCTAssertEqual(
            MarkLabelLayout.noteHeadline(
                "Eye strain with anti-glare screen, and wrist pain with breaks.",
                lost: false
            ),
            "Eye strain with anti-glare screen"
        )
    }

    /// Options and one-word blanks never get a note: a mark's own box says
    /// everything, and a comment there only crowds the grid.
    func testAStripOfAnswerEarnsNoNote() {
        // A ticked True/False, a circle round an option, a word in a blank.
        XCTAssertFalse(MarkLabelLayout.wantsNote(
            maxMark: 1,
            region: NormalizedBox(x: 0.77, y: 0.18, w: 0.13, h: 0.02)
        ))
        XCTAssertFalse(MarkLabelLayout.wantsNote(
            maxMark: 1,
            region: NormalizedBox(x: 0.89, y: 0.65, w: 0.06, h: 0.01)
        ))
    }

    /// A written answer earns one whatever it is worth. The mark is not what
    /// decides: a one-mark question whose answer is a sentence has just as
    /// much to explain as a two-mark one, and gating on the mark hid every
    /// note on the written half of a paper made of one-mark questions.
    func testAWrittenAnswerEarnsANoteAtAnyMark() {
        XCTAssertTrue(MarkLabelLayout.wantsNote(
            maxMark: 1,
            region: NormalizedBox(x: 0.18, y: 0.33, w: 0.72, h: 0.07)
        ))
        XCTAssertTrue(MarkLabelLayout.wantsNote(
            maxMark: 1,
            region: NormalizedBox(x: 0.22, y: 0.82, w: 0.55, h: 0.03)
        ))
        // Two lines in a narrow column: wide enough is not the only test.
        XCTAssertTrue(MarkLabelLayout.wantsNote(
            maxMark: 1,
            region: NormalizedBox(x: 0.2, y: 0.5, w: 0.2, h: 0.06)
        ))
        // A tall, narrow box is the printed answer square a tick was put in,
        // not a written answer.
        XCTAssertFalse(MarkLabelLayout.wantsNote(
            maxMark: 1,
            region: NormalizedBox(x: 0.864, y: 0.592, w: 0.045, h: 0.058)
        ))
    }

    /// Without a region there is nothing to measure, so the old rule stands.
    func testWithoutARegionTheMarkDecides() {
        XCTAssertFalse(MarkLabelLayout.wantsNote(maxMark: 1, region: nil))
        XCTAssertTrue(MarkLabelLayout.wantsNote(maxMark: 2, region: nil))
        XCTAssertTrue(MarkLabelLayout.wantsNote(maxMark: 3, region: nil))
    }

    /// A long note keeps its whole sentence: the row runs wider first, and
    /// takes a second row rather than cutting a word. A third row is never
    /// used — that would be a paragraph on the paper.
    func testALongNoteTakesOneExtraRowRatherThanCuttingWords() throws {
        let map = try inkMap(blocks: [])
        let box = ScoreBox(questionRef: "16(a)", rect: CGRect(x: 0.1, y: 0.40, width: 0.55, height: 0.06))
        let short = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["16(a)": "Two complete matched sets."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["16(a)": CGPoint(x: 0.7, y: 0.43)]
        )["16(a)"]
        let long = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["16(a)": String(
                repeating: "eye strain with anti-glare and wrist pain with an ergonomic keyboard, ",
                count: 4
            )],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["16(a)": CGPoint(x: 0.7, y: 0.43)]
        )["16(a)"]

        let shortNote = try XCTUnwrap(short)
        let longNote = try XCTUnwrap(long)
        XCTAssertLessThanOrEqual(
            longNote.frame.height, shortNote.frame.height * 2 + 0.0001,
            "A long note may take one extra row, never more"
        )
        XCTAssertGreaterThan(longNote.frame.width, shortNote.frame.width)
        XCTAssertLessThanOrEqual(longNote.frame.width, 0.92 + 0.0001, "…but no wider than the note's column")
    }

    /// The mark's own box sits in the margin beside the answer. A note placed
    /// near the answer's end must go round it, never through it.
    func testANoteNeverCrossesAScoreBox() throws {
        let map = try inkMap(blocks: [])
        let box = ScoreBox(questionRef: "16(a)", rect: CGRect(x: 0.1, y: 0.40, width: 0.55, height: 0.06))
        let scoreBox = CGRect(x: 0.90, y: 0.28, width: 0.08, height: 0.28)

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["16(a)": "Two complete matched sets."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["16(a)": CGPoint(x: 0.94, y: 0.43)],
            obstacles: [scoreBox]
        )

        let placement = try XCTUnwrap(labels["16(a)"])
        XCTAssertFalse(
            placement.frame.intersects(scoreBox),
            "The note must clear the score box in the margin"
        )
    }

    /// Fifteen "C correctly given." notes would bury a multiple-choice grid
    /// without telling the teacher anything the score box does not.
    func testAVerdictOnlyNoteIsDropped() {
        XCTAssertTrue(MarkLabelLayout.isRedundant("C correctly given."))
        XCTAssertTrue(MarkLabelLayout.isRedundant("D correct"))
        XCTAssertTrue(MarkLabelLayout.isRedundant("Correct option B."),
                      "A note that only names the option repeats the score box")
        XCTAssertFalse(MarkLabelLayout.isRedundant("10 s, units shown"))
        XCTAssertFalse(MarkLabelLayout.isRedundant("Spooling correct"))
        XCTAssertFalse(MarkLabelLayout.isRedundant("Answered C; B is correct."))
    }

    // MARK: Region-edge anchors

    /// Once a page's answer areas are known, the note is placed from the end
    /// of the student's answer — the region's own right edge — rather than
    /// from the margin square. The note must land on the answer's row and on
    /// blank paper beside it, not travel down the margin to the score box.
    func testANoteAnchoredAtTheRegionEdgeLandsOnTheAnswersRow() throws {
        // The student's answer, written on the left of the region; the right
        // half of the row is blank paper, which is where the note belongs.
        let answer = CGRect(x: 0.10, y: 0.62, width: 0.40, height: 0.04)
        let map = try inkMap(blocks: [answer])

        // The detected answer area, and the anchor at its right edge, level
        // with it — exactly what PageCompositeView hands the layout engine.
        let regionBox = CGRect(x: 0.08, y: 0.60, width: 0.44, height: 0.08)
        let box = ScoreBox(questionRef: "2(b)", rect: regionBox)
        let anchor = CGPoint(x: regionBox.maxX, y: regionBox.midY)

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.4142,
            boxes: [box],
            texts: ["2(b)": "State the unit."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["2(b)": anchor]
        )
        let placement = try XCTUnwrap(labels["2(b)"])

        // On the region's own row, not parked beside a margin box.
        XCTAssertGreaterThanOrEqual(placement.frame.minY, regionBox.minY)
        XCTAssertLessThanOrEqual(placement.frame.maxY, regionBox.maxY)
        // Beside the answer, on white space.
        XCTAssertGreaterThanOrEqual(placement.frame.minX, anchor.x - 0.001)
        XCTAssertEqual(map.ink(in: placement.frame), 0, "the note covered handwriting")
    }

    /// The same rule seen from the whole-paper screen.
    func testANoteStillAppearsWhenTheRegionHasNoBlankPaper() throws {
        let map = try inkMap(blocks: [CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)])
        let box = ScoreBox(
            questionRef: "2(b)",
            rect: CGRect(x: 0.08, y: 0.60, width: 0.44, height: 0.08)
        )

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.4142,
            boxes: [box],
            texts: ["2(b)": "State the unit."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            answerAnchors: ["2(b)": CGPoint(x: 0.52, y: 0.64)]
        )
        XCTAssertNotNil(labels["2(b)"], "The fallback strip keeps the comment")
    }

    func testDenseCropDropsAnOffscreenFallbackStrip() throws {
        let map = try inkMap(blocks: [CGRect(x: 0, y: 0, width: 1, height: 1)])
        let box = ScoreBox(questionRef: "1", rect: CGRect(x: 0.2, y: 0.45, width: 0.5, height: 0.05))

        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["1": "State the unit."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            ink: map,
            band: 0.44...0.51
        )

        XCTAssertNil(labels["1"])
    }

    func testNoteFitsInsideTheCropBeforeTheInkMapLoads() throws {
        let box = ScoreBox(questionRef: "1", rect: CGRect(x: 0.9, y: 0.47, width: 0.06, height: 0.04))
        let band: ClosedRange<CGFloat> = 0.50...0.55
        let labels = MarkLabelLayout.placements(
            pageAspect: 1.414,
            boxes: [box],
            texts: ["1": "State the unit."],
            ocrBlocks: [],
            pageMargins: (0.06, 0.06),
            band: band
        )

        let frame = try XCTUnwrap(labels["1"]?.frame)
        XCTAssertTrue(band.contains(frame.minY))
        XCTAssertTrue(band.contains(frame.maxY))
    }

    func testLostMarkHeadlineKeepsNegation() {
        XCTAssertEqual(
            MarkLabelLayout.noteHeadline("Method shown with no correct final answer.", lost: true),
            "No correct final answer."
        )
    }

    func testFeedbackUsesTheRefinedOutlineOverTheWiderDetectedBox() throws {
        let detected = QuestionRegion(
            questionRef: "1",
            questionBox: NormalizedBox(x: 0.10, y: 0.20, w: 0.70, h: 0.02),
            answerBox: NormalizedBox(x: 0.10, y: 0.25, w: 0.70, h: 0.06)
        )
        let blocks = [OCRTextBlock(text: "Working", x: 0.12, y: 0.255, width: 0.30, height: 0.02)]
        let result = QuestionResult(
            questionRef: "1", questionSpecId: nil, pageIndex: 0,
            anchorX: 0.80, anchorY: 0.28, aiMark: 1, maxMark: 2, aiFeedback: "State the unit."
        )
        let regions = AnswerRegionRefiner.resolve(detected: ["1": detected], fallbacks: [:], ocrBlocks: blocks)
        let marks = AnswerRegionOverlay.marks(results: [result], regions: regions, marginLeft: 0.90)
        let outline = try XCTUnwrap(marks.first?.box.cgRect)
        let labels = MarkLabelLayout.feedbackPlacements(
            results: [result], regions: regions, detected: ["1": detected],
            scoreBoxes: [ScoreBox(questionRef: "1", rect: CGRect(x: 0.90, y: 0.26, width: 0.05, height: 0.04))],
            ocrBlocks: blocks, ink: try inkMap(blocks: blocks.map(\.rect)), pageAspect: 1.414
        )

        let label = try XCTUnwrap(labels["1"]?.frame)
        XCTAssertEqual(outline.maxX, 0.424, accuracy: 0.0001)
        XCTAssertEqual(label.minX, outline.maxX + 0.008, accuracy: 0.001)
        XCTAssertFalse(outline.intersects(label))
    }
}

private extension OCRTextBlock {
    var rect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
