import SwiftUI
import UIKit

/// Gemini settings, Google Drive sign-in, and local storage.
struct SettingsView: View {
    @State private var storageSize: String = "…"
    @State private var isSigningIn = false
    @State private var signInError: String?
    @State private var showScribbleSetup = false
    @State private var showKeySheet = false
    /// Mirrors the Keychain so the row updates when a key is saved or removed —
    /// AIKeyStore is not observable.
    @State private var maskedKey: String?
    @State private var isTestingKey = false
    @State private var keyTest: KeyTest?
    @State private var showConsentSheet = false
    /// AIConsent is a plain namespace, so the row needs its own mirror.
    @State private var consentGranted = AIConsent.isGranted
    /// One sheet for all three legal documents — a bool each would let two
    /// present at once.
    @State private var legalSheet: LegalSheet?

    @State private var connection = AIProviderSettings.connection
    @State private var model = AIProviderSettings.model(for: AIProviderSettings.connection)
    @State private var baseURLText = AIProviderSettings.customBaseURL
    @State private var customModelID = ""

    private enum KeyTest {
        case success(String)
        case failure(String)
    }

    private enum LegalSheet: String, Identifiable {
        case privacyPolicy
        case termsOfUse
        case howMarkingWorks

        var id: String { rawValue }

        var title: String {
            switch self {
            case .privacyPolicy: "Privacy Policy"
            case .termsOfUse: "Terms of Use"
            case .howMarkingWorks: "How Papers Are Marked"
            }
        }

        var resource: String {
            switch self {
            case .privacyPolicy: "PrivacyPolicy"
            case .termsOfUse: "TermsOfUse"
            case .howMarkingWorks: "HowMarkingWorks"
            }
        }

        var systemImage: String {
            switch self {
            case .privacyPolicy: "lock.shield.fill"
            case .termsOfUse: "checkmark.shield.fill"
            case .howMarkingWorks: "shield.lefthalf.filled"
            }
        }
    }

    var body: some View {
        Form {
            aiSection
            pencilSection
            googleSection
            storageSection
            aboutSection
            legalSection
        }
        .navigationTitle("Settings")
        .toolbar {
            // The sidebar panel carries its own collapse control, so this is
            // the only way back once it is hidden. The helper hides itself
            // while the sidebar is visible.
            ToolbarItem(placement: .topBarLeading) { SidebarRevealButton() }
        }
        .fullScreenCover(isPresented: $showScribbleSetup) {
            AppTutorialView()
        }
        .sheet(isPresented: $showKeySheet) {
            AIKeySheet(connection: connection, onSaved: {
                maskedKey = AIKeyStore.maskedKey
                keyTest = nil
            })
        }
        .sheet(isPresented: $showConsentSheet) {
            AIConsentSheet()
        }
        .onChange(of: showConsentSheet) { _, presented in
            if !presented {
                consentGranted = AIConsent.isGranted
            }
        }
        // Its own NavigationStack: Settings is hosted inside the split view's
        // detail column today, but this must not depend on that.
        .sheet(item: $legalSheet) { document in
            NavigationStack {
                LegalDocumentView(resource: document.resource, title: document.title)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { legalSheet = nil }
                        }
                    }
            }
        }
        .onAppear { refreshAISettings() }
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

    // MARK: AI provider

    private var aiSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(system: "point.3.connected.trianglepath.dotted", tint: MAColor.primary)
                Text("Connection")
                Spacer()
                Picker("Connection", selection: connectionBinding) {
                    ForEach(AIProviderSettings.Connection.allCases, id: \.self) { connection in
                        Text(connection.label).tag(connection)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .disabled(isTestingKey)
            }

            if connection == .custom {
                HStack(spacing: 12) {
                    SettingsIcon(system: "link", tint: MAColor.primary)
                    Text("Base URL")
                    TextField("HTTPS gateway address", text: baseURLBinding)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .font(.callout.monospaced())
                        .disabled(isTestingKey)
                }
                if destination == nil {
                    Text("Enter a valid HTTPS gateway address.")
                        .font(.footnote)
                        .foregroundStyle(MAColor.error)
                }
            }

            HStack(spacing: 12) {
                SettingsIcon(system: "cpu", tint: MAColor.primary)
                Text("Model")
                Spacer()
                Picker("Model", selection: modelBinding) {
                    ForEach(AIProviderSettings.Model.allCases, id: \.self) { model in
                        Text(model.label(for: connection, destination: destination)).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .disabled(isTestingKey)
            }

            if connection == .custom, let destination, !AIProviderSettings.isSayo(destination) {
                HStack(spacing: 12) {
                    Text("Gateway Model ID")
                    TextField("Gemini model ID", text: customModelBinding)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.callout.monospaced())
                        .disabled(isTestingKey)
                }
                if !AIProviderSettings.isGeminiModelID(customModelID) {
                    Text("Enter the Gemini model ID from your gateway.")
                        .font(.footnote)
                        .foregroundStyle(MAColor.error)
                }
            }

            HStack(spacing: 12) {
                SettingsIcon(system: "key.fill", tint: MAInk.ai)
                Text("API Key")
                Spacer()
                Text(maskedKey ?? "Not set")
                    .font(maskedKey == nil ? .body : .callout.monospaced())
                    .foregroundStyle(maskedKey == nil ? MAColor.error : .secondary)
                if maskedKey != nil {
                    Button("Remove", role: .destructive) {
                        AIKeyStore.clear()
                        consentGranted = false
                        maskedKey = nil
                        keyTest = nil
                    }
                    .font(.footnote)
                }
            }

            Button {
                showKeySheet = true
            } label: {
                Label(maskedKey == nil ? "Add API Key" : "Replace API Key", systemImage: "key.horizontal")
            }
            .disabled(destination == nil || isTestingKey)

            HStack(spacing: 12) {
                SettingsIcon(
                    system: consentGranted ? "checkmark.shield.fill" : "shield.slash",
                    tint: consentGranted ? MAColor.primary : MAColor.error
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("Send papers to \(consentDestination)")
                        .font(.maBodyMD)
                    Text(consentGranted ? "Agreed — marking may send pages" : "Off — nothing is sent")
                        .font(.maCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(consentGranted ? "Turn Off" : "Review") {
                    if consentGranted {
                        AIConsent.revoke()
                        consentGranted = false
                    } else {
                        showConsentSheet = true
                    }
                }
                .font(.footnote)
                .disabled(destination == nil)
            }

            if maskedKey != nil {
                Button {
                    testKey()
                } label: {
                    HStack(spacing: 12) {
                        Label("Test Connection", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if isTestingKey { ProgressView() }
                    }
                }
                .disabled(isTestingKey || !AIProviderConfig.current(for: connection).isConfigured)

                switch keyTest {
                case .success(let message):
                    Label(message, systemImage: "checkmark.seal.fill")
                        .font(.footnote)
                        .foregroundStyle(MAColor.primary)
                case .failure(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(MAColor.error)
                case nil:
                    EmptyView()
                }
            }
        } header: {
            Text("AI Provider")
        } footer: {
            Text("Enter your own key for the selected connection. This iPad stores it in Keychain. Test Connection sends a short sample prompt.")
        }
    }

    private var destination: URL? {
        if connection == .gemini { return AIProviderSettings.googleBaseURL }
        return AIProviderSettings.chatEndpoint(for: baseURLText)
    }

    private var consentDestination: String {
        if connection == .gemini { return "Google Gemini" }
        if AIProviderSettings.isSayo(destination) { return "Sayo AI Gateway" }
        return destination?.host ?? "your gateway"
    }

    private var connectionBinding: Binding<AIProviderSettings.Connection> {
        Binding(get: { connection }, set: {
            AIProviderSettings.connection = $0
            refreshAISettings()
        })
    }

    private var modelBinding: Binding<AIProviderSettings.Model> {
        Binding(get: { model }, set: {
            AIProviderSettings.setModel($0, for: connection)
            refreshAISettings()
        })
    }

    private var baseURLBinding: Binding<String> {
        Binding(get: { baseURLText }, set: {
            baseURLText = $0
            AIProviderSettings.customBaseURL = $0
            refreshAIConnection()
        })
    }

    private var customModelBinding: Binding<String> {
        Binding(get: { customModelID }, set: {
            customModelID = $0
            AIProviderSettings.setCustomModelID($0, for: model, destination: destination)
            keyTest = nil
        })
    }

    private func refreshAISettings() {
        connection = AIProviderSettings.connection
        model = AIProviderSettings.model(for: connection)
        baseURLText = AIProviderSettings.customBaseURL
        refreshAIConnection()
    }

    private func refreshAIConnection() {
        customModelID = AIProviderSettings.modelID(for: connection, model: model, destination: destination)
        maskedKey = AIKeyStore.maskedKey
        consentGranted = AIConsent.isGranted
        keyTest = nil
    }

    private func testKey() {
        let config = AIProviderConfig.current(for: connection)
        guard config.isConfigured, !isTestingKey else { return }
        isTestingKey = true
        keyTest = nil
        Task {
            defer { isTestingKey = false }
            do {
                let message = try await GeminiMarkingProvider(config: config).verifyConnection()
                if AIKeyStore.key == config.apiKey { keyTest = .success(message) }
            } catch {
                if AIKeyStore.key == config.apiKey { keyTest = .failure(error.localizedDescription) }
            }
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
                        tint: MAColor.surfaceTint
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(auth.email ?? "Signed in")
                            .font(.maBodyMD.weight(.medium))
                        // Any Google account can use the app; the school domain
                        // only changes how the account is described.
                        Text(auth.domainIsAllowed ? "School account" : "Google account")
                            .font(.maCaption)
                            .foregroundStyle(MAColor.onSurfaceVariant)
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

    private var legalSection: some View {
        Section {
            ForEach([LegalSheet.privacyPolicy, .termsOfUse, .howMarkingWorks]) { document in
                Button {
                    legalSheet = document
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(system: document.systemImage, tint: MAColor.primary)
                        Text(document.title)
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
            Text("Legal")
        } footer: {
            Text("These documents describe what leaves this iPad when a paper is marked.")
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

/// Adds or replaces the teacher’s key for one connection.
struct AIKeySheet: View {
    private let onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var route: AIProviderConfig
    @State private var key = ""
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(
        connection: AIProviderSettings.Connection = AIProviderSettings.connection,
        onSaved: (() -> Void)? = nil
    ) {
        self.onSaved = onSaved
        _route = State(initialValue: AIProviderConfig.current(for: connection, withKey: ""))
    }

    private var connection: AIProviderSettings.Connection { route.connection }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(connection == .gemini ? "AIza…" : "Gateway key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .font(.body.monospaced())
                        .accessibilityIdentifier("aiAPIKeyField")
                } header: {
                    Text(connection == .gemini ? "Gemini API Key" : "Gateway API Key")
                } footer: {
                    if connection == .gemini {
                        Text("Paste your key from Google AI Studio.")
                    } else if let host = route.destination?.host {
                        Text("Paste your own key issued by \(host).")
                    } else {
                        Text("Enter a valid HTTPS gateway address in Settings first.")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(MAColor.error)
                    }
                }

                Section {
                    Button {
                        save()
                    } label: {
                        HStack {
                            Text("Save Key")
                            Spacer()
                            if isSaving { ProgressView() }
                        }
                    }
                    .disabled(isSaving || route.destination == nil || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if connection == .gemini {
                        Link(destination: AIProviderSettings.googleSignupURL) {
                            Label("Get a key in Google AI Studio", systemImage: "arrow.up.right.square")
                        }
                    } else if AIProviderSettings.isSayo(route.destination) {
                        Link(destination: AIProviderSettings.sayoSetupURL) {
                            Label("Sayo gateway setup", systemImage: "arrow.up.right.square")
                        }
                    }
                }
            }
            .navigationTitle("AI Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            guard let destination = route.destination else { throw AIKeyStore.StoreError.invalidEndpoint }
            try AIKeyStore.save(candidate, for: connection, destination: destination)
        } catch {
            isSaving = false
            errorMessage = error.localizedDescription
            return
        }

        // Saved before verifying: a flaky network must not cost the paste.
        Task {
            defer { isSaving = false }
            do {
                var config = route
                config.apiKey = candidate
                _ = try await GeminiMarkingProvider(config: config).verifyConnection()
            } catch let error as URLError {
                // Saved, but unverified. Keep the sheet up so the message can
                // be read; the next marking run will surface a bad key as a
                // plain 401 instead of a silent failure.
                errorMessage = "Key saved. The endpoint could not be reached (\(error.localizedDescription))."
                onSaved?()
                return
            } catch {
                errorMessage = "Key saved. Connection test failed. \(error.localizedDescription)"
                onSaved?()
                return
            }
            onSaved?()
            MarkingQueueMonitor.shared.clearPrompt()
            dismiss()
        }
    }
}
