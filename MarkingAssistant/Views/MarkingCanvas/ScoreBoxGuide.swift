import SwiftUI

/// Draws a question's score box on the page.
///
/// The box is a guide, not a control: it never takes touches, so the canvas
/// underneath receives the stroke. Its question label is pinned to the
/// top-left corner; the score itself is printed in the middle.
struct ScoreBoxGuide: View {
    let box: ScoreBox
    /// The question's maximum, shown as "/3".
    let maxMark: Double
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    /// The AI mark this question's written score displaced, when the teacher
    /// had already approved it. Turns the box amber and names the other
    /// number — the conflict lives where it was created.
    var conflictMark: Double? = nil
    /// True while a pen is in hand: the box brightens to become a target.
    var isActive: Bool = false
    /// The teacher has written the score themselves. The box goes green to say
    /// the mark is theirs; red means it is still only the AI's proposal.
    var isWritten: Bool = false
    /// Points to slide the box up when the page is shown through a crop —
    /// the feed's cards start at the band's top, not the page's.
    var pageOffsetY: CGFloat = 0

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    private var ink: Color {
        if conflictMark != nil { return MAColor.warning }
        return isWritten ? MAInk.full : MAInk.pen
    }

    private var stroke: Color {
        ink.opacity(isActive ? 0.85 : 0.6)
    }

    /// The label tracks the box: large on the paper, still legible in a small
    /// crop. The same formula sizes it in the exported PDF.
    private var labelFontSize: CGFloat {
        min(max(frame.height * 0.27, 10), 16)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(ink.opacity(isActive ? 0.10 : 0.06))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        stroke,
                        style: StrokeStyle(
                            lineWidth: isActive ? 2 : 1.5,
                            dash: [6, 4]
                        )
                    )
            }
            // Which question this box answers, inside its top-left corner.
            .overlay(alignment: .topLeading) {
                Text(QuestionRef.display(box.questionRef))
                    .font(.system(size: labelFontSize, weight: .bold).monospacedDigit())
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(2)
            }
            .overlay(alignment: .bottomLeading) {
                // Only when the score box displaced an approved AI mark.
                if let conflictMark {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 7, weight: .bold))
                        Text("AI \(Format.mark(conflictMark))")
                            .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                            .strikethrough()
                    }
                    .foregroundStyle(MAColor.warning)
                    .padding(.bottom, 1)
                    .padding(.leading, 4)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY + pageOffsetY)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(conflictMark.map {
                "Score box for \(QuestionRef.display(box.questionRef)), out of \(Format.mark(maxMark)); this score overrides the approved AI mark of \(Format.mark($0))"
            } ?? "Score box for \(QuestionRef.display(box.questionRef)), out of \(Format.mark(maxMark))")
            .accessibilityHint("Write the mark here or under the answer")
            .accessibilityIdentifier("scoreBox-\(QuestionRef.display(box.questionRef))")
    }
}

/// One-tap acceptance of the AI's suggested mark.
///
/// A bar the width of the score box, sitting clear of it and never overlapping
/// the box or the box below. A finger or the Pencil can tap it; a stroke that
/// begins in the box is untouched, because the bar only ever sees the touch
/// that lands on the bar itself. It disappears the moment a number is written.
struct ScoreTickButton: View {
    enum Placement { case below, above, left, right }

    let box: ScoreBox
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    var pageOffsetY: CGFloat = 0
    let placement: Placement
    let onTap: () -> Void
    /// The Pencil may only press the bar while no drawing tool is active —
    /// otherwise a stroke meant for the box next door would settle the mark.
    /// A finger can always press it: nothing else on this bar uses one.
    var allowsPencilTap: Bool = true
    var questionLabel: String? = nil

    /// Same height as before; only the shape changed from a circle to a bar
    /// as wide as the box it belongs to.
    static let height: CGFloat = 24
    /// Space between the box and the bar.
    static let gap: CGFloat = 2
    /// What the box column must leave between two boxes so this bar fits under
    /// the upper one: the bar, its gap, and 4 pt of air.
    static let reservedHeight: CGFloat = height + gap + 4

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    private var center: CGPoint {
        Self.center(
            for: box,
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            pageOffsetY: pageOffsetY,
            placement: placement
        )
    }

    /// The bar's centre, in the caller's coordinate space. Split out so the
    /// placement rules are testable without rendering.
    static func center(
        for box: ScoreBox,
        pageWidth: CGFloat,
        pageHeight: CGFloat,
        pageOffsetY: CGFloat = 0,
        placement: Placement
    ) -> CGPoint {
        let frame = box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
        let raw = rawCenter(for: frame, placement: placement)
        let half = height / 2
        return CGPoint(
            x: min(max(raw.x, 0), pageWidth),
            y: min(max(raw.y + pageOffsetY, half), max(pageHeight - half, half))
        )
    }

    private static func rawCenter(for frame: CGRect, placement: Placement) -> CGPoint {
        switch placement {
        case .below:
            CGPoint(x: frame.midX, y: frame.maxY + gap + height / 2)
        case .above:
            CGPoint(x: frame.midX, y: frame.minY - gap - height / 2)
        case .left:
            CGPoint(x: frame.minX - gap - frame.width / 2, y: frame.midY)
        case .right:
            CGPoint(x: frame.maxX + gap + frame.width / 2, y: frame.midY)
        }
    }

    var body: some View {
        TickBar(
            label: "Use the AI's score for \(questionLabel ?? QuestionRef.display(box.questionRef))",
            identifier: "scoreTick-\(QuestionRef.display(box.questionRef))",
            allowsPencilTap: allowsPencilTap,
            onTap: onTap
        )
        .frame(width: frame.width, height: Self.height)
        .position(center)
    }

    /// Layout edits allow boxes anywhere on the page. A side placement keeps
    /// the accept button available when both vertical slots are occupied.
    static func safePlacements(
        for candidates: [ScoreBox],
        among boxes: [ScoreBox],
        pageWidth: CGFloat,
        pageHeight: CGFloat
    ) -> [String: Placement] {
        let bounds = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        var occupied = boxes.map { $0.frame(pageWidth: pageWidth, pageHeight: pageHeight) }
        var placements: [String: Placement] = [:]
        let preferences: [Placement] = [.below, .above, .left, .right]
        for box in candidates {
            let frame = box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
            for candidate in preferences {
                let center = rawCenter(for: frame, placement: candidate)
                let bar = CGRect(
                    x: center.x - frame.width / 2, y: center.y - height / 2,
                    width: frame.width, height: height
                )
                guard bounds.contains(bar), !occupied.contains(where: { $0.intersects(bar) }) else { continue }
                occupied.append(bar)
                placements[box.questionRef] = candidate
                break
            }
        }
        return placements
    }

    /// Where to put the bar without covering the box or the next one.
    /// `boxes` is the whole page's column.
    static func placement(
        for box: ScoreBox,
        among boxes: [ScoreBox],
        pageWidth: CGFloat,
        pageHeight: CGFloat
    ) -> Placement {
        let selfFrame = box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
        // The bar, its gap and the air before the neighbour. The box column is
        // asked to leave this much between boxes, and the band is grown by the
        // same amount, so `below` is the normal answer.
        let required = reservedHeight
        let frames = boxes
            .filter { $0.questionRef != box.questionRef }
            .map { $0.frame(pageWidth: pageWidth, pageHeight: pageHeight) }

        // A box at the end of the column measures against the page edge.
        let nextBelow = frames
            .filter { $0.minY >= selfFrame.maxY }
            .map(\.minY)
            .min() ?? pageHeight * 0.994
        let nextAbove = frames
            .filter { $0.maxY <= selfFrame.minY }
            .map(\.maxY)
            .max() ?? pageHeight * 0.006

        // A page fraction round-trips through floating point, so a gap that
        // was reserved as exactly `required` may land a hair under it.
        let tolerance: CGFloat = 0.5
        if nextBelow - selfFrame.maxY >= required - tolerance { return .below }
        if selfFrame.minY - nextAbove >= required - tolerance { return .above }
        return .below
    }
}

/// The bar itself, in UIKit so the target can be larger than the ink.
private struct TickBar: UIViewRepresentable {
    let label: String
    let identifier: String
    var allowsPencilTap: Bool = true
    let onTap: () -> Void

    func makeUIView(context: Context) -> TickView {
        let view = TickView()
        view.onTap = onTap
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
        view.allowsPencilTap = allowsPencilTap
        return view
    }

    func updateUIView(_ view: TickView, context: Context) {
        view.onTap = onTap
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
        view.allowsPencilTap = allowsPencilTap
    }

    final class TickView: UIView, UIGestureRecognizerDelegate {
        var onTap: (() -> Void)?
        /// False while a drawing tool is active: the Pencil must be able to
        /// start a stroke beside the box without settling a mark.
        var allowsPencilTap: Bool = true {
            didSet { applyTouchTypes() }
        }

        private let fill = CAShapeLayer()
        private let mark = UIImageView()
        private var tapRecognizer: UITapGestureRecognizer?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false

            fill.fillColor = MAInk.full.cgColor
            layer.addSublayer(fill)

            mark.image = UIImage(
                systemName: "checkmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .black)
            )
            mark.tintColor = .white
            mark.contentMode = .center
            addSubview(mark)

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            // A finger always accepts a mark. The Pencil is added only while no
            // drawing tool is active, so a stroke meant for the box next door
            // cannot settle the mark — and the bar never simply vanishes
            // because the teacher picked up the eraser.
            tap.cancelsTouchesInView = false
            tap.delegate = self
            addGestureRecognizer(tap)
            tapRecognizer = tap
            applyTouchTypes()

            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        private func applyTouchTypes() {
            tapRecognizer?.allowedTouchTypes = allowsPencilTap
                ? [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.pencil.rawValue),
                ]
                : [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        }

        /// A finger target bigger than the bar: taps were landing just outside
        /// and needing a second press.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            bounds.insetBy(dx: -10, dy: -6).contains(point)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            fill.frame = bounds
            fill.path = UIBezierPath(roundedRect: bounds, cornerRadius: 6).cgPath
            mark.frame = bounds
        }

        @objc private func handleTap() {
            MAHaptic.fire(.light)
            onTap?()
        }
    }
}
