import CoreGraphics
import Foundation

/// The red box in a question's right margin.
///
/// A hand-written score used to count anywhere near a question, which meant
/// the teacher had to remember where "near" ended and the recogniser had to
/// guess which question a stray digit belonged to. Now every question has one
/// marked place to write the score: ink inside this box settles the mark, ink
/// outside it is ordinary annotation on the page.
struct ScoreBox: Equatable {
    /// The question this box settles.
    var questionRef: String
    /// Page-normalized rect (0…1, top-left origin) — the same space as
    /// `QuestionResult.anchorX/Y`, so paper, crops and export agree.
    var rect: CGRect

    /// Box proportions as page fractions. A4 on an iPad draws the page a few
    /// hundred points wide, so 0.105 of the width is a comfortably large
    /// target for a single digit, and 0.058 of the height clears the spacing
    /// between neighbouring questions on a typical worksheet.
    static let width: CGFloat = 0.105
    static let height: CGFloat = 0.058
    /// Distance kept from the page's left edge. The score box lives in the
    /// left margin, above the question number: worksheets nearly always leave
    /// that column blank, while the right margin is where answers run to and
    /// where the printed text crowds the page edge.
    static let leadingInset: CGFloat = 0.014

    /// Where a question's box sits: hard against the left margin, level with
    /// the mark's anchor (the end of the answer).
    ///
    /// Inside the question feed the crop is only one band of the page, so the
    /// box is clamped into that band — a box outside the card is a box nobody
    /// can write in.
    static func placement(
        for questionRef: String,
        anchorY: Double,
        band: CropBand? = nil
    ) -> ScoreBox {
        let x = leadingInset
        var y = min(max(CGFloat(anchorY) - height / 2, 0.006), 0.994 - height)
        if let band {
            let top = CGFloat(band.top) + 0.004
            let bottom = CGFloat(band.bottom) - height - 0.004
            y = bottom >= top ? min(max(y, top), bottom) : max(top, 0)
        }
        return ScoreBox(
            questionRef: questionRef,
            rect: CGRect(x: x, y: y, width: width, height: height)
        )
    }

    /// Every box on one page, allocated together. A single box is placed
    /// level with its answer; a page's worth are then pushed apart so two
    /// boxes never overlap, however close the questions are. Each stays as
    /// near its own answer as its neighbours allow.
    static func placements(
        for questions: [(questionRef: String, anchorY: Double)],
        band: CropBand? = nil
    ) -> [ScoreBox] {
        guard !questions.isEmpty else { return [] }
        let gap: CGFloat = 0.008
        let topLimit = band.map { CGFloat($0.top) + 0.004 } ?? 0.006
        let bottomLimit = band.map { CGFloat($0.bottom) - 0.004 } ?? 0.994

        var boxes = questions.map {
            placement(for: $0.questionRef, anchorY: $0.anchorY, band: band)
        }
        let order = questions.indices.sorted { questions[$0].anchorY < questions[$1].anchorY }

        var previousBottom = topLimit - gap
        for index in order {
            var y = max(boxes[index].rect.minY, previousBottom + gap)
            y = min(y, max(bottomLimit - height, topLimit))
            boxes[index].rect.origin.y = y
            previousBottom = y + height
        }

        // Nothing ran off the bottom: pull the whole column up by the overflow
        // so the last box is fully on the page.
        if let last = order.last, boxes[last].rect.maxY > bottomLimit {
            let overflow = boxes[last].rect.maxY - bottomLimit
            for index in order {
                boxes[index].rect.origin.y = max(boxes[index].rect.minY - overflow, topLimit)
            }
        }
        return boxes
    }

    /// True when ink centred on `point` was written in this box.
    ///
    /// The tolerance is a hair wider than the drawn box: a digit hurried onto
    /// the border still counts, while a number written across the page — the
    /// old behaviour — does not.
    func contains(_ point: CGPoint) -> Bool {
        tolerated.contains(point)
    }

    /// True when the ink's whole footprint touches this box. Teachers write
    /// the score quickly and rarely centre it, so the recogniser asks "did
    /// this go in the box?" of the full stroke cluster, not one sample point.
    ///
    /// The margin either side of the box is wider horizontally than
    /// vertically: the box hugs the page's right edge, where there is nothing
    /// else to confuse a stray digit with, while the questions above and below
    /// are only a line away.
    func intersects(_ inkRect: CGRect) -> Bool {
        guard inkRect.width > 0 || inkRect.height > 0 else {
            return contains(CGPoint(x: inkRect.midX, y: inkRect.midY))
        }
        let reach = rect.insetBy(
            dx: -ScoreBox.width * 0.45,
            dy: -ScoreBox.height * 0.25
        )
        return reach.intersects(inkRect)
    }

    /// The drawn box, grown by the same tolerance `contains` uses.
    var tolerated: CGRect {
        rect.insetBy(
            dx: -ScoreBox.width * 0.16,
            dy: -ScoreBox.height * 0.22
        )
    }

    /// The box's on-screen frame for a page drawn at this size.
    func frame(pageWidth: CGFloat, pageHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX * pageWidth,
            y: rect.minY * pageHeight,
            width: rect.width * pageWidth,
            height: rect.height * pageHeight
        )
    }
}
