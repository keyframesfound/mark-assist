import SwiftUI

/// Shown once, before the first paper is sent to the third-party marking
/// service. The teacher is told what leaves the device and must agree before
/// that transmission happens; the queue will not dispatch without it.
struct AIConsentSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let connection: AIProviderSettings.Connection
    private let destination: URL?

    init() {
        let connection = AIProviderSettings.connection
        self.connection = connection
        destination = AIProviderSettings.destination(for: connection)
    }

    private var destinationNotice: String {
        let endpoint = destination?.host ?? "your configured endpoint"
        if connection == .gemini { return "Google Gemini’s API at \(endpoint)." }
        return "Your gateway at \(endpoint) forwards the request to Gemini."
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("The app uses Google Gemini to read marking schemes, locate answers and propose marks.")
                            .font(.subheadline)
                            .foregroundStyle(MAColor.onSurfaceVariant)

                        disclosure(
                            "What leaves this iPad",
                            [
                                "Page images, recognised text used to locate answers, and student names.",
                                "Marking schemes, reference material, criteria and profile notes used for marking.",
                            ]
                        )

                        disclosure(
                            "Where it goes",
                            [
                                destinationNotice,
                                "The request is authorised by the API key you entered in Settings.",
                                connection == .gemini
                                    ? "Use a school-approved Gemini project with active billing for identifiable student work."
                                    : "Use a school-approved gateway for identifiable student work.",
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
                        AIConsent.grant(for: connection, destination: destination)
                        MarkingQueueMonitor.shared.clearPrompt()
                        dismiss()
                    } label: {
                        Text("I understand — turn on marking")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MAColor.primary)
                    .controlSize(.large)
                    .disabled(destination == nil)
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
