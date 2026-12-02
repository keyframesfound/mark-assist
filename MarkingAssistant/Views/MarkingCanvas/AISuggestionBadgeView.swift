import SwiftUI

/// Ghost ink — the Copilot layer. AI suggestions render as faint violet pen
/// marks directly where the answer ends: a tick or cross plus the score,
/// weightless, no chrome. There is nothing to accept: the AI's figure sits in
/// the question's score box as a proposal, and the teacher settles it by
/// writing their own number in that box with the Pencil. Confirmed marks dry
/// into the teacher's red pen ink on the paper.
///
/// The same ink is drawn in two places: on the whole-paper canvas and inside a
/// question-feed crop. Both render through `MarkInkView` so they can never
/// drift.
struct AISuggestionBadgeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Bindable var result: QuestionResult
    let pageWidth: CGFloat
    let pageHeight: CGFloat

    /// Normalized y of the crop's top edge. Question-feed cards clip the page
    /// to a band; subtracting this before positioning puts the mark in the
    /// right place inside that band without changing any other math.
    var cropTop: Double = 0
    /// Height of the visible box this mark is drawn into, in points. Zero on
    /// the paper canvas, where the whole page can be seen. Inside a crop the
    /// band is all there is, so a mark sitting near its edge has to be nudged
    /// back in — otherwise the card slices the tick and its score.
    var visibleHeight: CGFloat = 0
    /// In a crop there is no room beside the answer: the mark is stacked and
    /// parked in the page margin, where the printed text never runs.
    var compact: Bool = false
    /// Which margin the page's marks use for this crop.
    var margin: ScoreBox.Margin = .right
    /// The question's score box, in page fractions. In a compact mark the
    /// badge is placed clear of it instead of sharing its row.
    var scoreBoxRect: CGRect? = nil
    /// Drag-to-reposition, reported as a translation in points. Only wired up
    /// inside crops; the whole-paper canvas leaves marks where OCR put them.
    var onDragMark: ((CGSize) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    /// Distinguishes the same question's mark across a class of cards.
    var identifierSuffix: String = ""

    var body: some View {
        MarkInkView(
            result: result,
            compact: compact,
            boxSize: boxFrame?.size ?? .zero,
            identifier: "aiSuggestion-\(QuestionRef.display(result.questionRef))\(identifierSuffix)"
        )
        .fixedSize(horizontal: !compact, vertical: !compact)
        // In a crop (and on the paper) the mark *is* the score box: the score
        // prints inside it.
        .frame(width: boxFrame?.width, height: boxFrame?.height)
        .position(x: boxFrame?.midX ?? x, y: boxFrame?.midY ?? y)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: result.state)
    }

    // MARK: Layout + interaction

    /// The score box, in this view's points. Compact marks are drawn inside
    /// it — the number where the teacher's number will go.
    private var boxFrame: CGRect? {
        guard compact, let scoreBoxRect else { return nil }
        return CGRect(
            x: CGFloat(scoreBoxRect.minX) * pageWidth,
            y: (CGFloat(scoreBoxRect.minY) - CGFloat(cropTop)) * pageHeight,
            width: CGFloat(scoreBoxRect.width) * pageWidth,
            height: CGFloat(scoreBoxRect.height) * pageHeight
        )
    }

    /// Leading-edge anchoring: the badge grows to the right of the answer so
    /// the tick starts just past the last line instead of over the text.
    private var x: CGFloat {
        let anchor = CGFloat(result.anchorX) * pageWidth
        // Half of the widest the mark gets, so it can't be clipped by the page
        // edge.
        let half: CGFloat = 40
        if compact {
            return margin == .right
                ? max(pageWidth - half - 8, half + 4)
                : min(half + 8, pageWidth - half - 4)
        }
        let desired = anchor + half
        guard pageWidth > half * 2 else { return pageWidth / 2 }
        return min(max(desired, half + 8), pageWidth - half - 8)
    }

    private var y: CGFloat {
        let raw = (CGFloat(result.anchorY) - CGFloat(cropTop)) * pageHeight
        // Inside a crop the visible box is the band, not the page: keep the
        // ink fully in frame however close the answer sits to the edge.
        if visibleHeight > 0 {
            let half = min(34, visibleHeight / 2)
            return min(max(raw, half), visibleHeight - half)
        }
        // Inside a crop the mark only needs enough room to stay tappable.
        let margin: CGFloat = 30
        guard pageHeight > margin * 2 else { return pageHeight / 2 }
        return min(max(raw, margin), pageHeight - margin)
    }
}

// MARK: - Ink

/// The mark itself: violet ghost ink while the AI's suggestion is undecided,
/// the teacher's red pen once it is settled. No positioning, no bubble — the
/// caller decides where it sits.
struct MarkInkView: View {
    @Bindable var result: QuestionResult
    /// The score box this mark is drawn in: compact marks live inside it, so
    /// the number is sized to the box and printed in its middle.
    var compact: Bool = false
    /// The score box this mark is drawn in, in points. Compact marks scale
    /// their number to it.
    var boxSize: CGSize = .zero
    var identifier: String

    private var isSuggested: Bool { result.state == .suggested }

    var body: some View {
        if compact {
            compactScore
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
                // Dead centre of the box: the number has to line up with the
                // space the teacher writes in.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The box takes the Pencil's strokes, not taps: nothing here
                // is hit-testable, so handwriting reaches Scribble underneath.
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(compactAccessibilityLabel)
                .accessibilityIdentifier(identifier)
        } else if isSuggested {
            suggestedInk
        } else {
            settledInk
        }
    }

    /// The number printed in the box.
    ///
    /// A one-mark question just says "1"; a bigger one says "1/2" so the
    /// maximum is on the paper. Once the teacher writes a number themselves
    /// the ink is the number — nothing is printed over it.
    private var compactScore: some View {
        Text(compactScoreText)
            .font(.system(size: compactFontSize, weight: .semibold).monospacedDigit())
            .foregroundStyle(compactScoreColor)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            // The score is a label, not a control: taps and strokes pass
            // through to the box underneath.
            .allowsHitTesting(false)
    }

    private var compactScoreText: String {
        if isSuggested { return Format.mark(result.aiMark) }
        if result.state == .rejected && !result.markedByHand { return "–" }
        return Format.mark(result.finalMark)
    }

    private var compactFontSize: CGFloat {
        let height = boxSize.height > 0 ? boxSize.height : 64
        return min(max(height * 0.33, 16), 28)
    }

    private var compactAccessibilityLabel: String {
        if isSuggested {
            return "AI suggests \(QuestionRef.display(result.questionRef)), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))"
        }
        if result.state == .rejected && !result.markedByHand {
            return "Awaiting your mark for \(QuestionRef.display(result.questionRef))"
        }
        return "Confirmed \(QuestionRef.display(result.questionRef)), \(Format.mark(result.finalMark)) of \(Format.mark(result.maxMark))"
    }

    private var compactScoreColor: Color {
        // Red is the AI's proposal; green is the teacher's own score. The
        // box outline uses the same pair, so the two always agree.
        result.markedByNumber ? MAInk.full : MAInk.pen.opacity(0.92)
    }

    private var suggestedInk: some View {
        Text("\(Format.mark(result.aiMark)) / \(Format.mark(result.maxMark))")
            .font(compact ? .maScore(18) : .maScore(27))
            .monospacedDigit()
            // The AI's proposal wears the score's own colour, faint — the
            // ghost weight is what says "not decided yet".
            .foregroundStyle(MAInk.score(result.aiMark, of: result.maxMark).opacity(0.9))
            .rotationEffect(.degrees(compact ? 0 : -2))
            .accessibilityLabel(
                "AI suggests \(QuestionRef.display(result.questionRef)), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))"
            )
            .accessibilityIdentifier(identifier)
    }

    /// One number, the way the paper writes it: just the mark. The maximum
    /// lives in the question, not in the box.
    private func scoreLabel(_ value: Double, _ maxMark: Double) -> String {
        Format.mark(value)
    }

    private var settledInk: some View {
        let confirmed = result.state == .confirmed
        // Declining the AI is not a zero: the question stays open for the
        // teacher's own ink (a written number).
        let awaitingMark = result.state == .rejected && !result.markedByHand
        // The teacher's earlier number and then a different one in the score
        // box. The box wins, but both numbers stay on screen.
        let conflict = result.aiMarkConflict

        return VStack(alignment: compact ? .center : .leading, spacing: 3) {
            Text(awaitingMark
                 ? "–"
                 : compact
                   ? scoreLabel(result.finalMark, result.maxMark)
                   : "\(Format.mark(result.finalMark)) / \(Format.mark(result.maxMark))")
                .font(compact ? .maScore(20) : .maScore(27))
                .lineLimit(1)
                .minimumScaleFactor(compact ? 0.6 : 1)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                // No tick, no cross: the colour of the score says how it went —
                // green at full marks, red with marks, grey at zero.
                .foregroundStyle(
                    awaitingMark
                        ? MAColor.outline
                        : MAInk.score(result.finalMark, of: result.maxMark)
                )
                .opacity(confirmed ? 1 : 0.92)
                .rotationEffect(.degrees(confirmed && !compact ? -2 : 0))

            if let conflict {
                conflictChip(conflict)
                    .opacity(confirmed ? 1 : 0.85)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: compact ? .infinity : nil)
        .padding(compact ? 2 : 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(awaitingMark
            ? "AI suggestion declined for \(QuestionRef.display(result.questionRef)); awaiting your mark"
            : "\(confirmed ? "Confirmed" : "Rejected") \(QuestionRef.display(result.questionRef)), \(Format.mark(result.finalMark)) of \(Format.mark(result.maxMark))"
                + (conflict.map { ", overriding the earlier mark of \(Format.mark($0))" } ?? "")
        )
        .accessibilityIdentifier(identifier)
    }

    /// The mismatch, worn next to the mark: the score box overwrote an
    /// earlier number for this question.
    private func conflictChip(_ aiMark: Double) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .bold))
            Text("AI gave \(Format.mark(aiMark))")
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .strikethrough()
        }
        .foregroundStyle(MAColor.warning)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(MAColor.warningContainer, in: Capsule())
        .overlay {
            Capsule().strokeBorder(MAColor.warning.opacity(0.3), lineWidth: 0.5)
        }
    }
}

extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
