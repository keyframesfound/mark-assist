import SwiftUI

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
    /// True while a pen is in hand: the box brightens to become a target.
    var isActive: Bool = false
    /// Points to slide the box up when the page is shown through a crop —
    /// the feed's cards start at the band's top, not the page's.
    var pageOffsetY: CGFloat = 0

    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    private var stroke: Color {
        MAInk.pen.opacity(isActive ? 0.7 : 0.45)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(MAInk.pen.opacity(isActive ? 0.07 : 0.035))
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
            .overlay(alignment: .topTrailing) {
                Text("/\(Format.mark(maxMark))")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(stroke)
                    .padding(.top, 2)
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY + pageOffsetY)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Score box for \(box.questionRef), out of \(Format.mark(maxMark))")
            .accessibilityHint("Write the mark here with the pen")
            .accessibilityIdentifier("scoreBox-\(box.questionRef)")
    }
}
