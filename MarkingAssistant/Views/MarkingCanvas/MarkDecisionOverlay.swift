import SwiftUI

/// The accept/reject card, floated above the question feed instead of inside
/// the answer card it belongs to.
///
/// A crop is a thin strip: a 240-pt popover drawn inside it would be clipped
/// by the band and would push the neighbouring answers around. Hosting it at
/// the workspace level keeps the card whole wherever the mark sits, and lets
/// the feed's cards stay compact.
struct MarkDecisionOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var result: QuestionResult
    /// The badge's frame in screen space.
    let anchor: CGRect
    let onClose: () -> Void
    let onStateChange: () -> Void

    @State private var cardSize = CGSize(width: 240, height: 230)

    var body: some View {
        GeometryReader { geo in
            let local = CGRect(
                x: anchor.minX - geo.frame(in: .global).minX,
                y: anchor.minY - geo.frame(in: .global).minY,
                width: anchor.width,
                height: anchor.height
            )
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.07)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .accessibilityIdentifier("decisionScrim")

                MarkDecisionCard(
                    result: result,
                    onAccept: accept,
                    onReject: reject,
                    onSetRejected: setRejected,
                    onSetConfirmed: setConfirmed,
                    onDismiss: close
                )
                .fixedSize()
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { cardSize = proxy.size }
                            .onChange(of: proxy.size) { _, size in cardSize = size }
                    }
                }
                .offset(x: origin(for: local, in: geo.size).x,
                        y: origin(for: local, in: geo.size).y)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .scale(scale: 0.94, anchor: .top).combined(with: .opacity)
                )
            }
        }
        .ignoresSafeArea()
    }

    /// Below the mark when there is room, otherwise above it — either way the
    /// card stays fully on screen.
    private func origin(for local: CGRect, in size: CGSize) -> CGPoint {
        let margin: CGFloat = 12
        let x = min(
            max(local.midX - cardSize.width / 2, margin),
            max(size.width - cardSize.width - margin, margin)
        )
        let below = local.maxY + 10
        let fitsBelow = below + cardSize.height <= size.height - margin
        let y = fitsBelow
            ? below
            : max(local.minY - cardSize.height - 10, margin)
        return CGPoint(x: x, y: y)
    }

    // MARK: Decisions

    private func accept() {
        result.finalMark = result.aiMark
        result.teacherFeedback = result.aiFeedback
        result.state = .confirmed
        // The accepted number is kept — a score written later that disagrees
        // is shown as a conflict instead of quietly replacing the AI's mark.
        result.aiApprovedMark = result.aiMark
        MAHaptic.fire(.success)
        finish()
    }

    private func reject() {
        // Declined, not zeroed: the question stays open for the teacher's ink.
        result.state = .rejected
        result.aiApprovedMark = nil
        MAHaptic.fire(.warning)
        finish()
    }

    private func setRejected() {
        result.state = .rejected
        result.finalMark = 0
        result.markedByHand = true
        result.aiApprovedMark = nil
        MAHaptic.fire(.warning)
        finish()
    }

    private func setConfirmed() {
        result.state = .confirmed
        result.finalMark = result.aiMark
        result.teacherFeedback = result.aiFeedback
        result.markedByHand = false
        result.aiApprovedMark = result.aiMark
        MAHaptic.fire(.success)
        finish()
    }

    private func finish() {
        onStateChange()
        close()
    }

    private func close() {
        withAnimation(MASpring.resolved(.snap, reduceMotion: reduceMotion)) {
            onClose()
        }
    }
}
