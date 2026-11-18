import CoreGraphics
import Foundation

/// The red box in a question's margin.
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
    /// The narrowest a box may get when it has to share the margin with
    /// printed text. Still comfortably writable on a card.
    static let minWidth: CGFloat = 0.06
    static let height: CGFloat = 0.058
    /// Vertical breathing room between two boxes in one margin.
    static let gap: CGFloat = 0.008
    /// Distance kept from the page edge the box hugs.
    static let leadingInset: CGFloat = 0.014

    /// The page fraction a crop needs to show `count` full-size boxes with
    /// their gaps and a little breathing room at each end.
    static func requiredBandHeight(for count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * height
            + gap * CGFloat(max(count - 1, 0))
            + gap
    }

    /// Which margin a page's marks and score boxes should use.
    enum Margin: Equatable {
        case left
        case right
    }

    /// Right first: a worksheet's right margin is where the rest of the page
    /// is blank, and it is where teachers expect a score to sit. The left
    /// margin is the fallback for pages whose printed lines run all the way to
    /// the right edge.
    ///
    /// `blocks` are the page's OCR lines; pass the band's lines in a crop so
    /// only the part of the page on screen counts.
    static func preferredMargin(
        blocks: [OCRTextBlock],
        band: CropBand? = nil,
        preferRight: Bool = false,
        anchorRange: ClosedRange<Double>? = nil
    ) -> Margin {
        let lines = visibleLines(blocks, band: band, anchorRange: anchorRange)
        guard !lines.isEmpty else { return .right }

        let textRight = lines.map { $0.x + $0.width }.max() ?? 1
        let textLeft = lines.map(\.x).min() ?? 0
        let rightSpace = 1 - textRight
        let leftSpace = textLeft

        // The crop feed is right-handed: the teacher marks down the right
        // edge even when the page's printed lines run close to it. The box
        // narrows to whatever strip is free instead of moving left.
        if preferRight {
            let minimal = minWidth + leadingInset
            if rightSpace >= minimal { return .right }
            if leftSpace >= minimal { return .left }
            return rightSpace >= leftSpace ? .right : .left
        }

        let need = width + leadingInset + 0.012
        if rightSpace >= need { return .right }
        if leftSpace >= need { return .left }
        return rightSpace >= leftSpace ? .right : .left
    }

    /// The width the boxes can use in `margin` without covering the printed
    /// lines visible in the band. Right margins take the free strip; a narrow
    /// strip produces a narrower box rather than a box on the wrong side.
    static func widthForMargin(
        blocks: [OCRTextBlock],
        band: CropBand? = nil,
        margin: Margin,
        anchorRange: ClosedRange<Double>? = nil
    ) -> CGFloat {
        let lines = visibleLines(blocks, band: band, anchorRange: anchorRange)
        guard !lines.isEmpty else { return width }

        let free: CGFloat
        switch margin {
        case .right:
            let textRight = lines.map { $0.x + $0.width }.max() ?? 1
            free = 1 - textRight
        case .left:
            free = lines.map(\.x).min() ?? 0
        }
        let usable = free - leadingInset - 0.004
        return min(width, max(usable, minWidth))
    }

    /// The printed lines that can actually collide with the score boxes.
    ///
    /// The band alone is too broad: a crop that starts at a section heading
    /// sees "(3 marks)" in the top-right corner, decides the right margin is
    /// occupied, and moves every box to the left. `anchorRange` narrows the
    /// comparison to the rows the answers and boxes live on.
    private static func visibleLines(
        _ blocks: [OCRTextBlock],
        band: CropBand?,
        anchorRange: ClosedRange<Double>? = nil
    ) -> [OCRTextBlock] {
        blocks.filter { block in
            let middle = block.y + block.height / 2
            if let band, !(middle >= band.top && middle <= band.bottom) { return false }
            if let anchorRange, !anchorRange.contains(middle) { return false }
            return true
        }
    }

    /// Where a question's box sits: hard against the chosen margin, level with
    /// the mark's anchor (the end of the answer).
    ///
    /// Inside the question feed the crop is only one band of the page, so the
    /// box is clamped into that band — a box outside the card is a box nobody
    /// can write in.
    static func placement(
        for questionRef: String,
        anchorY: Double,
        band: CropBand? = nil,
        margin: Margin = .right,
        width: CGFloat = ScoreBox.width
    ) -> ScoreBox {
        let x = margin == .right ? 1 - leadingInset - width : leadingInset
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
        band: CropBand? = nil,
        margin: Margin = .right,
        width: CGFloat = ScoreBox.width
    ) -> [ScoreBox] {
        guard !questions.isEmpty else { return [] }
        let gap = ScoreBox.gap
        let topLimit = band.map { CGFloat($0.top) + 0.004 } ?? 0.006
        let bottomLimit = band.map { CGFloat($0.bottom) - 0.004 } ?? 0.994

        var boxes = questions.map {
            placement(
                for: $0.questionRef,
                anchorY: $0.anchorY,
                band: band,
                margin: margin,
                width: width
            )
        }
        let order = questions.indices.sorted { questions[$0].anchorY < questions[$1].anchorY }

        // A crop holding three questions can be shorter than three boxes and
        // their gaps. Stacking them anyway collapsed every box onto the same
        // row — three marks, two visible boxes, and the third hidden inside
        // the second. The column shrinks its boxes to fit instead, and each
        // box keeps its own row.
        let available = max(bottomLimit - topLimit, height)
        let needed = height * CGFloat(order.count) + gap * CGFloat(max(order.count - 1, 0))
        // Never let the fallback collapse two boxes onto each other. If the
        // band really cannot hold full-size boxes, the boxes get thinner —
        // but they stay in their own rows. The question feed extends the band
        // before this is needed, so this is the last-resort branch.
        let boxHeight: CGFloat = needed > available
            ? max((available - gap * CGFloat(max(order.count - 1, 0))) / CGFloat(order.count), 0.001)
            : height
        for index in boxes.indices {
            boxes[index].rect.size.height = boxHeight
        }

        var previousBottom = topLimit - gap
        for index in order {
            var y = max(boxes[index].rect.minY, previousBottom + gap)
            y = min(y, max(bottomLimit - boxHeight, topLimit))
            boxes[index].rect.origin.y = y
            previousBottom = y + boxHeight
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
            dx: -rect.width * 0.45,
            dy: -ScoreBox.height * 0.25
        )
        return reach.intersects(inkRect)
    }

    /// The drawn box, grown by the same tolerance `contains` uses.
    var tolerated: CGRect {
        rect.insetBy(
            dx: -rect.width * 0.16,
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
