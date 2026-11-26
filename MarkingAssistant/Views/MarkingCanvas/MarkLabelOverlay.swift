import SwiftUI

/// The AI's one-line note beside each score box, drawn over the paper.
///
/// Display only — the layer never takes a touch, so the Pencil keeps writing
/// and a finger keeps paging exactly as before. The text is small and slightly
/// transparent: it is a reminder of what the AI saw, not a card to read.
struct MarkLabelOverlay: View {
    /// Accepted frames, keyed by question ref, in page-normalized coordinates.
    let labels: [String: MarkLabelLayout.Placement]
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    /// Points to slide the notes up when the page is shown through a crop —
    /// the feed's cards start at the band's top, not the page's.
    var pageOffsetY: CGFloat = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(labels.keys.sorted(), id: \.self) { ref in
                if let placement = labels[ref] {
                    let frame = CGRect(
                        x: placement.frame.minX * pageWidth,
                        y: placement.frame.minY * pageHeight + pageOffsetY,
                        width: placement.frame.width * pageWidth,
                        height: placement.frame.height * pageHeight
                    )
                    Text(placement.text)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.72))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .padding(3)
                        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                        .background(
                            MAColor.surface.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                        )
                        .position(x: frame.midX, y: frame.midY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("AI note for \(ref): \(placement.text)")
                }
            }
        }
        .frame(width: pageWidth, height: pageHeight, alignment: .topLeading)
        // Same contract as the AI badges: a ghost, never a control.
        .allowsHitTesting(false)
    }
}
