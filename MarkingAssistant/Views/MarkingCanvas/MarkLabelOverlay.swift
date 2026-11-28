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
    /// The heading each note carries, keyed by question ref. Empty in the
    /// feed, where the crop already names the question.
    var titles: [String: String] = [:]
    /// The heading's colour per ref — the mark's verdict, so the note reads
    /// green, red or AI-grey at a glance.
    var tints: [String: Color] = [:]

    /// The note's type size, tied to the page width so it reads the same on
    /// the full paper and in a zoomed card. 1.7% of the sheet is the 12 px the
    /// prototype settled on at 1149 px wide.
    private var fontSize: CGFloat {
        min(max(pageWidth * 0.017, 10), 16)
    }

    /// The note's text, with the question's ref in front when the caller
    /// asked for one. Bold and tinted like the mark's own verdict, so the
    /// ribbon on the paper matches the score box beside it.
    private func labelText(ref: String, text: String) -> Text {
        let body = Text(text)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundColor(.primary.opacity(0.80))
        if let title = titles[ref] {
            // Each run carries its own font and colour: an outer
            // .foregroundStyle on the concatenated Text would override the
            // title's verdict tint and make the whole note grey.
            return Text(title)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundColor(tints[ref] ?? .primary)
                + Text(" ")
                + body
        }
        return body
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
                    // note must not wrap or shrink inside it. The backing is a
                    // frosted pane: it blurs the ruling and print behind the
                    // words just enough to read them, without turning the note
                    // into a card sitting on the paper.
                    labelText(ref: ref, text: placement.text)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(width: frame.width, height: frame.height, alignment: .leading)
                        .background(
                            .ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(Color.white.opacity(0.28))
                        )
                        .position(x: frame.midX, y: frame.midY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            "\(titles[ref] ?? "AI note") for \(QuestionRef.display(ref)): \(placement.text)"
                        )
                }
            }
        }
        .frame(width: pageWidth, height: pageHeight, alignment: .topLeading)
        // Same contract as the AI badges: a ghost, never a control.
        .allowsHitTesting(false)
    }
}
