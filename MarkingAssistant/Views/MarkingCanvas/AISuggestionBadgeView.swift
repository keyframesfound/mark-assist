import SwiftUI

/// Ghost ink — the Copilot layer. AI suggestions render as faint violet pen
/// marks directly where the answer ends: a tick or cross plus the score,
/// weightless, no chrome. Tapping the ink opens the decision bubble; ink
/// settles it by hand — each tick drawn nearby earns one mark, a cross
/// zeroes the question, a number written in the question's red score box
/// sets it outright. Confirmed marks dry into the teacher's red pen ink on
/// the paper.
///
/// The same ink is drawn in two places now: on the whole-paper canvas (where
/// it owns its own bubble) and inside a question-feed crop (where a tap asks
/// the screen for a bubble instead — a card is too small to hold one). Both
/// render through `MarkInkView` / `MarkDecisionCard` so they can never drift.
struct AISuggestionBadgeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Bindable var result: QuestionResult
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onStateChange: () -> Void

    /// Normalized y of the crop's top edge. Question-feed cards clip the page
    /// to a band; subtracting this before positioning puts the mark in the
    /// right place inside that band without changing any other math.
    var cropTop: Double = 0
    /// Height of the visible box this mark is drawn into, in points. Zero on
    /// the paper canvas, where the whole page can be seen. Inside a crop the
    /// band is all there is, so a mark sitting near its edge has to be nudged
    /// back in — otherwise the card slices the tick and its score.
    var visibleHeight: CGFloat = 0
    /// When true the badge never expands its own bubble — it reports the tap
    /// so the screen can float the card above the crop.
    var externalDecision: Bool = false
    /// In a crop there is no room beside the answer: the mark is stacked and
    /// parked in the page margin, where the printed text never runs.
    var compact: Bool = false
    /// Which margin the page's marks use for this crop.
    var margin: ScoreBox.Margin = .right
    /// The question's score box, in page fractions. In a compact mark the
    /// badge is placed clear of it instead of sharing its row.
    var scoreBoxRect: CGRect? = nil
    var onRequestDecision: ((CGRect) -> Void)? = nil
    /// Drag-to-reposition, reported as a translation in points. Only wired up
    /// inside crops; the whole-paper canvas leaves marks where OCR put them.
    var onDragMark: ((CGSize) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    /// Distinguishes the same question's mark across a class of cards.
    var identifierSuffix: String = ""

    @State private var isExpanded = false
    @State private var pulseScale: CGFloat = 1
    /// Measured badge width — the mark hangs off the answer's right edge by
    /// its leading edge, so the tick never lands on the student's writing.
    @State private var contentWidth: CGFloat = 0
    /// Measured height, used to stack the mark clear of the score box.
    @State private var contentHeight: CGFloat = 0
    @State private var isDragging = false

    private var isSuggested: Bool { result.state == .suggested }

    var body: some View {
        Group {
            if compact {
                // The whole mark lives inside the score box. It must not take
                // the Pencil's strokes: only the two buttons are hit-testable,
                // so handwriting still reaches Scribble underneath.
                MarkInkView(
                    result: result,
                    showsQuickAccept: true,
                    compact: true,
                    boxSize: boxFrame?.size ?? .zero,
                    identifier: "aiSuggestion-\(result.questionRef)\(identifierSuffix)",
                    onQuickAccept: confirm,
                    onQuickReject: reject
                )
            } else if externalDecision {
                MarkInkView(
                    result: result,
                    showsQuickAccept: true,
                    compact: compact,
                    identifier: "aiSuggestion-\(result.questionRef)\(identifierSuffix)",
                    onTap: requestDecision,
                    onQuickAccept: confirm,
                    onQuickReject: reject
                )
            } else if isSuggested {
                if isExpanded {
                    decisionCard
                } else {
                    MarkInkView(
                        result: result,
                        showsQuickAccept: true,
                        compact: compact,
                        identifier: "aiSuggestion-\(result.questionRef)\(identifierSuffix)",
                        onTap: handleTap,
                        onQuickAccept: confirm,
                        onQuickReject: reject
                    )
                }
            } else if isExpanded {
                decisionCard
            } else {
                MarkInkView(
                    result: result,
                    showsQuickAccept: false,
                    compact: compact,
                    identifier: "aiSuggestion-\(result.questionRef)\(identifierSuffix)",
                    onTap: handleSettledTap
                )
            }
        }
        .fixedSize(horizontal: !compact, vertical: !compact)
        // In a crop (and on the paper) the mark *is* the score box: the score
        // prints inside it and the decision buttons sit along its bottom.
        .frame(width: boxFrame?.width, height: boxFrame?.height)
        .scaleEffect(pulseScale)
        .position(x: boxFrame?.midX ?? x, y: boxFrame?.midY ?? y)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: result.state)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: isExpanded)
    }

    /// A crop asks the screen for the decision card instead of drawing its
    /// own: a band is too thin to hold a popover. The anchor is the tap point
    /// in screen space — no live frame measurement needed.
    private func requestDecision(at point: CGPoint) {
        guard externalDecision, !isDragging else { return }
        MAHaptic.fire(.light)
        onRequestDecision?(CGRect(x: point.x, y: point.y, width: 1, height: 1))
    }

    /// Press, then drag: a long press takes the touch away from the feed's
    /// scroll before any movement is translated, so marks move deliberately
    /// instead of every scroll flick nudging one.
    private var dragGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.18)
            .sequenced(before: DragGesture(minimumDistance: 2))
            .onChanged { value in
                guard onDragMark != nil else { return }
                if case .second(true, let drag?) = value {
                    if !isDragging {
                        isDragging = true
                        MAHaptic.fire(.light)
                    }
                    onDragMark?(drag.translation)
                }
            }
            .onEnded { _ in
                guard onDragMark != nil else { return }
                isDragging = false
                onDragEnded?()
            }
    }

    /// The popup used on the paper itself. The feed renders the same card in
    /// a screen-level overlay via `MarkDecisionCard`.
    private var decisionCard: some View {
        MarkDecisionCard(
            result: result,
            onAccept: confirm,
            onReject: reject,
            onSetRejected: setRejected,
            onSetConfirmed: setConfirmed,
            onDismiss: { collapse(withPulse: false) }
        )
    }

    // MARK: Layout + interaction

    /// Half-width estimate so a mark trailing an answer can't be clipped by
    /// the page edge.
    private var halfWidth: CGFloat {
        if isExpanded { return 130 }
        return contentWidth / 2
    }

    /// The score box, in this view's points. Compact marks are drawn inside
    /// it — the number where the teacher's number will go, the buttons under
    /// it — so nothing has to be parked in the margin beside it.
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
        let half = max(halfWidth, 40)
        if compact, !isExpanded {
            return margin == .right
                ? max(pageWidth - half - 8, half + 4)
                : min(half + 8, pageWidth - half - 4)
        }
        let desired = isExpanded ? anchor : anchor + half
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
        // The card expands upward and downward; inside a crop it only needs
        // enough room to stay tappable.
        let margin: CGFloat = isExpanded && !externalDecision ? 140 : 30
        guard pageHeight > margin * 2 else { return pageHeight / 2 }
        return min(max(raw, margin), pageHeight - margin)
    }

    private func handleTap(at point: CGPoint) {
        guard isSuggested else { return }
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    private func handleSettledTap(at point: CGPoint) {
        MAHaptic.fire(.light)
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    private func confirm() {
        result.finalMark = result.aiMark
        result.teacherFeedback = result.aiFeedback
        result.state = .confirmed
        // Remember what was approved: a later score-box entry that disagrees
        // is a conflict worth showing, not a silent overwrite.
        result.aiApprovedMark = result.aiMark
        result.markedByNumber = false
        MAHaptic.fire(.success)
        collapse(withPulse: true)
        onStateChange()
    }

    private func reject() {
        // Declining the suggestion leaves the mark undecided — the teacher's
        // ink sets it. It must not become an automatic zero.
        result.state = .rejected
        result.aiApprovedMark = nil
        result.markedByNumber = false
        MAHaptic.fire(.warning)
        collapse(withPulse: true)
        onStateChange()
    }

    // MARK: Reversing a settled decision

    /// Flip a confirmed mark to rejected: an explicit zero, not "declined,
    /// awaiting my ink". `markedByHand` is the same flag a drawn cross sets,
    /// so the question keeps behaving like any other settled-by-ink mark
    /// (a later tick or written number can still move it).
    private func setRejected() {
        result.state = .rejected
        result.finalMark = 0
        result.markedByHand = true
        result.aiApprovedMark = nil
        result.markedByNumber = false
        MAHaptic.fire(.warning)
        collapse(withPulse: true)
        onStateChange()
    }

    /// Put a rejected question back on the AI's mark.
    private func setConfirmed() {
        result.state = .confirmed
        result.finalMark = result.aiMark
        result.teacherFeedback = result.aiFeedback
        result.markedByHand = false
        result.aiApprovedMark = result.aiMark
        result.markedByNumber = false
        MAHaptic.fire(.success)
        collapse(withPulse: true)
        onStateChange()
    }

    private func collapse(withPulse pulse: Bool) {
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            isExpanded = false
        }
        guard pulse, !reduceMotion else { return }
        pulseScale = 1.12
        withAnimation(MASpring.resolved(.settle, reduceMotion: reduceMotion)) {
            pulseScale = 1
        }
    }
}

// MARK: - Ink

/// The mark itself: violet ghost ink while the AI's suggestion is undecided,
/// the teacher's red pen once it is settled. No positioning, no bubble — the
/// caller decides where it sits and what a tap means.
struct MarkInkView: View {
    @Bindable var result: QuestionResult
    var showsQuickAccept: Bool = false
    /// Stacked and wordless: the score sits above the two buttons so the
    /// whole mark fits the margin instead of reaching into the answer.
    var compact: Bool = false
    /// The score box this mark is drawn in, in points. Compact marks scale
    /// their number and buttons to it so both stay inside the box.
    var boxSize: CGSize = .zero
    var identifier: String
    var onTap: ((CGPoint) -> Void)? = nil
    var onQuickAccept: (() -> Void)? = nil
    var onQuickReject: (() -> Void)? = nil

    private var isSuggested: Bool { result.state == .suggested }

    /// The quick buttons share the badge's suffix so a UI test can tell one
    /// student's pair from another's on the class-wide feed.
    private func quickIdentifier(_ action: String) -> String {
        identifier.replacingOccurrences(of: "aiSuggestion-", with: "\(action)-")
    }

    var body: some View {
        if compact {
            VStack(spacing: 2) {
                compactScore
                // A written number is the teacher's decision; buttons on top
                // of it could overwrite it by accident.
                if !result.markedByNumber {
                    quickButtons
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
            // Bottom-aligned: the buttons sit in the strip the writing field
            // leaves free, not in the middle of the box.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        } else if isSuggested {
            suggestedInk
        } else {
            settledInk
        }
    }

    /// The number printed in the box, above the decision buttons.
    ///
    /// A one-mark question just says "1"; a bigger one says "1/2" so the
    /// maximum is on the paper. Once the teacher writes a number themselves
    /// the ink is the number — nothing is printed over it.
    @ViewBuilder
    private var compactScore: some View {
        if result.markedByNumber {
            Color.clear.frame(height: 16)
        } else {
            Text(compactScoreText)
                .font(.system(size: compactFontSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(compactScoreColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                // The score is a label, not a control: taps and strokes pass
                // through to the box underneath.
                .allowsHitTesting(false)
        }
    }

    private var compactScoreText: String {
        if isSuggested {
            return result.maxMark > 1
                ? "\(Format.mark(result.aiMark))/\(Format.mark(result.maxMark))"
                : Format.mark(result.aiMark)
        }
        if result.state == .rejected && !result.markedByHand {
            return "–"
        }
        return result.maxMark > 1
            ? "\(Format.mark(result.finalMark))/\(Format.mark(result.maxMark))"
            : Format.mark(result.finalMark)
    }

    /// Buttons and number as large as the box allows — big enough to hit, small
    /// enough that the pair still fits side by side.
    private var compactButtonSide: CGFloat {
        let height = boxSize.height > 0 ? boxSize.height : 64
        let width = boxSize.width > 0 ? boxSize.width : 120
        let byHeight = min(max(height * 0.46, 26), 38)
        let byWidth = max((width - 8) / 2, 20)
        return min(byHeight, byWidth)
    }

    private var compactFontSize: CGFloat {
        let height = boxSize.height > 0 ? boxSize.height : 64
        return min(max(height * 0.33, 16), 28)
    }

    private var compactScoreColor: Color {
        if isSuggested { return MAInk.ai.opacity(0.85) }
        if result.state == .rejected && !result.markedByHand { return MAColor.outline }
        return MAInk.score(result.finalMark, of: result.maxMark)
    }

    private var suggestedInk: some View {
        let score = Text("\(Format.mark(result.aiMark)) / \(Format.mark(result.maxMark))")
            .font(compact ? .maScore(18) : .maScore(27))
            .monospacedDigit()
            // The AI's proposal wears the score's own colour, faint — the
            // ghost weight is what says "not decided yet".
            .foregroundStyle(MAInk.score(result.aiMark, of: result.maxMark).opacity(0.72))
            .rotationEffect(.degrees(compact ? 0 : -2))
            .contentShape(Rectangle())
            // A spatial tap carries the screen point the decision card should
            // hang from, so no badge needs to read its frame while scrolling.
            .simultaneousGesture(
                SpatialTapGesture(coordinateSpace: .global)
                    .onEnded { value in onTap?(value.location) }
            )
            .accessibilityLabel(
                "AI suggests \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark)); tap to review"
            )
            .accessibilityIdentifier(identifier)

        return Group {
            if compact {
                // Inside the box: the AI's number where the teacher's number
                // will go, and the two decision buttons along the bottom.
                VStack(spacing: 2) {
                    Text(scoreLabel(result.aiMark, result.maxMark))
                        .font(.system(size: 18, weight: .semibold).monospacedDigit())
                        .foregroundStyle(MAInk.ai.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    quickButtons
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .global)
                        .onEnded { value in onTap?(value.location) }
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Review \(result.questionRef), AI suggests \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))")
                .accessibilityIdentifier(identifier)
            } else {
                HStack(spacing: 12) {
                    score
                    quickButtons
                }
            }
        }
    }

    @ViewBuilder
    private var quickButtons: some View {
        if showsQuickAccept, let onQuickAccept {
            HStack(spacing: compact ? 6 : 8) {
                // Quick accept on the paper. Rejecting is a considered
                // decision, so it lives in the accept/reject card (where the
                // AI's reasoning is visible too).
                Button(action: onQuickAccept) {
                    Image(systemName: "checkmark")
                        .font(.system(size: compact ? compactButtonSide * 0.42 : 15, weight: .black))
                        .foregroundStyle(MAColor.onPrimary)
                        .frame(
                            width: compact ? compactButtonSide : 36,
                            height: compact ? compactButtonSide : 36
                        )
                        .background(MAInk.pen, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(
                    "Accept \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))"
                )
                .accessibilityIdentifier(quickIdentifier("quickAccept"))

                if let onQuickReject {
                    // The second button is the quick REJECT, not another
                    // accept: one tap drops the suggestion and leaves the
                    // question for the teacher's own ink.
                    Button(action: onQuickReject) {
                        Image(systemName: "xmark")
                            .font(.system(size: compact ? 11 : 14, weight: .bold))
                            .foregroundStyle(MAColor.onErrorContainer)
                            .frame(width: compact ? 30 : 36, height: compact ? 30 : 36)
                            .background(MAColor.errorContainer, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel(
                        "Reject \(result.questionRef), stop the AI's \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))"
                    )
                    .accessibilityIdentifier(quickIdentifier("quickReject"))
                }
            }
        }
    }

    /// One number, written the way the paper writes it: "1" for a one-mark
    /// question, "1/2" when the maximum has to be said.
    private func scoreLabel(_ value: Double, _ maxMark: Double) -> String {
        maxMark > 1
            ? "\(Format.mark(value))/\(Format.mark(maxMark))"
            : Format.mark(value)
    }

    private var settledInk: some View {
        let confirmed = result.state == .confirmed
        // Declining the AI is not a zero: the question stays open for the
        // teacher's own ink (a written number) or the buttons.
        let awaitingMark = result.state == .rejected && !result.markedByHand
        // The teacher accepted the AI's number and then wrote a different one
        // in the score box. The box wins, but both numbers stay on screen.
        let conflict = result.aiMarkConflict

        return Group {
            if compact, result.markedByNumber {
                // The teacher's own number is already ink in the box; printing
                // it again would draw it twice.
                Color.clear
                    .contentShape(Rectangle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(awaitingMark
                         ? "–"
                         : compact
                           ? scoreLabel(result.finalMark, result.maxMark)
                           : "\(Format.mark(result.finalMark)) / \(Format.mark(result.maxMark))")
                        .font(compact ? .maScore(20) : .maScore(27))
                        .lineLimit(1)
                        .minimumScaleFactor(compact ? 0.6 : 1)
                        .monospacedDigit()
                        // No tick, no cross: the colour of the score says how it went —
                        // green at full marks, red with marks, grey at zero.
                        .foregroundStyle(
                            awaitingMark
                                ? MAColor.outline
                                : MAInk.score(result.finalMark, of: result.maxMark)
                        )
                        .opacity(confirmed ? 1 : 0.8)
                        .rotationEffect(.degrees(confirmed && !compact ? -2 : 0))

                    if let conflict {
                        conflictChip(conflict)
                            .opacity(confirmed ? 1 : 0.85)
                    }
                }
            }
        }
        .padding(compact ? 2 : 10)
        .contentShape(Rectangle())
        // A settled mark stays tappable: reopening it offers the opposite
        // decision (confirmed → rejected, rejected → the AI's mark back).
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global)
                .onEnded { value in onTap?(value.location) }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(awaitingMark
            ? "AI suggestion declined for \(result.questionRef); awaiting your mark"
            : "\(confirmed ? "Confirmed" : "Rejected") \(result.questionRef), \(Format.mark(result.finalMark)) of \(Format.mark(result.maxMark))"
                + (conflict.map { ", overriding the approved AI mark of \(Format.mark($0))" } ?? "")
        )
        .accessibilityHint("Tap to change this decision")
        .accessibilityIdentifier(identifier)
    }

    /// The mismatch, worn next to the mark: the score box overwrote a number
    /// the teacher had already accepted from the AI.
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

// MARK: - Decision card

/// The accept/reject popover, shared by the paper canvas and the question
/// feed's overlay host.
struct MarkDecisionCard: View {
    @Bindable var result: QuestionResult
    let onAccept: () -> Void
    let onReject: () -> Void
    let onSetRejected: () -> Void
    let onSetConfirmed: () -> Void
    let onDismiss: () -> Void

    private var isSuggested: Bool { result.state == .suggested }

    var body: some View {
        if isSuggested {
            suggestedCard
        } else {
            settledCard
        }
    }

    private var suggestedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(result.questionRef)
                    .font(.maScore(12))
                    .foregroundStyle(MAColor.onPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MAInk.ai, in: Capsule())

                Spacer(minLength: 4)

                Text("\(Format.mark(result.aiMark)) / \(Format.mark(result.maxMark))")
                    .font(.maScore(15))
                    .foregroundStyle(MAInk.ai)
                    .monospacedDigit()

                dismissButton(identifier: "closeDecision-\(result.questionRef)")
            }

            Text(result.aiFeedback)
                .font(.maBodySM)
                .foregroundStyle(MAColor.onSurface)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button(action: onAccept) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .black))
                        Text("Accept")
                            .font(.maLabelMD)
                    }
                    .foregroundStyle(MAColor.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(MAInk.pen, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
                    .shadow(color: MAInk.pen.opacity(0.25), radius: 5, x: 0, y: 2)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Accept \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))")
                .accessibilityIdentifier("acceptDecision-\(result.questionRef)")

                Button(action: onReject) {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .black))
                        Text("Reject")
                            .font(.maLabelMD)
                    }
                    .foregroundStyle(MAColor.onSurface)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(MAColor.surfaceContainer, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Reject \(result.questionRef)")
                .accessibilityIdentifier("rejectDecision-\(result.questionRef)")
            }
        }
        .padding(14)
        .frame(width: 240, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous)
                .strokeBorder(MAInk.ai.opacity(0.4), lineWidth: 1)
        }
        .shadow(color: MAShadow.tint.opacity(0.18), radius: 16, x: 0, y: 6)
    }

    private var settledCard: some View {
        let confirmed = result.state == .confirmed
        let feedback = result.teacherFeedback.isEmpty ? result.aiFeedback : result.teacherFeedback
        return VStack(alignment: .leading, spacing: 10) {            HStack(spacing: 6) {
                Text(result.questionRef)
                    .font(.maScore(12))
                    .foregroundStyle(MAColor.onPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(confirmed ? MAInk.pen : MAColor.outline, in: Capsule())

                Spacer(minLength: 4)

                Text("\(Format.mark(result.finalMark)) / \(Format.mark(result.maxMark))")
                    .font(.maScore(15))
                    .foregroundStyle(
                        confirmed
                            ? MAInk.score(result.finalMark, of: result.maxMark)
                            : MAColor.outline
                    )
                    .monospacedDigit()

                dismissButton(identifier: "closeSettled-\(result.questionRef)")
            }

            if !feedback.isEmpty {
                Text(feedback)
                    .font(.maBodySM)
                    .foregroundStyle(MAColor.onSurface)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let conflict = result.aiMarkConflict {
                conflictNotice(conflict)
            }

            if confirmed {
                Button(action: onSetRejected) {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .black))
                        Text("Set to Rejected")
                            .font(.maLabelMD)
                    }
                    .foregroundStyle(MAColor.onSurface)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(MAColor.surfaceContainer, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Set to Rejected \(result.questionRef)")
                .accessibilityIdentifier("rejectSettled-\(result.questionRef)")
            } else {
                Button(action: onSetConfirmed) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .black))
                        Text("Accept \(Format.mark(result.aiMark))")
                            .font(.maLabelMD)
                    }
                    .foregroundStyle(MAColor.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(MAInk.pen, in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
                    .shadow(color: MAInk.pen.opacity(0.25), radius: 5, x: 0, y: 2)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Set to Confirmed \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))")
                .accessibilityIdentifier("acceptSettled-\(result.questionRef)")
            }
        }
        .padding(14)
        .frame(width: 240, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.xl, style: .continuous)
                .strokeBorder((confirmed ? MAInk.pen : MAColor.outline).opacity(0.35), lineWidth: 1)
        }
        .shadow(color: MAShadow.tint.opacity(0.18), radius: 16, x: 0, y: 6)
    }

    /// A score-box entry replaced an AI mark the teacher had already
    /// approved. Both numbers are named, and the AI's is one tap away if the
    /// override was a slip.
    private func conflictNotice(_ aiMark: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mark conflict")
                        .font(.maLabelSM.weight(.semibold))
                    Text("Your score box says \(Format.mark(result.finalMark)); you approved the AI's \(Format.mark(aiMark)).")
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(MAColor.warning)

            Button(action: onSetConfirmed) {
                Text("Use the AI's \(Format.mark(aiMark))")
                    .font(.maLabelSM.weight(.semibold))
                    .foregroundStyle(MAColor.warning)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(MAColor.warningContainer, in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Restore the AI's mark of \(Format.mark(aiMark)) for \(result.questionRef)")
            .accessibilityIdentifier("restoreAI-\(result.questionRef)")
        }
        .padding(9)
        .background(MAColor.warningContainer.opacity(0.55), in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
    }

    /// The card's own ✕ — closes the popup without deciding anything. Both
    /// cards need one: tapping the mark again is a hidden way out, and the
    /// teacher shouldn't have to guess it.
    private func dismissButton(identifier: String) -> some View {        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(MAColor.onSurfaceVariant)
                .frame(width: 22, height: 22)
                .background(MAColor.surfaceContainer, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close \(result.questionRef) card")
        .accessibilityIdentifier(identifier)
    }
}

/// Quick editor for a mark: adjust score and feedback, then confirm.
/// (Retained for the rubric review surface; the paper itself is
/// accept/decline only.)
struct BadgeEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var result: QuestionResult
    let onStateChange: () -> Void

    @State private var markText: String = ""
    @State private var feedback: String = ""

    var body: some View {
        Form {
            Section {
                TextField("Mark", text: $markText)
                    .keyboardType(.decimalPad)
                    .font(.title3.weight(.semibold).monospacedDigit())
                Text("of \(Format.mark(result.maxMark))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Final Mark")
            }
            Section {
                TextField("Feedback", text: $feedback, axis: .vertical)
                    .lineLimit(2...5)
            } header: {
                Text("Teacher Feedback")
            }
            Section {
                Button("Confirm Mark") {
                    result.finalMark = Double(markText) ?? result.finalMark
                    result.state = .confirmed
                    MAHaptic.fire(.success)
                    onStateChange()
                    dismiss()
                }
                .fontWeight(.semibold)
                Button("Reject Question", role: .destructive) {
                    result.finalMark = 0
                    result.state = .rejected
                    MAHaptic.fire(.warning)
                    onStateChange()
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            markText = Format.mark(result.finalMark == 0 ? result.aiMark : result.finalMark)
            feedback = result.teacherFeedback.isEmpty ? result.aiFeedback : result.teacherFeedback
        }
    }
}

extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

/// Carries the laid-out badge width up so the mark can be pinned by its
/// leading edge to the end of the answer line.
private struct BadgeHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct BadgeWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
