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

    /// The box is a square on the paper. `height` is its side as a fraction
    /// of the page's height; the matching width fraction follows the page's
    /// own aspect ratio, so the target looks square on an A4 sheet instead of
    /// stretching into a wide bar.
    ///
    /// The side is about three quarters of the old box's area and still
    /// comfortably holds one handwritten digit.
    static let height: CGFloat = 0.058
    /// The smallest side the box shrinks to before it starts to encroach on
    /// the printed text. Still usable for a single digit.
    static let minSide: CGFloat = 0.042
    /// Vertical breathing room between two boxes in one margin.
    static let gap: CGFloat = 0.008
    /// An approximation of the tick bar's row in page fractions, used only to
    /// grow a crop band tall enough for the bars. The real placement measures
    /// the rendered page, so this never decides where a bar goes.
    static let tickRowFraction: CGFloat = 0.030
    /// Distance kept from the page edge the box hugs.
    static let leadingInset: CGFloat = 0.014
    /// A4's height ÷ width. Used where no real page is at hand.
    static let referenceAspect: CGFloat = 1.4142

    /// The width fraction that makes a `height`-tall box square on a page
    /// with this height ÷ width ratio.
    static func width(forPageAspect aspect: CGFloat) -> CGFloat {
        height * max(aspect, 0.2)
    }

    /// A square box at the standard size on an A4 page.
    static var defaultSize: CGSize {
        CGSize(width: width(forPageAspect: referenceAspect), height: height)
    }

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
        anchorRange: ClosedRange<Double>? = nil,
        pageAspect: CGFloat = referenceAspect
    ) -> Margin {
        let lines = visibleLines(blocks, band: band, anchorRange: anchorRange)
        guard !lines.isEmpty else { return .right }

        let aspect = max(pageAspect, 0.2)
        let textRight = lines.map { $0.x + $0.width }.max() ?? 1
        let textLeft = lines.map(\.x).min() ?? 0
        let rightSpace = 1 - textRight
        let leftSpace = textLeft

        // The crop feed is right-handed: the teacher marks down the right
        // edge even when the page's printed lines run close to it. The box
        // shrinks to whatever strip is free instead of moving left.
        if preferRight {
            let minimal = minSide * aspect + leadingInset
            if rightSpace >= minimal { return .right }
            if leftSpace >= minimal { return .left }
            return rightSpace >= leftSpace ? .right : .left
        }

        let need = width(forPageAspect: aspect) + leadingInset + 0.012
        if rightSpace >= need { return .right }
        if leftSpace >= need { return .left }
        return rightSpace >= leftSpace ? .right : .left
    }

    /// The square the boxes can use in `margin` without covering the printed
    /// lines visible in the band. Right margins take the free strip; a narrow
    /// strip produces a smaller square rather than a rectangle or a box on
    /// the wrong side.
    static func sizeForMargin(
        blocks: [OCRTextBlock],
        band: CropBand? = nil,
        margin: Margin,
        anchorRange: ClosedRange<Double>? = nil,
        pageAspect: CGFloat = referenceAspect
    ) -> CGSize {
        let aspect = max(pageAspect, 0.2)
        let ideal = CGSize(width: height * aspect, height: height)
        let lines = visibleLines(blocks, band: band, anchorRange: anchorRange)
        guard !lines.isEmpty else { return ideal }

        let free: CGFloat
        switch margin {
        case .right:
            let textRight = lines.map { $0.x + $0.width }.max() ?? 1
            free = 1 - textRight
        case .left:
            free = lines.map(\.x).min() ?? 0
        }
        let usable = free - leadingInset - 0.004
        let side = min(height, max(usable / aspect, minSide))
        return CGSize(width: side * aspect, height: side)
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
        size: CGSize = ScoreBox.defaultSize
    ) -> ScoreBox {
        let width = size.width
        let height = size.height
        let x = margin == .right ? 1 - leadingInset - width : leadingInset
        var y = min(max(CGFloat(anchorY) - height / 2, 0.006), 0.994 - height)
        if let band {
            let top = CGFloat(band.top) + 0.004
            let bottom = CGFloat(band.bottom) - height - 0.004
            y = bottom >= top ? min(max(y, top), bottom) : max(top, 0)
        }
        return ScoreBox(
            questionRef: questionRef,
            rect: CGRect(x: x, y: y, width: width, height: size.height)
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
        size: CGSize = ScoreBox.defaultSize,
        /// The smallest gap the column may leave between two boxes. The score
        /// box's visible gap is too tight to hold anything else; a caller that
        /// parks a control under each box raises the floor so the column makes
        /// room for it instead of letting the control overlap a neighbour.
        minimumGap: CGFloat = ScoreBox.gap,
        /// Room kept free below the last box, so a control under it still has
        /// somewhere to sit instead of being pushed off the page.
        bottomReserve: CGFloat = 0
    ) -> [ScoreBox] {
        guard !questions.isEmpty else { return [] }
        let topLimit = band.map { CGFloat($0.top) + 0.004 } ?? 0.006
        let bottomLimit = (band.map { CGFloat($0.bottom) - 0.004 } ?? 0.994) - bottomReserve
        let available = max(bottomLimit - topLimit, 0.001)
        let extent = CGFloat(questions.count)
        let gapCount = CGFloat(max(questions.count - 1, 0))
        // A crop holding three questions can be shorter than three boxes and
        // their gaps. The feed grows it before this point, but on a page that
        // is itself too short the column must still fit: the gap tightens,
        // then the squares shrink. They never collapse onto each other.
        let wantedGap = max(gap, minimumGap)
        let effectiveGap = gapCount > 0
            ? min(wantedGap, available / max(extent * 3, 1))
            : wantedGap
        let boxHeight = min(
            size.height,
            max((available - effectiveGap * gapCount) / extent, 0.0005)
        )
        let aspect = size.width / max(size.height, 0.0001)
        let boxWidth = min(size.width, boxHeight * aspect)
        let x = margin == .right ? 1 - leadingInset - boxWidth : leadingInset

        var boxes = questions.map {
            placement(
                for: $0.questionRef,
                anchorY: $0.anchorY,
                band: band,
                margin: margin,
                size: CGSize(width: boxWidth, height: boxHeight)
            )
        }
        let order = questions.indices.sorted { questions[$0].anchorY < questions[$1].anchorY }

        // Place each box below the one before it. Do not clamp an individual
        // box to the band's bottom: clamping the last box there while its
        // neighbour is already lower is exactly what made two boxes overlap.
        // Let the column run past the bottom, then slide the whole column up
        // together so every gap survives.
        var previousBottom = topLimit - effectiveGap
        for index in order {
            let y = max(
                boxes[index].rect.minY,
                topLimit,
                previousBottom + effectiveGap
            )
            boxes[index].rect.origin = CGPoint(x: x, y: y)
            previousBottom = y + boxHeight
        }

        if let first = order.first, let last = order.last,
           boxes[last].rect.maxY > bottomLimit {
            // Slide up by at most the room above the first box. The column's
            // total height was already fitted to the band, so once the first
            // box reaches the top every later box is inside the bottom.
            let overflow = boxes[last].rect.maxY - bottomLimit
            let slack = max(boxes[first].rect.minY - topLimit, 0)
            let shift = min(overflow, slack)
            if shift > 0 {
                for index in order {
                    boxes[index].rect.origin.y -= shift
                }
            }
        }
        return boxes
    }

    /// Where the teacher's own crop puts one row on this page.
    ///
    /// The crop view lets a teacher draw a question's area once. That
    /// rectangle is a stronger statement of where the question is than an
    /// anchor guessed from the end of the answer, so where one exists it
    /// decides the box, and the whole-paper canvas agrees with the crop the
    /// teacher drew.
    struct CropHint: Equatable {
        /// The crop's slice of this page, in page fractions.
        var band: CropBand
        /// Rows sharing a crop are placed together, stacked inside it.
        var group: UUID
        /// The row's position inside its crop, in the rubric's own order.
        var rank: Int
    }

    /// Every box on one page, preferring the teacher's own crop.
    ///
    /// A row the crop view covers is placed beside (and inside) that crop,
    /// stacked down its band when the crop owns several rows. Rows no crop
    /// covers keep the automatic placement on the detected anchor. The two
    /// runs are then nudged apart, so a crop that butts against a neighbouring
    /// row still yields boxes that never touch.
    static func placements(
        for questions: [(questionRef: String, anchorY: Double)],
        cropHints: [String: CropHint],
        band: CropBand? = nil,
        margin: Margin = .right,
        size: CGSize = ScoreBox.defaultSize,
        minimumGap: CGFloat = ScoreBox.gap,
        bottomReserve: CGFloat = 0
    ) -> [ScoreBox] {
        guard !questions.isEmpty else { return [] }

        // Insertion order, so the result does not depend on dictionary
        // iteration: groups appear in the order the caller listed them.
        var groupOrder: [UUID] = []
        var groups: [UUID: [(questionRef: String, anchorY: Double, hint: CropHint)]] = [:]
        var loose: [(questionRef: String, anchorY: Double)] = []
        for question in questions {
            guard let hint = cropHints[question.questionRef] else {
                loose.append(question)
                continue
            }
            if groups[hint.group] == nil { groupOrder.append(hint.group) }
            groups[hint.group, default: []].append(
                (question.questionRef, question.anchorY, hint)
            )
        }

        var boxes: [ScoreBox] = []
        for key in groupOrder {
            guard let members = groups[key] else { continue }
            // Rubric order, not the guessed anchors: the teacher drew the
            // area, so its rows run down the page as they were given.
            let ordered = members.sorted { $0.hint.rank < $1.hint.rank }
            let cropBand = ordered[0].hint.band
            let placed = ordered.enumerated().map { index, member in
                (
                    questionRef: member.questionRef,
                    // Spread the rows across the crop, so `placements`
                    // stacks them inside it rather than around one point.
                    anchorY: cropBand.top
                        + cropBand.height * (Double(index) + 0.5) / Double(ordered.count),
                    band: cropBand
                )
            }
            // One crop band for the whole group: its rows are clamped to it.
            boxes += Self.placements(
                for: placed.map { ($0.questionRef, $0.anchorY) },
                band: cropBand,
                margin: margin,
                size: size,
                minimumGap: minimumGap,
                bottomReserve: bottomReserve
            )
        }
        if !loose.isEmpty {
            boxes += Self.placements(
                for: loose,
                band: band,
                margin: margin,
                size: size,
                minimumGap: minimumGap,
                bottomReserve: bottomReserve
            )
        }
        let separated = separated(
            boxes,
            topLimit: band.map { CGFloat($0.top) + 0.004 } ?? 0.006,
            bottomLimit: (band.map { CGFloat($0.bottom) - 0.004 } ?? 0.994) - bottomReserve,
            gap: max(gap, minimumGap)
        )
        // Back to the caller's order: the separation pass sorts by position,
        // but a page's list reads best in rubric order.
        let byRef = Dictionary(
            separated.map { ($0.questionRef, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return questions.compactMap { byRef[$0.questionRef] }
    }

    /// Pushes boxes from different runs apart without moving them further
    /// than the page allows. Boxes are ordered by where they landed, then each
    /// one is lifted to clear its neighbour. If that runs past the page, the
    /// whole column slides up together, so every gap survives.
    private static func separated(
        _ boxes: [ScoreBox],
        topLimit: CGFloat,
        bottomLimit: CGFloat,
        gap: CGFloat
    ) -> [ScoreBox] {
        guard boxes.count > 1 else { return boxes }
        var result = boxes.sorted { $0.rect.minY < $1.rect.minY }
        for index in 1..<result.count {
            let floor = result[index - 1].rect.maxY + gap
            if result[index].rect.minY < floor - 0.0001 {
                result[index].rect.origin.y = floor
            }
        }
        if let last = result.last, last.rect.maxY > bottomLimit {
            let overflow = last.rect.maxY - bottomLimit
            let shift = min(overflow, max(result[0].rect.minY - topLimit, 0))
            if shift > 0 {
                for index in result.indices {
                    result[index].rect.origin.y -= shift
                }
            }
        }
        return result
    }

    /// The box a mark whose ink is centred on `center` belongs to.
    ///
    /// Two boxes are often closer than a hurried digit is tall, so the
    /// nearest box within a generous reach wins. This is what keeps a quick
    /// `1` in the first box and `2` in the second from being read as one
    /// number spanning both.
    static func nearest(to center: CGPoint, in boxes: [ScoreBox]) -> ScoreBox? {
        var best: (box: ScoreBox, distance: CGFloat)?
        for box in boxes {
            let reach = box.rect.insetBy(
                dx: -box.rect.width * 0.5,
                dy: -box.rect.height * 0.5
            )
            guard reach.contains(center) else { continue }
            let dx = max(max(box.rect.minX - center.x, 0), center.x - box.rect.maxX)
            let dy = max(max(box.rect.minY - center.y, 0), center.y - box.rect.maxY)
            let distance = hypot(dx, dy)
            if best == nil || distance < best!.distance {
                best = (box, distance)
            }
        }
        return best?.box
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
            dy: -rect.height * 0.25
        )
        return reach.intersects(inkRect)
    }

    /// The drawn box, grown by the same tolerance `contains` uses.
    var tolerated: CGRect {
        rect.insetBy(
            dx: -rect.width * 0.16,
            dy: -rect.height * 0.22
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

// MARK: - The paper's own total

/// Where a marked paper's total belongs.
///
/// A worksheet usually prints its own total field — "Marks: ___/30" in the
/// header. Writing the total there looks like the paper was marked; writing it
/// in the top-right whitespace is the fallback for papers that print none. The
/// canvas and the exported PDF both ask this type, so the number lands in the
/// same place on screen and on paper.
enum PaperTotal {
    /// The printed field, in page-normalized coordinates, from the blank
    /// version's OCR. Nil when the page prints no total field.
    static func field(in blocks: [OCRTextBlock]) -> CGRect? {
        for block in blocks {
            let text = block.text
            let lower = text.lowercased()
            guard let marks = lower.range(of: "marks") else { continue }
            // A line that merely talks about marking is not a field.
            guard lower.contains(":") || lower.contains("/") || lower.contains("_") else { continue }

            let characters = max(text.count, 1)
            let start = text.distance(from: text.startIndex, to: marks.upperBound)
            let after = text[marks.upperBound...]
            let slash = after.firstIndex(of: "/")

            let x = block.x + block.width * Double(start) / Double(characters)
            var width: Double
            if let slash {
                let end = text.distance(from: text.startIndex, to: slash)
                width = block.width * Double(max(end - start, 1)) / Double(characters)
            } else {
                // OCR often splits "Marks:" and the blank into separate boxes.
                // From the end of the word is the field either way.
                width = max(0.07, block.width * 0.25)
            }
            if width < 0.035 { width = 0.07 }
            let clampedX = min(max(x, 0), 0.94)
            let clampedWidth = min(width, 1 - clampedX)
            guard clampedWidth > 0.02 else { continue }

            return CGRect(
                x: clampedX,
                y: min(max(block.y, 0), 0.98),
                width: clampedWidth,
                height: max(block.height, 0.012)
            )
        }
        return nil
    }

    /// What to write. A printed field already ends in "/30", so the blank
    /// takes the awarded total alone; the corner has no printed maximum, so
    /// it carries the whole fraction.
    static func text(total: Double, maxTotal: Double, field: CGRect?) -> String {
        field == nil
            ? "\(Format.mark(total)) / \(Format.mark(maxTotal))"
            : Format.mark(total)
    }

    /// The rect the total text is drawn in, in page points. The field centres
    /// the number inside the blank it was printed for; the fallback pins it to
    /// the top-right corner with the same margin as the old summary box.
    static func rect(field: CGRect?, pageSize: CGSize, textSize: CGSize) -> CGRect {
        guard let field else {
            return CGRect(
                x: max(pageSize.width - textSize.width - 24, 8),
                y: 24,
                width: textSize.width,
                height: textSize.height
            )
        }
        let box = CGRect(
            x: field.minX * pageSize.width,
            y: field.minY * pageSize.height,
            width: field.width * pageSize.width,
            height: field.height * pageSize.height
        )
        return CGRect(
            x: box.midX - textSize.width / 2,
            y: box.midY - textSize.height / 2,
            width: textSize.width,
            height: textSize.height
        )
    }
}
