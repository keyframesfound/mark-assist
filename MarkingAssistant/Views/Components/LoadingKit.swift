import SwiftUI

// MARK: - Loading states
//
// The app's waiting vocabulary, drawn from the same marks as the icon: a tick,
// a rule, a margin. Three rules govern every state here.
//
//   1. Nothing circular. A spinner is a second glyph competing with the tick,
//      and rotating the tick destroys the one thing that makes it legible.
//   2. Show late, not early. Under ~350 ms the honest answer is nothing at all;
//      a skeleton that flashes is worse than a quiet beat. Use `loadingGate()`.
//   3. Never fake progress. Where the work is unmeasurable the motion stays
//      indeterminate — no percentage, no bar that parks at 90%.
//
// Every component honours `accessibilityReduceMotion`: motion becomes a static
// terminal state rather than disappearing.

// MARK: - Timing

enum MALoading {
    /// Wait this long before showing anything at all.
    static let showDelay: Duration = .milliseconds(350)
    /// Shared easing for drawn strokes — fast out of the gate, soft landing.
    static let stroke = Animation.timingCurve(0.2, 0.75, 0.2, 1, duration: 0.4)
}

// MARK: - The tick, as geometry
//
// Same three points as the app icon (286,536 → 444,694 → 742,350 in a 1024
// box), expressed as fractions so one shape serves every size.

struct TickStrikeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.2793, y: rect.minY + rect.height * 0.5234))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.4336, y: rect.minY + rect.height * 0.6777))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.7246, y: rect.minY + rect.height * 0.3418))
        return path
    }
}

/// The mark drawing itself — the one place a logo animation is allowed, because
/// the stroke order is the same one a hand would use. Trim, never fade.
struct TickStrike: View {
    var size: CGFloat = 88
    var color: Color = MAColor.primary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    var body: some View {
        TickStrikeShape()
            .trim(from: 0, to: drawn ? 1 : 0)
            .stroke(color, style: StrokeStyle(lineWidth: size * 0.109, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .animation(reduceMotion ? nil : MALoading.stroke, value: drawn)
            .onAppear { drawn = true }
            .accessibilityHidden(true)
    }
}

// MARK: - Ruled page
//
// Rows that draw themselves in as ruled lines on paper: a rule extending, not a
// shimmer sweeping. Reads as "a page being set up" instead of "data missing".

struct RuledPageSkeleton: View {
    var rows: Int = 5
    var label: String = "Loading"
    var barColor: Color = MAColor.surfaceHigh
    var ruleColor: Color = MAColor.paperSeam

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    /// Fixed widths so the skeleton never looks like it is guessing at content.
    private let widths: [CGFloat] = [0.64, 0.52, 0.70, 0.46, 0.60, 0.56]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    bar(width: widths[index % widths.count], height: 8)
                    bar(width: widths[index % widths.count] * 0.56, height: 6)
                        .opacity(0.7)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(ruleColor)
                        .frame(height: 1)
                        .scaleEffect(x: revealed ? 1 : 0, anchor: .leading)
                }
                .opacity(revealed ? 1 : 0)
                .animation(rowAnimation(index), value: revealed)
            }
        }
        .onAppear {
            guard !reduceMotion else { revealed = true; return }
            revealed = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("loadingSkeleton")
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        GeometryReader { geo in
            Capsule()
                .fill(barColor)
                .frame(width: geo.size.width * width, height: height)
        }
        .frame(height: height)
    }

    private func rowAnimation(_ index: Int) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.5).delay(Double(index) * 0.06)
    }
}

/// The horizontal reading of the same idea: one rule with a segment travelling
/// along it. Replaces a linear `ProgressView` wherever the work is real but
/// unmeasurable — import, sync, rubric extraction.
struct RuleSweep: View {
    var color: Color = MAColor.primary
    var trackColor: Color = MAColor.hairline
    var thickness: CGFloat = 2
    /// Length of the travelling segment as a fraction of the track.
    var segment: CGFloat = 0.32

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var running = false

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let segWidth = max(28, width * segment)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: thickness)
                if reduceMotion {
                    Capsule()
                        .fill(color.opacity(0.5))
                        .frame(width: segWidth, height: thickness)
                        .offset(x: (width - segWidth) / 2)
                } else {
                    Capsule()
                        .fill(color)
                        .frame(width: segWidth, height: thickness)
                        .offset(x: running ? width : -segWidth)
                        .animation(
                            .timingCurve(0.45, 0.05, 0.55, 0.95, duration: 1.5)
                                .repeatForever(autoreverses: false),
                            value: running
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The segment starts and ends fully outside the track; without
            // this the dash paints onto the page beside the engine card.
            .clipped()
        }
        .frame(height: max(thickness, 4))
        .onAppear { running = true }
        .accessibilityHidden(true)
    }
}

// MARK: - Ink settle
//
// Three dots that scale and settle rather than bounce. Bouncing reads playful;
// settling reads careful — which is the tone of a marking tool.

struct InkSettleDots: View {
    var color: Color = MAColor.primary
    var size: CGFloat = 7
    var spacing: CGFloat = 5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .opacity(reduceMotion ? 0.8 : (settled ? 1 : 0.3))
                    .scaleEffect(reduceMotion ? 1 : (settled ? 1 : 0.72))
                    .animation(dotAnimation(index), value: settled)
            }
        }
        .onAppear { settled = true }
        .accessibilityHidden(true)
    }

    private func dotAnimation(_ index: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        return .easeInOut(duration: 0.65)
            .repeatForever(autoreverses: true)
            .delay(Double(index) * 0.17)
    }
}

extension View {
    /// Hold the view invisible for `delay`, so a fast path never flashes a
    /// skeleton. Pair with real load state; this only gates the visual.
    func loadingGate(delay: Duration = MALoading.showDelay) -> some View {
        modifier(LoadingGate(delay: delay))
    }
}

private struct LoadingGate: ViewModifier {
    let delay: Duration
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            // Invisible is not the same as absent: a skeleton must not be
            // announced while it is still being held back.
            .accessibilityHidden(!visible)
            .animation(.easeOut(duration: 0.16), value: visible)
            .task {
                try? await Task.sleep(for: delay)
                // A recycled row cancels this task; flipping the flag anyway
                // would make it reappear with no hold — the exact flash the
                // gate exists to prevent.
                guard !Task.isCancelled else { return }
                visible = true
            }
    }
}

// MARK: - Launch plate
//
// Cold start is the only place the mark appears, and it is *made* while you
// wait rather than faded in: the stroke order is the one a hand would use, so
// the wait reads as craft instead of branding. Sits over the library until the
// first store read finishes, with a floor so the tick is never cut mid-stroke.

struct LaunchPlate: View {
    var body: some View {
        ZStack {
            MAColor.surface.ignoresSafeArea()
            VStack(spacing: MASpace.xl) {
                // Sized for the room it has, not for the icon grid: on a 13"
                // iPad this is about a fifth of the screen width, which is
                // where a launch mark stops reading as a sticker.
                TickStrike(size: 220, color: MAColor.primary)
                Text("Mark Assist")
                    .font(Font(UIFont.maCustom("Manrope-SemiBold", size: 17, fallbackWeight: .semibold)))
                    .tracking(6)
                    .textCase(.uppercase)
                    .foregroundStyle(MAColor.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mark Assist is starting")
        .accessibilityIdentifier("launchPlate")
    }
}
