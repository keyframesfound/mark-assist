import SwiftUI

/// A transparent tap target over a score box.
///
/// Writing and tapping share the same square: the Scribble field handles taps
/// when it is mounted, and this target covers the cases where it is not (pan
/// mode, the simulator, or a device with Scribble unavailable). It is a tap
/// only — a pencil stroke still belongs to the canvas underneath.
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
        Color.clear
            .frame(width: frame.width, height: frame.height)
            .contentShape(Rectangle())
            .position(x: frame.midX, y: frame.midY + pageOffsetY)
            .onTapGesture(perform: onTap)
            .accessibilityElement()
            .accessibilityLabel("Show reasoning for \(box.questionRef)")
            .accessibilityIdentifier("scoreBoxReasoning-\(box.questionRef)")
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
/// It is a finger target, not an ink surface: it is always placed clear of the
/// box, because a Pencil stroke inside the box belongs to the writing field.
/// Below the box is the default; when the next box is too close it goes above,
/// and when both are blocked it goes to the page-edge side of the box.
struct ScoreTickButton: View {
    enum Placement { case below, above, outer }

    let box: ScoreBox
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    var pageOffsetY: CGFloat = 0
    let placement: Placement
    let onTap: () -> Void

    static let diameter: CGFloat = 24
    /// Space between the box and the circle.
    static let gap: CGFloat = 2
    /// What the box column must leave between two boxes so this control fits
    /// below the upper one: the circle, its gap, and 4 pt of air so neither
    /// the circle nor its shadow touches the next box.
    static let reservedHeight: CGFloat = diameter + gap + 4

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

    /// The circle's centre, in the caller's coordinate space. Split out so the
    /// placement rules are testable without rendering.
    static func center(
        for box: ScoreBox,
        pageWidth: CGFloat,
        pageHeight: CGFloat,
        pageOffsetY: CGFloat = 0,
        placement: Placement
    ) -> CGPoint {
        let frame = box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
        let radius = diameter / 2
        switch placement {
        case .below:
            return CGPoint(
                x: frame.midX,
                y: frame.maxY + gap + radius + pageOffsetY
            )
        case .above:
            // The box above may already have put its own tick in this gap.
            // Shift sideways so the two sit beside each other instead of on
            // top of each other; still above this box, so no box is covered.
            let inward: CGFloat = box.rect.midX > 0.5 ? -1 : 1
            return CGPoint(
                x: frame.midX + inward * (diameter + 12),
                y: frame.minY - gap - radius + pageOffsetY
            )
        case .outer:
            // The box hugs a page edge, so the outside of that edge is the
            // only clear side left. Clamped to stay on the page: a control
            // half off the paper is worse than one that overlaps its own box.
            let edge: CGFloat = 2
            let x = box.rect.midX > 0.5
                ? min(frame.maxX + gap + radius, pageWidth - radius - edge)
                : max(frame.minX - gap - radius, radius + edge)
            return CGPoint(x: x, y: frame.midY + pageOffsetY)
        }
    }

    var body: some View {
        Button {
            MAHaptic.fire(.light)
            onTap()
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .black))
                .foregroundStyle(.white)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(MAInk.full, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1))
                .shadow(color: MAShadow.tint.opacity(0.18), radius: 3, x: 0, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .position(center)
        .accessibilityLabel("Use the AI's score for \(box.questionRef)")
        .accessibilityHint("Puts the suggested mark in the box and turns it green")
        .accessibilityIdentifier("scoreTick-\(box.questionRef)")
    }

    /// Where to put the button without covering the box or the next one.
    /// `boxes` is the whole page's column; the nearest box below and above
    /// decide whether there is room. Falls back to the page-edge side.
    static func placement(
        for box: ScoreBox,
        among boxes: [ScoreBox],
        pageWidth: CGFloat,
        pageHeight: CGFloat
    ) -> Placement {
        let selfFrame = box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
        // The circle, its gap and the air before the neighbour. The box column
        // is asked to leave this much between boxes (`minimumGap:`), so a
        // column that has been laid out with room always chooses `.below`
        // instead of squeezing the control into a neighbour.
        let required = reservedHeight
        let frames = boxes
            .filter { $0.questionRef != box.questionRef }
            .map { $0.frame(pageWidth: pageWidth, pageHeight: pageHeight) }

        // A box at the end of the column measures against the page edge. The
        // margins match `ScoreBox`'s own inset from the paper.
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
        return .outer
    }
}
