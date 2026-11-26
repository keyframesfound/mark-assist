import CoreText
import UIKit
import XCTest
@testable import MarkingAssistant

/// A score counts only when it is written in the question's red box. These pin
/// down where that box sits and what "written in it" means, so the paper and
/// the question feed cannot disagree about which question a digit settles.
final class ScoreBoxTests: XCTestCase {
    func testTheBoxSitsInTheRightMarginByDefault() {
        let box = ScoreBox.placement(for: "2(a)", anchorY: 0.5)

        XCTAssertEqual(box.rect.maxX, 1 - ScoreBox.leadingInset, accuracy: 0.0001)
        XCTAssertEqual(
            box.rect.width,
            ScoreBox.width(forPageAspect: ScoreBox.referenceAspect),
            accuracy: 0.0001
        )
        XCTAssertEqual(box.rect.height, ScoreBox.height, accuracy: 0.0001)
        XCTAssertEqual(box.questionRef, "2(a)")
    }

    func testTheBoxIsSquareOnThePage() {
        // Fractions alone can't say "square": width is a fraction of the
        // page's width and height of its height. The on-paper box must have
        // equal sides for both A4 and US Letter.
        for aspect in [1.4142, 1.2941] as [CGFloat] {
            let box = ScoreBox.placement(
                for: "2(a)",
                anchorY: 0.5,
                size: ScoreBox.sizeForMargin(
                    blocks: [],
                    margin: .right,
                    pageAspect: aspect
                )
            )
            let onPaperWidth = box.rect.width * 1000
            let onPaperHeight = box.rect.height * 1000 * aspect
            XCTAssertEqual(onPaperWidth, onPaperHeight, accuracy: 0.5)
            XCTAssertEqual(box.rect.height, ScoreBox.height, accuracy: 0.0001)
        }
    }

    func testANarrowMarginShrinksTheSquareRatherThanSquashingIt() {
        // Printed lines leave only 0.05 of the page width. The box gets
        // smaller, but it stays square.
        let blocks = [line(0.2, 0.75, y: 0.4)]
        let size = ScoreBox.sizeForMargin(
            blocks: blocks,
            margin: .right,
            pageAspect: 1.4142
        )

        XCTAssertLessThan(size.width, ScoreBox.width(forPageAspect: 1.4142))
        XCTAssertEqual(size.width, size.height * 1.4142, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(size.height, ScoreBox.minSide)
    }

    func testTheBoxMovesLeftWhenThePageLeavesNoRoomOnTheRight() {
        let box = ScoreBox.placement(for: "2(a)", anchorY: 0.5, margin: .left)

        XCTAssertEqual(box.rect.minX, ScoreBox.leadingInset, accuracy: 0.0001)
        XCTAssertLessThan(box.rect.maxX, 0.13)
    }

    // MARK: Margin choice

    private func line(_ x: Double, _ width: Double, y: Double = 0.4) -> OCRTextBlock {
        OCRTextBlock(text: "1. A long printed line", x: x, y: y, width: width, height: 0.03)
    }

    func testTheRightMarginWinsWhenThePrintedLinesLeaveRoom() {
        // A typical worksheet: text starts at 0.14 and ends around 0.78.
        let blocks = [line(0.14, 0.64)]
        XCTAssertEqual(ScoreBox.preferredMargin(blocks: blocks), .right)
    }

    func testTheLeftMarginIsTheFallbackWhenTheRightIsCrowded() {
        // The line runs to the page edge; only the left margin is clear.
        let blocks = [line(0.20, 0.78)]
        XCTAssertEqual(ScoreBox.preferredMargin(blocks: blocks), .left)
    }

    func testTheRoomierMarginWinsWhenNeitherSideFits() {
        // Right leaves 0.04, left 0.08: neither fits a box, so take the wider.
        let blocks = [line(0.08, 0.88)]
        XCTAssertEqual(ScoreBox.preferredMargin(blocks: blocks), .left)
    }

    func testOnlyTheCroppedLinesCountWhenChoosingASide() {
        let blocks = [
            line(0.14, 0.64, y: 0.4),
            // A long line from another question that the crop never shows.
            line(0.20, 0.78, y: 0.8),
        ]
        XCTAssertEqual(
            ScoreBox.preferredMargin(blocks: blocks, band: CropBand(top: 0.3, bottom: 0.5)),
            .right
        )
    }

    func testTheBoxIsLevelWithTheMark() {
        let box = ScoreBox.placement(for: "1(a)", anchorY: 0.42)

        XCTAssertEqual(box.rect.midY, 0.42, accuracy: 0.0001)
    }

    func testTheBoxStaysOnThePageAtTheTopAndBottomEdges() {
        let top = ScoreBox.placement(for: "1(a)", anchorY: 0.001)
        let bottom = ScoreBox.placement(for: "9", anchorY: 0.999)

        XCTAssertGreaterThanOrEqual(top.rect.minY, 0)
        XCTAssertLessThanOrEqual(bottom.rect.maxY, 1)
    }

    func testACropClampsTheBoxIntoTheBandItShows() {
        // The mark's anchor is at the very bottom of the band; a box centred
        // there would be sliced off by the card.
        let band = CropBand(top: 0.2, bottom: 0.3)
        let box = ScoreBox.placement(for: "1(b)", anchorY: 0.299, band: band)

        XCTAssertGreaterThanOrEqual(box.rect.minY, band.top)
        XCTAssertLessThanOrEqual(box.rect.maxY, band.bottom)
    }

    func testAShortBandStillKeepsTheBoxVisibleFromItsTop() {
        // A band shorter than the box itself: there is no way to fit it whole,
        // so it starts at the band's top rather than above it.
        let band = CropBand(top: 0.4, bottom: 0.43)
        let box = ScoreBox.placement(for: "3", anchorY: 0.42, band: band)

        XCTAssertGreaterThanOrEqual(box.rect.minY, band.top)
    }

    func testInkWrittenInsideTheBoxCounts() {
        let box = ScoreBox.placement(for: "1(a)", anchorY: 0.4)

        XCTAssertTrue(box.contains(CGPoint(x: box.rect.midX, y: box.rect.midY)))
        // On the border, half a digit outside: still this question's score.
        XCTAssertTrue(box.contains(CGPoint(
            x: box.rect.minX - box.rect.width * 0.1,
            y: box.rect.midY
        )))
    }

    func testInkWrittenElsewhereOnThePageDoesNotCount() {
        let box = ScoreBox.placement(for: "1(a)", anchorY: 0.4)

        // The middle of the answer — where a teacher used to be able to write a
        // score and have it counted.
        XCTAssertFalse(box.contains(CGPoint(x: 0.4, y: 0.4)))
        // A digit a line below the box, comfortably outside the tolerance.
        XCTAssertFalse(box.contains(CGPoint(
            x: box.rect.midX,
            y: box.rect.maxY + ScoreBox.height
        )))
    }

    /// The hand-written score is judged on the ink's whole footprint, because
    /// a hurried digit is rarely centred in the box.
    func testDigitsWrittenAtTheEdgeOfTheBoxStillCount() {
        let box = ScoreBox.placement(for: "1(a)", anchorY: 0.4)

        // A "2" whose centre sits just outside the left border.
        let overhanging = CGRect(
            x: box.rect.minX - box.rect.width * 0.3,
            y: box.rect.midY - 0.02,
            width: box.rect.width * 0.45,
            height: 0.04
        )
        XCTAssertTrue(box.intersects(overhanging))

        // Ink a whole row away belongs to no box here.
        let elsewhere = CGRect(x: 0.4, y: 0.6, width: 0.05, height: 0.03)
        XCTAssertFalse(box.intersects(elsewhere))
    }

    func testInkInEachOfTwoNearbyBoxesFindsItsOwnBox() {
        let size = ScoreBox.sizeForMargin(blocks: [], margin: .right, pageAspect: 1.4142)
        let boxes = ScoreBox.placements(
            for: [("1(a)", 0.300), ("1(b)", 0.320)],
            size: size
        )
        let first = boxes.first { $0.questionRef == "1(a)" }!
        let second = boxes.first { $0.questionRef == "1(b)" }!

        XCTAssertEqual(
            ScoreBox.nearest(
                to: CGPoint(x: first.rect.midX, y: first.rect.midY),
                in: boxes
            )?.questionRef,
            "1(a)"
        )
        XCTAssertEqual(
            ScoreBox.nearest(
                to: CGPoint(x: second.rect.midX, y: second.rect.midY),
                in: boxes
            )?.questionRef,
            "1(b)"
        )
        XCTAssertNil(
            ScoreBox.nearest(to: CGPoint(x: 0.3, y: 0.7), in: boxes),
            "Ink written in the answer is annotation, not a score"
        )
    }

    func testNeighbouringQuestionsGetSeparateBoxes() {
        // The demo paper's questions are 0.08 of the page apart; each box must
        // stay inside its own row, or one digit could settle two questions.
        let first = ScoreBox.placement(for: "1(a)", anchorY: 0.207)
        let second = ScoreBox.placement(for: "1(b)", anchorY: 0.287)

        XCTAssertLessThan(first.rect.maxY, second.rect.minY)
    }

    // MARK: Kept handwriting

    func testRecognisedNumberIsRedrawnAsInk() {
        let rect = CGRect(x: 0, y: 0, width: 70, height: 44)
        let lines = NumberLettering.lines(for: "12", in: rect)

        XCTAssertFalse(lines.isEmpty, "A recognised number must leave ink in the box")
        XCTAssertEqual(lines.count, 2, "Two digits, two contours")
        for line in lines {
            XCTAssertGreaterThan(line.count, 3)
            for point in line {
                XCTAssertTrue(
                    rect.insetBy(dx: -3, dy: -3).contains(point),
                    "\(point) escaped the score box"
                )
            }
        }
    }

    func testLetteringFitsANarrowBox() {
        let rect = CGRect(x: 0, y: 0, width: 40, height: 30)
        let points = NumberLettering.lines(for: "10", in: rect).flatMap { $0 }
        XCTAssertFalse(points.isEmpty)
        let width = (points.map(\.x).max() ?? 0) - (points.map(\.x).min() ?? 0)
        XCTAssertLessThanOrEqual(width, rect.width + 4)
    }

    func testEmptyTextDrawsNothing() {
        XCTAssertTrue(NumberLettering.lines(for: "  ", in: CGRect(x: 0, y: 0, width: 60, height: 40)).isEmpty)
    }

    func testNeighbouringBoxesAreNeverGivenTheSameRow() {
        // Two answers whose anchors are closer than a box is tall: the boxes
        // used to overlap. Allocated together, the second moves clear.
        let boxes = ScoreBox.placements(for: [
            ("1(a)", 0.300),
            ("1(b)", 0.320),
            ("1(c)", 0.340),
        ])

        for (first, second) in zip(boxes, boxes.dropFirst()) {
            XCTAssertLessThanOrEqual(first.rect.maxY, second.rect.minY + 0.0001,
                                     "Boxes for neighbouring questions must not overlap")
        }
        XCTAssertLessThanOrEqual(boxes.map(\.rect.maxY).max() ?? 1, 1)
        XCTAssertGreaterThanOrEqual(boxes.map(\.rect.minY).min() ?? 0, 0)
    }

    func testABandThatExactlyFitsDoesNotClampTwoBoxesTogether() {
        // The Quiz 2C crop: three anchors 0.02 apart, and a band expanded to
        // exactly three full-size boxes. The old per-box bottom clamp pulled
        // the third box up into the second instead of sliding the column up
        // as a whole.
        let band = CropBand(top: 0.1157, bottom: 0.3137)
        let size = CGSize(width: 0.0821, height: 0.058)
        let boxes = ScoreBox.placements(
            for: [("A1", 0.19), ("A2", 0.21), ("A3", 0.23)],
            band: band,
            size: size
        ).sorted { $0.rect.minY < $1.rect.minY }

        XCTAssertEqual(boxes.count, 3)
        XCTAssertEqual(boxes[0].rect.minY, band.top + 0.004, accuracy: 0.0001)
        XCTAssertEqual(boxes[2].rect.maxY, band.bottom - 0.004, accuracy: 0.0001)
        for (first, second) in zip(boxes, boxes.dropFirst()) {
            XCTAssertLessThanOrEqual(
                first.rect.maxY,
                second.rect.minY,
                "\(first.questionRef) and \(second.questionRef) must not overlap"
            )
        }
    }

    func testAShortBandShrinksTheColumnWithoutOverlapping() {
        // The feed grows a crop before this is needed, but a band that is
        // still too short must not collapse boxes onto each other.
        let band = CropBand(top: 0.20, bottom: 0.25)
        let size = ScoreBox.sizeForMargin(blocks: [], margin: .right, pageAspect: 1.4142)
        let boxes = ScoreBox.placements(
            for: [("1(a)", 0.21), ("1(b)", 0.22), ("1(c)", 0.23)],
            band: band,
            size: size
        )

        XCTAssertEqual(boxes.count, 3)
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.rect.minY, band.top - 0.0001)
            XCTAssertLessThanOrEqual(box.rect.maxY, band.bottom + 0.0001)
            XCTAssertEqual(
                box.rect.width / max(box.rect.height, 0.0001),
                1.4142,
                accuracy: 0.01,
                "Shrinking must keep the box square"
            )
        }
        let ordered = boxes.sorted { $0.rect.minY < $1.rect.minY }
        for (first, second) in zip(ordered, ordered.dropFirst()) {
            XCTAssertLessThanOrEqual(first.rect.maxY, second.rect.minY + 0.0001)
        }
    }

    func testAPagesWorthOfBoxesStayInsideThePaper() {
        // A busy page: ten questions, each closer than a box is tall.
        let anchors = stride(from: 0.12, through: 0.84, by: 0.08).map { Double($0) }
        let questions = anchors.enumerated().map { ("Q\($0.offset + 1)", $0.element) }
        let boxes = ScoreBox.placements(for: questions)

        XCTAssertEqual(boxes.count, questions.count)
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.rect.minY, 0)
            XCTAssertLessThanOrEqual(box.rect.maxY, 1.0001)
        }
        for (first, second) in zip(boxes, boxes.dropFirst()) {
            XCTAssertLessThanOrEqual(first.rect.maxY, second.rect.minY + 0.0001)
        }
    }

    // MARK: Fast multi-box writing

    /// Let the deferred half of a settle run: callbacks are dispatched a
    /// runloop turn after the stroke so they never run inside it.
    /// Runs the main loop for a real interval.
    ///
    /// RunLoop.run(until:) returns as soon as it has serviced one source, so a
    /// single call never guaranteed that deferred work had landed. That made
    /// the score-settling tests flaky whenever the machine was busy — a
    /// concurrent UI-test launch was enough. Re-entering until the clock has
    /// actually moved costs a few milliseconds and removes the race.
    private func pumpMainLoop(_ interval: TimeInterval = 0.05) {
        let deadline = Date().addingTimeInterval(interval)
        while Date() < deadline {
            RunLoop.current.run(until: deadline)
        }
    }

    /// Pumps until the deferred work has actually landed.
    ///
    /// A fixed interval cannot express "the callback has run": the score
    /// callbacks are deliberately deferred so the touch that asked for them is
    /// never spent on a model save, and behind a full suite's main-queue
    /// backlog that can take longer than any constant worth picking. Waiting
    /// on the condition keeps the assertion about the value, not the clock.
    @discardableResult
    private func pumpUntil(_ condition: () -> Bool, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    /// Writing a number and moving straight to the next box used to leave the
    /// second number with the first field — the first box kept focus, read
    /// the new strokes as outside its bounds, and dropped them. Taking over
    /// the second box must commit the first box's pending score and let go.
    @MainActor
    func testAQuickMoveToTheNextBoxCommitsTheFirstNumber() {
        let first = ScribbleTextField()
        let second = ScribbleTextField()
        first.maxMark = 3
        second.maxMark = 3
        var firstScores: [Double] = []
        var secondScores: [Double] = []
        first.onScore = { firstScores.append($0) }
        second.onScore = { secondScores.append($0) }

        // One page's boxes share a session; that is what lets the second box
        // take the Pencil from the first.
        let session = ScribbleSession()
        first.session = session
        second.session = session

        let interaction = UIScribbleInteraction(delegate: first)
        first.scribbleInteractionWillBeginWriting(interaction)
        first.text = "1"
        first.sendActions(for: .editingChanged)

        second.scribbleInteractionWillBeginWriting(interaction)

        // Taking the Pencil claims the session and clears the box the teacher
        // left, synchronously; its callbacks land on the next runloop turn so
        // the touch that asked for them is never spent on a model save.
        XCTAssertEqual(first.text, "", "The first box is cleared after its score is taken")
        XCTAssertTrue(pumpUntil { !firstScores.isEmpty }, "The first box must settle as focus moves")
        XCTAssertEqual(firstScores, [1], "The first box must settle to the number that was written")
        XCTAssertTrue(secondScores.isEmpty, "The second box must not inherit the first score")

        second.text = "2"
        second.sendActions(for: .editingChanged)
        second.scribbleInteractionDidFinishWriting(interaction)
        XCTAssertTrue(pumpUntil { !secondScores.isEmpty }, "The second box settles its own number")
        XCTAssertEqual(secondScores, [2], "The second box settles its own number")
        XCTAssertEqual(firstScores, [1], "The first score is not repeated")
    }

    /// A box on another page must never be flushed by this page's writing.
    /// The session used to be one global static, so a mark written on one
    /// student's paper could settle a box on another's.
    @MainActor
    func testAWriteOnOnePageDoesNotSettleAnotherPagesBox() {
        let mine = ScribbleTextField()
        let theirs = ScribbleTextField()
        mine.maxMark = 3
        theirs.maxMark = 3
        var mineScores: [Double] = []
        var theirsScores: [Double] = []
        mine.onScore = { mineScores.append($0) }
        theirs.onScore = { theirsScores.append($0) }

        let mySession = ScribbleSession()
        let theirSession = ScribbleSession()
        mine.session = mySession
        theirs.session = theirSession

        let interaction = UIScribbleInteraction(delegate: theirs)
        mine.scribbleInteractionWillBeginWriting(interaction)
        mine.text = "2"
        mine.sendActions(for: .editingChanged)

        theirs.scribbleInteractionWillBeginWriting(interaction)
        pumpMainLoop()

        XCTAssertEqual(mine.text, "2", "Another page's box keeps its unfinished number")
        XCTAssertTrue(mineScores.isEmpty, "Another page's session must not settle it")
    }

    /// The tick sits under its box. It must never touch another box, never
    /// touch another tick, and never run off the page — including its shadow.
    /// Checked at both margins, two page widths and three column densities.
    @MainActor
    func testATickNeverOverlapsABoxOrAnotherTick() {
        for pageWidth in [500.0, 700.0] as [CGFloat] {
            for margin in [ScoreBox.Margin.right, .left] {
                for count in [3, 6, 9] {
                    assertTicksClear(
                        pageWidth: pageWidth,
                        pageHeight: 1000,
                        margin: margin,
                        count: count
                    )
                }
            }
        }
    }

    private func assertTicksClear(
        pageWidth: CGFloat,
        pageHeight: CGFloat,
        margin: ScoreBox.Margin,
        count: Int
    ) {
        // A deliberately dense page: every question claims the same row, so
        // the column has to push them apart with the reserved tick gap.
        let boxes = ScoreBox.placements(
            for: (1...count).map { ("Q\($0)", 0.5) },
            margin: margin,
            size: ScoreBox.defaultSize,
            minimumGap: ScoreTickButton.reservedHeight / pageHeight,
            bottomReserve: ScoreTickButton.reservedHeight / pageHeight
        )
        XCTAssertEqual(boxes.count, count)

        var ticks: [(ref: String, rect: CGRect)] = []
        for box in boxes {
            let placement = ScoreTickButton.placement(
                for: box,
                among: boxes,
                pageWidth: pageWidth,
                pageHeight: pageHeight
            )
            let center = ScoreTickButton.center(
                for: box,
                pageWidth: pageWidth,
                pageHeight: pageHeight,
                placement: placement
            )
            // The bar is as wide as the box and `height` tall, with the same
            // 4 pt of air the column reserved.
            let bar = CGRect(
                x: center.x - box.frame(pageWidth: pageWidth, pageHeight: pageHeight).width / 2,
                y: center.y - ScoreTickButton.height / 2,
                width: box.frame(pageWidth: pageWidth, pageHeight: pageHeight).width,
                height: ScoreTickButton.height
            )
            let withShadow = bar.insetBy(dx: -4, dy: -4)
            ticks.append((box.questionRef, withShadow))

            for other in boxes where other.questionRef != box.questionRef {
                let otherFrame = other.frame(pageWidth: pageWidth, pageHeight: pageHeight)
                XCTAssertFalse(
                    withShadow.intersects(otherFrame),
                    "\(box.questionRef)'s tick (\(placement), \(margin), width \(pageWidth), \(count) boxes) must clear \(other.questionRef)'s box"
                )
            }
            XCTAssertTrue(
                CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight).contains(withShadow),
                "\(box.questionRef)'s tick (\(placement), \(margin), width \(pageWidth), \(count) boxes) must stay on the page"
            )
        }

        for i in ticks.indices {
            for j in ticks.indices where j > i {
                XCTAssertFalse(
                    ticks[i].rect.intersects(ticks[j].rect),
                    "\(ticks[i].ref)'s tick must clear \(ticks[j].ref)'s tick (\(margin), width \(pageWidth), \(count) boxes)"
                )
            }
        }
    }

    // MARK: The paper's own total field

    /// A header that prints "Marks: ___/30" owns the total: the number goes in
    /// that blank, not in the corner.
    func testTheTotalFieldIsTheBlankAfterMarks() {
        let line = OCRTextBlock(
            text: "Class: 2 ___ Name: ___ Date: ___ Marks: ___/30",
            x: 0.08, y: 0.21, width: 0.84, height: 0.03
        )
        let field = PaperTotal.field(in: [line])
        let unwrapped = try! XCTUnwrap(field)
        XCTAssertGreaterThan(unwrapped.minX, 0.5, "The field sits after the word Marks")
        XCTAssertGreaterThan(unwrapped.width, 0.02, "The field has room for a total")
        XCTAssertEqual(unwrapped.minY, 0.21, accuracy: 0.0001)
    }

    /// No printed field means no field: the caller falls back to the corner.
    func testAPaperWithNoTotalFieldHasNone() {
        let line = OCRTextBlock(
            text: "Answer all questions in the spaces provided.",
            x: 0.1, y: 0.4, width: 0.8, height: 0.03
        )
        XCTAssertNil(PaperTotal.field(in: [line]))
    }

    /// OCR often gives the word and the blank separate boxes; the field still
    /// starts at the end of the word and is wide enough to write in.
    func testAMarksBlockWithNoSlashStillLeavesRoom() {
        let line = OCRTextBlock(
            text: "Marks:",
            x: 0.70, y: 0.2, width: 0.08, height: 0.03
        )
        let field = try! XCTUnwrap(PaperTotal.field(in: [line]))
        XCTAssertGreaterThanOrEqual(field.width, 0.07)
        XCTAssertLessThanOrEqual(field.maxX, 1.0)
    }

    /// The same resolver places the text on screen and in the PDF: inside the
    /// field when there is one, top-right with the export's margin when not.
    func testTheTotalRectIsCentredInTheFieldAndPinnedTopRightOtherwise() {
        let page = CGSize(width: 1000, height: 1400)
        let text = CGSize(width: 120, height: 30)

        let centre = PaperTotal.rect(
            field: CGRect(x: 0.5, y: 0.2, width: 0.1, height: 0.03),
            pageSize: page,
            textSize: text
        )
        XCTAssertEqual(centre.midX, 550, accuracy: 0.5)
        XCTAssertEqual(centre.midY, page.height * 0.2 + page.height * 0.015, accuracy: 0.5)

        let corner = PaperTotal.rect(field: nil, pageSize: page, textSize: text)
        XCTAssertEqual(corner.maxX, page.width - 24, accuracy: 0.5)
        XCTAssertEqual(corner.minY, 24, accuracy: 0.5)
    }

    /// A printed field already carries "/30", so the blank gets the total
    /// alone; the corner has no printed maximum and carries the fraction.
    func testTheTotalTextDropsTheDenominatorInsideAPrintedField() {
        XCTAssertEqual(
            PaperTotal.text(total: 26, maxTotal: 30, field: CGRect(x: 0.5, y: 0.2, width: 0.1, height: 0.03)),
            "26"
        )
        XCTAssertEqual(
            PaperTotal.text(total: 26, maxTotal: 30, field: nil),
            "26 / 30"
        )
    }

    // MARK: Drawn question areas

    func testCropLabelNamesTheSharedPart() {
        XCTAssertEqual(
            QuestionCrop(questionRefs: ["1(b)(i)", "1(b)(ii)", "1(b)(iii)"]).label,
            "1(b)"
        )
        XCTAssertEqual(QuestionCrop(questionRefs: ["3"]).label, "3")
        XCTAssertEqual(QuestionCrop(questionRefs: []).label, "Crop")
    }

    private func spec(_ ref: String, order: Int) -> QuestionSpec {
        QuestionSpec(
            sortOrder: order,
            questionRef: ref,
            blankPageIndex: 0,
            anchorX: 0.14,
            anchorY: 0.2,
            questionText: ref,
            markingCriteria: "",
            modelAnswer: "",
            maxMark: 1
        )
    }

    func testALayoutIsCompleteOnlyWhenEveryRowIsCoveredExactlyOnce() {
        let assignment = Assignment(title: "Quiz", maxTotal: 4)
        assignment.questionSpecs = [spec("1(a)", order: 0), spec("1(b)", order: 1)]

        XCTAssertFalse(assignment.hasCompleteCropLayout)

        let segment = CropSegment(pageIndex: 0, x: 0.1, y: 0.1, width: 0.8, height: 0.1)
        assignment.crops = [
            QuestionCrop(questionRefs: ["1(a)"], segments: [segment]),
        ]
        XCTAssertFalse(assignment.hasCompleteCropLayout, "1(b) is still uncovered")
        XCTAssertEqual(assignment.uncoveredQuestionRefs, ["1(b)"])

        assignment.crops += [QuestionCrop(questionRefs: ["1(b)"], segments: [segment])]
        XCTAssertTrue(assignment.hasCompleteCropLayout)

        // The same row twice is not coverage.
        assignment.crops += [QuestionCrop(questionRefs: ["1(b)"], segments: [segment])]
        XCTAssertFalse(assignment.hasCompleteCropLayout)
    }

    func testCropsRoundTripThroughTheAssignmentsData() {
        let assignment = Assignment(title: "Quiz", maxTotal: 4)
        assignment.crops = [
            QuestionCrop(
                questionRefs: ["1(b)"],
                segments: [
                    CropSegment(pageIndex: 1, x: 0.1, y: 0.2, width: 0.8, height: 0.15),
                    CropSegment(pageIndex: 2, x: 0.1, y: 0.02, width: 0.8, height: 0.2),
                ],
                sortOrder: 0
            )
        ]
        XCTAssertEqual(assignment.crops.count, 1)
        XCTAssertEqual(assignment.crops.first?.segments.count, 2)
        XCTAssertEqual(assignment.crops.first?.questionRefs, ["1(b)"])
    }

    // MARK: The teacher's own crop

    func testARowTheTeacherFramedIsBoxedInsideThatCropNotBesideTheGuessedAnswer() {
        // The answer's guessed end is at 0.9; the teacher's crop is at
        // 0.2…0.5. The drawn area wins — that is the whole point of the crop
        // view, and the whole-paper canvas has to agree with it.
        let crop = ScoreBox.CropHint(
            band: CropBand(top: 0.2, bottom: 0.5),
            group: UUID(),
            rank: 0
        )
        let boxes = ScoreBox.placements(
            for: [("1(a)", 0.9)],
            cropHints: ["1(a)": crop]
        )

        let box = try! XCTUnwrap(boxes.first)
        XCTAssertGreaterThanOrEqual(box.rect.minY, 0.2)
        XCTAssertLessThanOrEqual(box.rect.maxY, 0.5)
        XCTAssertEqual(box.rect.midY, 0.35, accuracy: 0.02)
    }

    func testRowsSharingOneCropStackDownItWithoutTouching() {
        let group = UUID()
        let band = CropBand(top: 0.2, bottom: 0.5)
        let hints = [
            "1(b)(i)": ScoreBox.CropHint(band: band, group: group, rank: 0),
            "1(b)(ii)": ScoreBox.CropHint(band: band, group: group, rank: 1),
            "1(b)(iii)": ScoreBox.CropHint(band: band, group: group, rank: 2),
        ]
        // Anchors deliberately out of order: inside a crop the rubric's order
        // decides, not whatever the recogniser guessed.
        let boxes = ScoreBox.placements(
            for: [("1(b)(i)", 0.48), ("1(b)(ii)", 0.21), ("1(b)(iii)", 0.30)],
            cropHints: hints
        )
        XCTAssertEqual(boxes.count, 3)

        let byRef = Dictionary(uniqueKeysWithValues: boxes.map { ($0.questionRef, $0) })
        let first = try! XCTUnwrap(byRef["1(b)(i)"])
        let second = try! XCTUnwrap(byRef["1(b)(ii)"])
        let third = try! XCTUnwrap(byRef["1(b)(iii)"])

        XCTAssertLessThan(first.rect.maxY, second.rect.minY)
        XCTAssertLessThan(second.rect.maxY, third.rect.minY)
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.rect.minY, 0.2)
            XCTAssertLessThanOrEqual(box.rect.maxY, 0.5)
        }
    }

    func testAnUnframedRowKeepsItsOldPlacement() {
        let band = CropBand(top: 0.2, bottom: 0.5)
        let hints = [
            "1(a)": ScoreBox.CropHint(band: band, group: UUID(), rank: 0)
        ]
        let withHint = ScoreBox.placements(
            for: [("1(a)", 0.8), ("2(a)", 0.62)],
            cropHints: hints
        )
        let legacy = ScoreBox.placements(for: [("1(a)", 0.8), ("2(a)", 0.62)])
        let framed = try! XCTUnwrap(withHint.first { $0.questionRef == "1(a)" })
        XCTAssertGreaterThanOrEqual(framed.rect.minY, 0.2)

        // With no crop at all the placement is byte-for-byte the old one, so
        // an assignment that never used the crop view cannot shift.
        let none = ScoreBox.placements(for: [("1(a)", 0.8), ("2(a)", 0.62)], cropHints: [:])
        XCTAssertEqual(none.map(\.rect), legacy.map(\.rect))
        XCTAssertEqual(none.map(\.questionRef), legacy.map(\.questionRef))
        XCTAssertEqual(withHint.count, 2)
    }

    func testACropButtingAgainstAFreeRowStillLeavesAGap() {
        // A short crop ending at 0.30 and a free row guessed at 0.31: two
        // separate runs must not produce two overlapping squares.
        let band = CropBand(top: 0.2, bottom: 0.30)
        let boxes = ScoreBox.placements(
            for: [("1(a)", 0.31), ("2(a)", 0.5)],
            cropHints: ["1(a)": ScoreBox.CropHint(band: band, group: UUID(), rank: 0)]
        )
        let sorted = boxes.sorted { $0.rect.minY < $1.rect.minY }
        XCTAssertEqual(sorted.count, 2)
        XCTAssertGreaterThanOrEqual(
            sorted[1].rect.minY - sorted[0].rect.maxY,
            ScoreBox.gap - 0.0001
        )
    }
}
