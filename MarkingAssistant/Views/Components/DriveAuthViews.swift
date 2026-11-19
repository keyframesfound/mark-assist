import SwiftUI

struct GoogleSignInButton: View {
    var title: String = "Sign in to Google"
    var systemImage: String = "person.crop.circle.badge.checkmark"
    var isLoading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    if isLoading {
                        // 3 × 4pt dots + 2 × 2pt gaps = 16pt, inside the 18pt
                        // slot the icon occupies — the dots must not spill
                        // into the label's gap.
                        InkSettleDots(color: MAColor.onPrimary, size: 4, spacing: 2)
                    } else {
                        Image(systemName: systemImage)
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
                .frame(width: 18, height: 18)

                Text(isLoading ? "Signing In…" : title)
                    .font(.maLabelMD)
            }
            .foregroundStyle(MAColor.onPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(MAColor.primary, in: RoundedRectangle(cornerRadius: MARadius.md, style: .continuous))
            .shadow(color: MAColor.primary.opacity(0.18), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(.pressable)
        .disabled(isLoading)
    }
}

struct DriveSignInCard: View {
    var isLoading: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(MAColor.primaryFixed)
                    .frame(width: 76, height: 76)
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 34))
                    .foregroundStyle(MAColor.primary)
            }

            VStack(spacing: 6) {
                Text("Connect Google Drive")
                    .font(.maHeadlineSM)
                    .foregroundStyle(MAColor.onSurface)
                Text("Sign in with your school Google account to choose student work, the marking scheme and the blank paper.")
                    .font(.maBodyMD)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            GoogleSignInButton(isLoading: isLoading, action: action)
                .frame(maxWidth: 340)
        }
        .padding(28)
        .frame(maxWidth: 460)
        .cardStyle(radius: MARadius.xl)
        .padding(24)
    }
}

struct DrivePrompt: View {
    var title: String = "Google Drive"
    var message: String
    var primaryTitle: String
    var primaryImage: String
    var isPrimaryLoading: Bool
    let onPrimary: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color(hex: "1A1C1B")
                .opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(MAColor.primaryFixed)
                        .frame(width: 64, height: 64)
                    Image(systemName: "cloud")
                        .font(.system(size: 30))
                        .foregroundStyle(MAColor.primary)
                }

                VStack(spacing: 7) {
                    Text(title)
                        .font(.maHeadlineSM)
                        .foregroundStyle(MAColor.onSurface)
                        .multilineTextAlignment(.center)
                    Text(message)
                        .font(.maBodyMD)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 12) {
                    GoogleSignInButton(
                        title: primaryTitle,
                        systemImage: primaryImage,
                        isLoading: isPrimaryLoading,
                        action: onPrimary
                    )

                    Button("Not Now", action: onDismiss)
                        .font(.maLabelMD)
                        .foregroundStyle(MAColor.secondary)
                        .buttonStyle(.pressable)
                }
            }
            .padding(26)
            .frame(maxWidth: 400)
            .cardStyle(radius: MARadius.xl)
            .padding(24)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }
}

extension View {
    func drivePrompt(
        isPresented: Binding<Bool>,
        message: String,
        primaryTitle: String,
        primaryImage: String = "person.crop.circle.badge.checkmark",
        isPrimaryLoading: Bool = false,
        onPrimary: @escaping () -> Void
    ) -> some View {
        modifier(DrivePromptModifier(
            isPresented: isPresented,
            message: message,
            primaryTitle: primaryTitle,
            primaryImage: primaryImage,
            isPrimaryLoading: isPrimaryLoading,
            onPrimary: onPrimary
        ))
    }
}

private struct DrivePromptModifier: ViewModifier {
    @Binding var isPresented: Bool
    let message: String
    let primaryTitle: String
    let primaryImage: String
    let isPrimaryLoading: Bool
    let onPrimary: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    DrivePrompt(
                        message: message,
                        primaryTitle: primaryTitle,
                        primaryImage: primaryImage,
                        isPrimaryLoading: isPrimaryLoading,
                        onPrimary: onPrimary,
                        onDismiss: { isPresented = false }
                    )
                }
            }
            .animation(MASpring.resolved(.snap, reduceMotion: reduceMotion), value: isPresented)
    }
}
