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

    /// The note's type size, tied to the page width so it reads the same on
    /// the full paper and in a zoomed card. 1.7% of the sheet is the 12 px the
    /// prototype settled on at 1149 px wide.
    private var fontSize: CGFloat {
        min(max(pageWidth * 0.017, 10), 16)
    }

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
                    // One line, sized to the page rather than to a card: the
                    // placement already measured this exact width, so the
                    // note must not wrap or shrink inside it. The wash is a
                    // hint of paper white, not a panel — the note has to stay
                    // legible over handwriting without hiding it.
                    Text(placement.text)
                        .font(.system(size: fontSize, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.80))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(width: frame.width, height: frame.height, alignment: .leading)
                        .background(
                            Color.white.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                        )
                        .shadow(color: Color.white.opacity(0.85), radius: 1.2, x: 0, y: 0)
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
