import SwiftUI

/// Ghost ink — the Copilot layer. AI suggestions render as faint violet pen
/// marks directly where the answer ends: a tick or cross plus the score,
/// weightless, no chrome. Tapping the ink opens the decision bubble; ink
/// settles it by hand — each tick drawn nearby earns one mark, a cross
/// zeroes the question, a written number sets it outright. Confirmed marks
/// dry into the teacher's red pen ink on the paper.
struct AISuggestionBadgeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Bindable var result: QuestionResult
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let onStateChange: () -> Void

    @State private var isExpanded = false
    @State private var pulseScale: CGFloat = 1
    /// Measured badge width — the mark hangs off the answer's right edge by
    /// its leading edge, so the tick never lands on the student's writing.
    @State private var contentWidth: CGFloat = 0

    private var isSuggested: Bool { result.state == .suggested }

    var body: some View {
        Group {
            if isSuggested {
                if isExpanded {
                    decisionBubble
                } else {
                    ghostInk
                }
            } else if isExpanded {
                settledBubble
            } else {
                settledInk
            }
        }
        .fixedSize()
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: BadgeWidthKey.self, value: proxy.size.width)
            }
        }
        .onPreferenceChange(BadgeWidthKey.self) { contentWidth = $0 }
        .scaleEffect(pulseScale)
        .position(x: x, y: y)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: result.state)
        .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: isExpanded)
    }

    // MARK: Suggested — bare violet ghost ink with a quick-accept chip

    private var ghostInk: some View {
        HStack(spacing: 12) {
            // Bare pen text — the verdict itself, no chrome behind it.
            HStack(spacing: 7) {
                VerdictGlyph(kind: ghostKind)
                    .frame(width: 30, height: 24)
                Text("\(Format.mark(result.aiMark)) / \(Format.mark(result.maxMark))")
                    .font(.maScore(20).monospacedDigit())
            }
            .foregroundStyle(MAInk.ai.opacity(0.72))
            .rotationEffect(.degrees(-2))
            .contentShape(Rectangle())
            .onTapGesture { handleTap() }
            .accessibilityLabel(
                "AI suggests \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark)); tap to review"
            )
            .accessibilityIdentifier("aiSuggestion-\(result.questionRef)")

            // Quick accept on the paper. Rejecting is a considered decision,
            // so it lives in the accept/reject card that opens when the mark
            // itself is tapped (where the AI's reasoning is visible too).
            chipButton(icon: "checkmark", foreground: MAColor.onPrimary, background: MAInk.pen,
                       label: "Accept \(result.questionRef), \(Format.mark(result.aiMark)) of \(Format.mark(result.maxMark))") {
                confirm()
            }
        }
    }

    private func chipButton(
        icon: String,
        foreground: Color,
        background: Color,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .black))
                .foregroundStyle(foreground)
                .frame(width: 36, height: 36)
                .background(background, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
    }

    /// Full marks read as a tick, zero as a cross, partial as a tick with the
    /// fraction — the AI's verdict is visible at a glance, no tap needed.
    private var ghostKind: VerdictGlyph.Kind {
        result.aiMark > 0.001 ? .tick : .cross
    }

    /// Expanded: the decision card — Goodnotes-style popover with the
    /// question ref, feedback, score, and accept/reject actions.
    private var decisionBubble: some View {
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
                Button {
                    confirm()
                } label: {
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

                Button {
                    reject()
                } label: {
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

    // MARK: Settled — the teacher's pen on paper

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
        .onTapGesture { handleSettledTap() }
        .accessibilityLabel(
            awaitingMark
                ? "AI suggestion declined for \(result.questionRef); awaiting your mark"
                : "\(confirmed ? "Confirmed" : "Rejected") \(result.questionRef), \(Format.mark(result.finalMark)) of \(Format.mark(result.maxMark))"
        )
        .accessibilityHint("Tap to change this decision")
        .accessibilityIdentifier("aiSuggestion-\(result.questionRef)")
    }

    /// Reopened decision card for an already-settled question. Shown when the
    /// teacher taps a confirmed or rejected mark — the paper is the source of
    /// truth, so a decision must always be reversible.
    private var settledBubble: some View {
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
                Button {
                    setRejected()
                } label: {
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
                Button {
                    setConfirmed()
                } label: {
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

    // MARK: Layout + interaction

    /// The card's own ✕ — closes the popup without deciding anything. Both
    /// cards need one: tapping the mark again is a hidden way out, and the
    /// teacher shouldn't have to guess it.
    private func dismissButton(identifier: String) -> some View {
        Button {
            MAHaptic.fire(.light)
            collapse(withPulse: false)
        } label: {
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
        return min(max(desired, half + 4), pageWidth - half - 4)
    }

    private var y: CGFloat {
        let raw = CGFloat(result.anchorY) * pageHeight
        let margin: CGFloat = isExpanded ? 140 : 30
        guard pageHeight > margin * 2 else { return pageHeight / 2 }
        return min(max(raw, margin), pageHeight - margin)
    }

    private func handleTap() {
        guard isSuggested else { return }
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    private func handleSettledTap() {
        MAHaptic.fire(.light)
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    private func confirm() {
        result.finalMark = result.aiMark
        result.teacherFeedback = result.aiFeedback
        result.state = .confirmed
        MAHaptic.fire(.success)
        collapse(withPulse: true)
        onStateChange()
    }

    private func reject() {
        // Declining the suggestion leaves the mark undecided — the teacher's
        // ink sets it. It must not become an automatic zero.
        result.state = .rejected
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
