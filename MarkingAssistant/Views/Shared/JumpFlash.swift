import SwiftUI

/// The ring that pulses around a mark when the sidebar jumps to it.
///
/// Scrolling alone tells the teacher *where* they landed only if they were
/// watching the scroll; the flash says "this one". The same component is used
/// by the question feed's cards and by the marks on a whole-paper page, so a
/// sidebar tap feels identical in both.
struct MarkFlashRing: View {
    /// Bump this to fire the flash. A counter (not a Bool) so the same mark
    /// can be jumped to twice and still flash twice.
    var token: Int
    var diameter: CGFloat = 88

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 0.55
    @State private var opacity: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(MAColor.primary.opacity(0.22), lineWidth: 12)
                .blur(radius: 4)
            Circle()
                .strokeBorder(MAColor.primary, lineWidth: 3)
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(scale)
        .opacity(opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: token) { _, _ in fire() }
    }

    private func fire() {
        guard !reduceMotion else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            scale = 0.55
            opacity = 1
        }
        // Animating in the same update as the instant values would start from
        // the wrong place; one runloop later the start state is committed.
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.75)) {
                scale = 1.15
                opacity = 0
            }
        }
    }
}

/// A card border that flashes once when a jump lands on it — the card-level
/// equivalent of `MarkFlashRing`.
struct CardFlashModifier: ViewModifier {
    var token: Int
    var cornerRadius: CGFloat = MARadius.xl

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opacity: Double = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(MAColor.primary, lineWidth: 3)
                    .opacity(opacity)
                    .allowsHitTesting(false)
            }
            .onChange(of: token) { _, _ in fire() }
    }

    private func fire() {
        guard !reduceMotion else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { opacity = 1 }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.85)) { opacity = 0 }
        }
    }
}

extension View {
    func cardFlash(token: Int, cornerRadius: CGFloat = MARadius.xl) -> some View {
        modifier(CardFlashModifier(token: token, cornerRadius: cornerRadius))
    }
}
