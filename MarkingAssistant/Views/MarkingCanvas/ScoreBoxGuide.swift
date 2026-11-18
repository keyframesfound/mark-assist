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
