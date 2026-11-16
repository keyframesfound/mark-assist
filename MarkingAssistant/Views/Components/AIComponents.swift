import SwiftUI

// MARK: - Shimmer (shadcn streaming-text pattern: a gradient sweep across the label)

struct ShimmerModifier: ViewModifier {
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.7), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.5)
                    .offset(x: phase * geo.size.width * 1.5)
                }
                .allowsHitTesting(false)
            }
            .clipped()
            .onAppear {
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}

extension View {
    /// shadcn-style shimmer sweep, used on "AI is working" labels.
    func aiShimmer() -> some View {
        modifier(ShimmerModifier())
    }
}

// MARK: - Loader (shadcn ai-elements Loader: staggered bouncing dots / pulsing sparkle)

/// Animated AI loader. `.dots` = three staggered bouncing dots; `.sparkle` =
/// pulsing sparkles. Pair with `.aiShimmer()` on the message for the full
/// shadcn "thinking" treatment.
struct AILoaderView: View {
    enum Style {
        case dots
        case sparkle
    }

    var style: Style = .dots
    var tint: Color = MAInk.ai

    @State private var animating = false

    var body: some View {
        switch style {
        case .dots:
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(tint)
                        .frame(width: 6, height: 6)
                        .scaleEffect(animating ? 1 : 0.55)
                        .opacity(animating ? 1 : 0.45)
                        .animation(
                            .easeInOut(duration: 0.45)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.15),
                            value: animating
                        )
                }
            }
            .onAppear { animating = true }

        case .sparkle:
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .scaleEffect(animating ? 1.12 : 0.85)
                .opacity(animating ? 1 : 0.5)
                .animation(
                    .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                    value: animating
                )
                .onAppear { animating = true }
        }
    }
}

/// "AI is working" row: soft navy container card with a pulsing sparkle and
/// shimmering message.
struct AIThinkingRow: View {
    let message: String
    var tint: Color = MAInk.ai

    var body: some View {
        HStack(spacing: 10) {
            AILoaderView(style: .sparkle, tint: tint)
            Text(message)
                .font(.maBodyMD)
                .foregroundStyle(tint)
                .aiShimmer()
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MARadius.lg, style: .continuous)
                .strokeBorder(tint.opacity(0.2), lineWidth: 0.5)
        }
    }
}

// MARK: - Progress (shadcn indeterminate sliding bar + determinate fill)

/// Indeterminate: a 40%-width capsule slides across the track.
/// Determinate: an animated fill for fractions like "Marking 3 of 8".
struct AIProgressBar: View {
    var fraction: Double? // nil → indeterminate

    var height: CGFloat = 6
    var tint: Color = MAInk.ai
    @State private var slide: CGFloat = -0.45
    @State private var appeared = false

    var body: some View {
        GeometryReader { geo in
            let track = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.15))
                if let fraction {
                    Capsule()
                        .fill(tint)
                        .frame(width: max(6, track * CGFloat(min(max(fraction, 0), 1))))
                        .animation(MASpring.resolved(.default, reduceMotion: false), value: fraction)
                } else {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.4), tint, tint.opacity(0.4)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: track * 0.4)
                        .offset(x: slide * track)
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: false)) {
                                slide = 2.5
                            }
                        }
                }
            }
        }
        .frame(height: height)
    }
}
