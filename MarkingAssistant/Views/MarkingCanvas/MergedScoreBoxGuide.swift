import SwiftUI

/// The margin box for a merged run of one-mark answers: the range at the
/// top-left, the total at the bottom. Same dashed language as a single box, so
/// it reads as the same kind of object, just standing for more.
struct MergedScoreBoxGuide: View {
    let group: ScoreBoxGroup
    /// Where the column actually placed this run. The guide is drawn there, not
    /// at the anchor, so it can never sit on the box above or below it.
    let box: ScoreBox
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    var isActive: Bool = false

    /// One box the size of any other mark, at the top of the run it stands for
    /// — beside the first question of the group, never over the question that
    /// follows it.
    private var frame: CGRect {
        box.frame(pageWidth: pageWidth, pageHeight: pageHeight)
    }

    private var ink: Color {
        group.awarded >= group.total - 0.001 ? MAInk.full : MAInk.pen
    }

    private var labelFontSize: CGFloat {
        min(max(frame.height * 0.27, 10), 16)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(ink.opacity(isActive ? 0.10 : 0.06))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        ink.opacity(isActive ? 0.85 : 0.6),
                        style: StrokeStyle(lineWidth: isActive ? 2 : 1.5, dash: [6, 4])
                    )
            }
            // The same reading as any other box: the questions it covers at
            // the top-left, the total filling the box.
            .overlay(alignment: .topLeading) {
                Text(group.id)
                    .font(.system(size: labelFontSize, weight: .bold).monospacedDigit())
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(2)
            }
            .overlay {
                Text("\(Format.mark(group.awarded))/\(Format.mark(group.total))")
                    .font(.system(size: labelFontSize, weight: .heavy).monospacedDigit())
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 2)
                    .padding(.top, labelFontSize * 0.6)
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(group.id): \(Format.mark(group.awarded)) of \(Format.mark(group.total))")
    }
}
