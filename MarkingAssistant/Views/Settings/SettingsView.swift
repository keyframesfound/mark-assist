import SwiftUI
import UIKit

/// Read-only provider info, Google Drive sign-in, and local storage overview.
/// The AI provider itself is shared school configuration baked into the app
/// (`SchoolAIProvider` in AIMarkingService.swift) — nothing to configure here.
struct SettingsView: View {
    @State private var storageSize: String = "…"
    @State private var isSigningIn = false
    @State private var signInError: String?
    @State private var showScribbleSetup = false

    var body: some View {
        Form {
            aiSection
            pencilSection
            googleSection
            storageSection
            aboutSection
        }
        .navigationTitle("Settings")
        .fullScreenCover(isPresented: $showScribbleSetup) {
            AppTutorialView()
        }
        .drivePrompt(
            isPresented: Binding(
                get: { signInError != nil },
                set: { if !$0 { signInError = nil } }
            ),
            message: signInError ?? "",
            primaryTitle: "Sign in to Google",
            isPrimaryLoading: isSigningIn,
            onPrimary: {
                signInError = nil
                signIn()
            }
        )
        .task {
            // Walks and stats the whole Assignments tree — off the main actor,
            // holding the placeholder until it lands.
            let bytes = await FileStorageManager.shared.totalSizeBytesAsync()
            storageSize = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }

    @ObservedObject private var auth = AuthService.shared

    private var aiSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(system: "sparkles", tint: MAInk.ai)
                Text("Service")
                Spacer()
                Text("School AI service")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                SettingsIcon(system: "cpu", tint: MAColor.primary)
                Text("Model")
                Spacer()
                Text(SchoolAIProvider.modelName)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("AI Provider")
        } footer: {
            Text("All marking requests use the school's shared AI service — no setup needed on this iPad.")
        }
    }

    private func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                try await auth.signIn()
            } catch {
                if !AuthService.isUserCancellation(error) {
                    signInError = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private var googleSection: some View {
        Section {
            if auth.isSignedIn {
                HStack(spacing: 12) {
                    SettingsIcon(
                        system: "person.crop.circle.fill",
                        tint: auth.domainIsAllowed ? MAColor.surfaceTint : MAColor.onTertiaryFixedVariant
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(auth.email ?? "Signed in")
                            .font(.maBodyMD.weight(.medium))
                        Text(auth.domainIsAllowed ? "ssc.edu.hk account" : "Personal Google account")
                            .font(.maCaption)
                            .foregroundStyle(auth.domainIsAllowed ? MAColor.onSurfaceVariant : MAColor.onTertiaryFixedVariant)
                    }
                    Spacer()
                    Button("Sign Out", role: .destructive) {
                        auth.signOut()
                    }
                    .font(.footnote)
                }
            } else if AuthService.shared.clientID == nil {
                Label("Not configured — add GoogleService-Info.plist", systemImage: "icloud.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    signIn()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(system: "person.crop.circle", tint: MAColor.primary)
                        Text("Sign In with Google")
                            .fontWeight(.semibold)
                            .foregroundStyle(MAColor.onSurface)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MAColor.outline)
                    }
                }
            }
        } header: {
            Text("Google Drive")
        } footer: {
            Text("Drive sync downloads student PDFs named after each student and writes marked papers back to a Marked folder.")
        }
    }

    /// Scribble is a system setting, so this row can only report what the
    /// app can see — a paired Pencil — and offer the walkthrough. The live
    /// test inside it is the only thing that proves the switch is on.
    private var pencilSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(system: "pencil.tip", tint: MAColor.primary)
                Text("Apple Pencil")
                Spacer()
                Text(UIScribbleInteraction.isPencilInputExpected ? "Paired" : "Not paired")
                    .foregroundStyle(.secondary)
            }
            Button {
                showScribbleSetup = true
            } label: {
                Label("Replay the tutorial", systemImage: "book.pages")
            }
        } header: {
            Text("Guide")
        } footer: {
            Text("Five pages on the score box, the reasoning behind a mark, adding work from Drive, the cropping screen, and the Apple Pencil setting that makes handwriting read.")
        }
    }

    private var storageSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(system: "internaldrive", tint: .secondary)
                Text("Marking Data")
                Spacer()
                Text(storageSize)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("Papers, page images, and exports stored on this iPad.")
        }
    }

    private var aboutSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(system: "info.circle", tint: .secondary)
                Text("Mark Assist")
                Spacer()
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("About")
        } footer: {
            Text("An AI-assisted marking companion for teachers.")
        }
    }
}

/// Goodnotes-style settings row icon: tinted rounded tile.
private struct SettingsIcon: View {
    let system: String
    let tint: Color

    var body: some View {
        Image(systemName: system)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
