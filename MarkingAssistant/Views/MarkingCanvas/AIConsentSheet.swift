import SwiftUI

/// Shown once, before the first paper is sent to the third-party marking
/// service. The teacher is told what leaves the device and must agree before
/// that transmission happens; the queue will not dispatch without it.
struct AIConsentSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// Captured at init so the copy and the grant describe the same provider
    /// even if Settings changes behind the sheet. A computed property would
    /// re-read the active provider on every body pass.
    private let provider: AIProviderID

    init() {
        provider = AIProviderSettings.activeProvider
    }

    private var destination: String {
        let host = AIProviderCatalog.apiHost(for: provider)
        switch provider {
        case .deepseek: return "DeepSeek's API at \(host)."
        case .gemini: return "Google Gemini's API at \(host)."
        case .custom: return "The endpoint you configured at \(host)."
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("AI marking sends your papers to a third-party service. This is exactly what that means.")
                            .font(.subheadline)
                            .foregroundStyle(MAColor.onSurfaceVariant)

                        disclosure(
                            "What leaves this iPad",
                            [
                                "A page image of each paper in the run.",
                                "The text recognised on those pages.",
                                "The student's name, so the feedback can address them.",
                            ]
                        )

                        disclosure(
                            "Where it goes",
                            [
                                destination,
                                "The request is authorised by the API key you entered in Settings.",
                            ]
                        )

                        disclosure(
                            "Why it is sent",
                            [
                                "To propose a mark and written feedback for each question.",
                            ]
                        )

                        disclosure(
                            "What comes back",
                            [
                                "Suggestions only. No mark is final until you confirm it.",
                            ]
                        )

                        disclosure(
                            "You stay in control",
                            [
                                "You can turn this off at any time in Settings. The next run will ask again before sending anything.",
                            ]
                        )
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(spacing: 10) {
                    Button {
                        AIConsent.grant(for: provider)
                        MarkingQueueMonitor.shared.clearPrompt()
                        dismiss()
                    } label: {
                        Text("I understand — turn on marking")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MAColor.primary)
                    .controlSize(.large)
                    .accessibilityIdentifier("aiConsentAccept")

                    Button {
                        dismiss()
                    } label: {
                        Text("Not now")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MAColor.onSurfaceVariant)
                    .controlSize(.large)
                    .accessibilityIdentifier("aiConsentDecline")
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .background(MAColor.surfaceLow)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(MAColor.hairline)
                        .frame(height: 0.5)
                }
            }
            .background(MAColor.surface)
            .navigationTitle("Before your first marking run")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func disclosure(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(MAColor.onSurface)
                .accessibilityAddTraits(.isHeader)

            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•")
                        .foregroundStyle(MAColor.outline)
                    Text(item)
                        .font(.subheadline)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
