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

    private static let diameter: CGFloat = 26
    private static let gap: CGFloat = 3

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    private var center: CGPoint {
        let radius = Self.diameter / 2
        switch placement {
        case .below:
            return CGPoint(
                x: frame.midX,
                y: frame.maxY + Self.gap + radius + pageOffsetY
            )
        case .above:
            return CGPoint(
                x: frame.midX,
                y: frame.minY - Self.gap - radius + pageOffsetY
            )
        case .outer:
            // The box hugs a page edge, so the outside of that edge is the
            // only clear side left. `leadingInset` keeps the circle on paper.
            let x = box.rect.midX > 0.5
                ? frame.maxX + Self.gap + radius
                : frame.minX - Self.gap - radius
            return CGPoint(x: x, y: frame.midY + pageOffsetY)
        }
    }

    var body: some View {
        Button {
            MAHaptic.fire(.light)
            onTap()
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .black))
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
        // The circle, the gap and two points of air before the neighbour.
        let required = diameter + gap + 2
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

        if nextBelow - selfFrame.maxY >= required { return .below }
        if selfFrame.minY - nextAbove >= required { return .above }
        return .outer
    }
}
