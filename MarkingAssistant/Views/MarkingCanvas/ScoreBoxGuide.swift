import SwiftUI

/// A transparent tap target over a score box.
///
/// Writing and tapping share the same square: the Scribble field handles taps
/// when it is mounted, and this target covers the cases where it is not (pan
/// mode, the simulator, or a device with Scribble unavailable).
///
/// It is a FINGER-only tap. The Pencil owns the box for writing, so a Pencil
/// press neither opens the sidebar nor is swallowed — it carries on to the
/// canvas, which is where a stroke in that square belongs.
struct ScoreBoxTapTarget: View {
    let box: ScoreBox
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    var pageOffsetY: CGFloat = 0
    let onTap: () -> Void

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    var body: some View {
        FingerTapSurface(
            label: "Show reasoning for \(box.questionRef)",
            identifier: "scoreBoxReasoning-\(box.questionRef)",
            onTap: onTap
        )
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX, y: frame.midY + pageOffsetY)
    }
}

/// A clear tap target that only a finger can hit. UIKit rather than
/// `.onTapGesture` because SwiftUI's gesture has no touch-type filter, so a
/// Pencil press used to open the sidebar from the box it was writing in.
private struct FingerTapSurface: UIViewRepresentable {
    let label: String
    let identifier: String
    let onTap: () -> Void

    func makeUIView(context: Context) -> TapView {
        let view = TapView()
        view.onTap = onTap
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
        return view
    }

    func updateUIView(_ view: TapView, context: Context) {
        view.onTap = onTap
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
    }

    final class TapView: UIView {
        var onTap: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            addGestureRecognizer(tap)

            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        /// A Pencil touch is not hit here at all, so it reaches the canvas.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            let touches = event?.allTouches ?? []
            guard let landed = touches.first(where: { $0.phase == .began }) ?? touches.first
            else { return true }
            return landed.type == .direct
        }

        @objc private func handleTap() {
            onTap?()
        }
    }
}

/// Draws a question's score box on the page.
///
/// The box is a guide, not a control: it never takes touches, so the canvas
/// underneath receives the stroke. The mark's maximum is printed faintly in
/// the corner — the one number that belongs in this box.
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
        ink.opacity(isActive ? 0.7 : 0.45)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(ink.opacity(isActive ? 0.07 : 0.035))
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
                "Score box for \(box.questionRef), out of \(Format.mark(maxMark)); this score overrides the approved AI mark of \(Format.mark($0))"
            } ?? "Score box for \(box.questionRef), out of \(Format.mark(maxMark))")
            .accessibilityHint("Write the mark here or under the answer")
            .accessibilityIdentifier("scoreBox-\(box.questionRef)")
    }
}

/// One-tap acceptance of the AI's suggested mark.
///
/// A bar the width of the score box, sitting clear of it and never overlapping
/// the box or the box below. A finger or the Pencil can tap it; a stroke that
/// begins in the box is untouched, because the bar only ever sees the touch
/// that lands on the bar itself. It disappears the moment a number is written.
struct ScoreTickButton: View {
    enum Placement { case below, above }

    let box: ScoreBox
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    var pageOffsetY: CGFloat = 0
    let placement: Placement
    let onTap: () -> Void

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
        switch placement {
        case .below:
            return CGPoint(
                x: frame.midX,
                y: frame.maxY + gap + height / 2 + pageOffsetY
            )
        case .above:
            return CGPoint(
                x: frame.midX,
                y: frame.minY - gap - height / 2 + pageOffsetY
            )
        }
    }

    var body: some View {
        TickBar(
            label: "Use the AI's score for \(box.questionRef)",
            identifier: "scoreTick-\(box.questionRef)",
            onTap: onTap
        )
        .frame(width: frame.width, height: Self.height)
        .position(center)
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
    let onTap: () -> Void

    func makeUIView(context: Context) -> TickView {
        let view = TickView()
        view.onTap = onTap
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
        return view
    }

    func updateUIView(_ view: TickView, context: Context) {
        view.onTap = onTap
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
    }

    final class TickView: UIView, UIGestureRecognizerDelegate {
        var onTap: (() -> Void)?

        private let fill = CAShapeLayer()
        private let mark = UIImageView()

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
            // Either hand accepts a mark. The Pencil writes in the box next
            // door, and that stays true: a stroke that starts in the box never
            // reaches this view, so only a deliberate tap on the bar counts.
            tap.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue),
            ]
            tap.cancelsTouchesInView = false
            tap.delegate = self
            addGestureRecognizer(tap)

            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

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
