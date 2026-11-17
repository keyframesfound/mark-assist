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
    /// Points kept clear on the page's trailing edge, where the question's
    /// score box lives. The mark slides left instead of floating over the one
    /// place the teacher is meant to write.
    var reservedTrailingWidth: CGFloat = 0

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
    @State private var isDragging = false

    private var isSuggested: Bool { result.state == .suggested }

    var body: some View {
        Group {
            if externalDecision {
                MarkInkView(
                    result: result,
                    showsQuickAccept: true,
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
                    identifier: "aiSuggestion-\(result.questionRef)\(identifierSuffix)",
                    onTap: handleSettledTap
                )
            }
        }
        .fixedSize()
        .background {
            // Width only. Reading the frame in the global space on every
            // scroll made every badge update every frame, which is what made
            // the feed drag; the decision overlay now uses the tap location.
            GeometryReader { proxy in
                Color.clear
                    .preference(key: BadgeWidthKey.self, value: proxy.size.width)
            }
        }
        .onPreferenceChange(BadgeWidthKey.self) { contentWidth = $0 }
        .contentShape(Rectangle())
        .simultaneousGesture(dragGesture)
        .scaleEffect(pulseScale)
        .position(x: x, y: y)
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

    /// Leading-edge anchoring: the badge grows to the right of the answer so
    /// the tick starts just past the last line instead of over the text.
    private var x: CGFloat {
        let anchor = CGFloat(result.anchorX) * pageWidth
        let half = max(halfWidth, 40)
        let desired = isExpanded ? anchor : anchor + half
        guard pageWidth > half * 2 else { return pageWidth / 2 }
        let limit = max(pageWidth - half - 8 - reservedTrailingWidth, half + 8)
        return min(max(desired, half + 8), limit)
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
        result.markedByNumber = false
        MAHaptic.fire(.success)
        collapse(withPulse: true)
        onStateChange()
    }

    private func reject() {
        // Declining the suggestion leaves the mark undecided — the teacher's
        // ink sets it. It must not become an automatic zero.
        result.state = .rejected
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
        if isSuggested {
            suggestedInk
        } else {
            settledInk
        }
    }

    private var suggestedInk: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                VerdictGlyph(kind: result.aiMark > 0.001 ? .tick : .cross)
                    .frame(width: 30, height: 24)
                Text("\(Format.mark(result.aiMark)) / \(Format.mark(result.maxMark))")
                    .font(.maScore(20).monospacedDigit())
            }
            .foregroundStyle(MAInk.ai.opacity(0.72))
            .rotationEffect(.degrees(-2))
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

            if showsQuickAccept, let onQuickAccept {
                // Quick accept on the paper. Rejecting is a considered
                // decision, so it lives in the accept/reject card (where the
                // AI's reasoning is visible too).
                Button(action: onQuickAccept) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .black))
                        .foregroundStyle(MAColor.onPrimary)
                        .frame(width: 36, height: 36)
                        .background(MAInk.pen, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(
                    "Accept \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))"
                )
                .accessibilityIdentifier(quickIdentifier("quickAccept"))
                .padding(.leading, 2)

                if let onQuickReject {
                    // The second button is the quick REJECT, not another
                    // accept: one tap drops the suggestion and leaves the
                    // question for the teacher's own ink.
                    Button(action: onQuickReject) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(MAColor.onErrorContainer)
                            .frame(width: 36, height: 36)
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

    private var settledInk: some View {
        let confirmed = result.state == .confirmed
        // Declining the AI is not a zero: the question stays open for the
        // teacher's own ink (a written number, ticks, or a cross).
        let awaitingMark = result.state == .rejected && !result.markedByHand
        return HStack(spacing: 7) {
            if awaitingMark {
                Image(systemName: "minus")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 30, height: 24)
            } else {
                VerdictGlyph(kind: confirmed ? .tick : .cross)
                    .frame(width: 30, height: 24)
            }
            Text(awaitingMark
                 ? "– / \(Format.mark(result.maxMark))"
                 : "\(Format.mark(result.finalMark)) / \(Format.mark(result.maxMark))")
                .font(.maScore(20).monospacedDigit())
        }
        .foregroundStyle(confirmed ? MAInk.pen : MAColor.outline)
        .opacity(confirmed ? 0.95 : 0.8)
        .rotationEffect(.degrees(confirmed ? -2 : 0))
        .padding(10)
        .contentShape(Rectangle())
        // A settled mark stays tappable: reopening it offers the opposite
        // decision (confirmed → rejected, rejected → the AI's mark back).
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: .global)
                .onEnded { value in onTap?(value.location) }
        )
        .accessibilityLabel(
            awaitingMark
                ? "AI suggestion declined for \(result.questionRef); awaiting your mark"
                : "\(confirmed ? "Confirmed" : "Rejected") \(result.questionRef), \(Format.mark(result.finalMark)) of \(Format.mark(result.maxMark))"
        )
        .accessibilityHint("Tap to change this decision")
        .accessibilityIdentifier(identifier)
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(result.questionRef)
                    .font(.maScore(12))
                    .foregroundStyle(MAColor.onPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(confirmed ? MAInk.pen : MAColor.outline, in: Capsule())

                Spacer(minLength: 4)

                Text("\(Format.mark(result.finalMark)) / \(Format.mark(result.maxMark))")
                    .font(.maScore(15))
                    .foregroundStyle(confirmed ? MAInk.pen : MAColor.outline)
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

    /// The card's own ✕ — closes the popup without deciding anything. Both
    /// cards need one: tapping the mark again is a hidden way out, and the
    /// teacher shouldn't have to guess it.
    private func dismissButton(identifier: String) -> some View {
        Button(action: onDismiss) {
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

/// A hand-drawn tick or cross — pen strokes, not SF Symbols, so the marks
/// read as ink on paper rather than UI chrome.
struct VerdictGlyph: View {
    enum Kind { case tick, cross }
    let kind: Kind

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                switch kind {
                case .tick:
                    path.move(to: CGPoint(x: w * 0.06, y: h * 0.58))
                    path.addLine(to: CGPoint(x: w * 0.36, y: h * 0.94))
                    path.addLine(to: CGPoint(x: w * 0.96, y: h * 0.05))
                case .cross:
                    path.move(to: CGPoint(x: w * 0.08, y: h * 0.08))
                    path.addLine(to: CGPoint(x: w * 0.92, y: h * 0.92))
                    path.move(to: CGPoint(x: w * 0.92, y: h * 0.08))
                    path.addLine(to: CGPoint(x: w * 0.08, y: h * 0.92))
                }
            }
            .stroke(style: StrokeStyle(lineWidth: 3.6, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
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
private struct BadgeWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
