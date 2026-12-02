import SwiftUI

/// The AI's one-line note beside each score box, drawn over the paper.
///
/// Display only — the layer never takes a touch, so the Pencil keeps writing
/// and a finger keeps paging exactly as before. The text is small and set at
/// 0.88 over a half-strength pane: solid enough to read on the ruled scan
/// without pretending the note is a card.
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
    /// the full paper and in a zoomed card. 1.5% of the sheet: a note is an
    /// annotation on the student's work, so it stays a size below the print it
    /// sits beside.
    private var fontSize: CGFloat {
        min(max(pageWidth * MarkLabelLayout.noteFontFraction, 11), 19)
    }

    /// The note's text, with the question's ref in front when the caller
    /// asked for one. Tinted like the mark's own verdict, so the ribbon on the
    /// paper matches the score box beside it.
    private func labelText(ref: String, text: String) -> Text {
        // The prototype's ink: near-black body, verdict-tinted ref. The ref
        // carries the colour so a glance down the page finds the marks that
        // lost something, while the sentence itself stays plain enough to read
        // over ruling.
        // The whole note takes the mark's colour — green when the question
        // earned its marks, red when it did not — so the verdict is what the
        // eye catches first on a busy sheet. The ref is a touch heavier than
        // the sentence; the sentence stays light.
        let tint = tints[ref] ?? Color(red: 0.18, green: 0.18, blue: 0.16)
        // Medium, not bold: the note is an annotation on someone's work, not a
        // heading. A face that heavy shouted over the handwriting it explains.
        let body = Text(text)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundColor(tint)
        if let title = titles[ref] {
            return Text(title)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundColor(tint)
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
                        // Near-opaque ink over a half-strength pane: the note
                        // reads on a grey scan, while the ruling and the answer
                        // still show at the margins of the words.
                        .opacity(0.88)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.78)
                        .allowsTightening(true)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 4)
                        // The pane is attached to the words, then the slot
                        // frame only positions it: attaching the background
                        // after the frame stretched it to the measured slot,
                        // which ran past the end of short notes.
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .opacity(0.5)
                        )
                        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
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
