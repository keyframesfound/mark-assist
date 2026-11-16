import SwiftUI

/// Status pill from the guidelines' queue cards: a dot plus text on a soft
/// container fill, so status never relies on color alone. Each stage maps to
/// a palette pair (foreground / container background).
struct StatusChip: View {
    let status: SubmissionStatus

    private var title: String {
        switch status {
        case .queued: "Queued"
        case .marking: "Marking"
        case .needsReview: "Needs Review"
        case .reviewed: "Reviewed"
        case .exported: "Exported"
        case .failed: "Failed"
        }
    }

    private var fg: Color {
        switch status {
        case .queued: MAColor.onSurfaceVariant
        case .marking: MAColor.onSecondaryFixed
        case .needsReview: MAColor.onTertiaryFixedVariant
        case .reviewed: MAColor.primary
        case .exported: MAColor.surfaceTint
        case .failed: MAColor.onErrorContainer
        }
    }

    private var bg: Color {
        switch status {
        case .queued: MAColor.surfaceContainer
        case .marking: MAColor.secondaryFixed
        case .needsReview: MAColor.tertiaryFixed
        case .reviewed: MAColor.secondaryContainer
        case .exported: MAColor.surfaceHigh
        case .failed: MAColor.errorContainer
        }
    }

    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(fg)
                .frame(width: 6, height: 6)
                .opacity(status == .marking ? (pulsing ? 1 : 0.3) : 1)
                .animation(
                    status == .marking
                        ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true)
                        : nil,
                    value: pulsing
                )
            Text(title)
                .font(.maLabelSM)
                .fixedSize()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .foregroundStyle(fg)
        .background(bg, in: Capsule())
        .onAppear { pulsing = true }
        .onChange(of: status) { _, newValue in
            pulsing = newValue == .marking
        }
    }
}
