import SwiftUI

/// A calm Goodnotes-style empty state: tilted document glyph on a soft tint,
/// title, message, and the next action — always inviting, never dead-ended.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var tint: Color = MAColor.primary
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(tint.opacity(0.1))
                    .frame(width: 88, height: 88)
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(tint)
                    .rotationEffect(.degrees(-4))
            }

            Text(title)
                .font(.maHeadlineMD)
                .foregroundStyle(MAColor.onSurface)

            Text(message)
                .font(.maBodyMD)
                .foregroundStyle(MAColor.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.onPrimary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(tint, in: Capsule())
                        .shadow(color: tint.opacity(0.2), radius: 6, x: 0, y: 2)
                }
                .buttonStyle(.pressable)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
