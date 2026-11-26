import SwiftUI
import UIKit

/// AI provider choice, Google Drive sign-in, and local storage overview.
///
/// The key is the teacher's own: nothing is baked into the app, and the sheet
/// is reachable from here and from the root when marking is attempted without
/// one. Key and consent rows always describe the provider selected above them.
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

    /// Mirrors AIProviderSettings for the same reason: it is a namespace, not
    /// an observable object, and every row below must agree with the picker.
    @State private var activeProvider = AIProviderSettings.activeProvider
    @State private var modelText = AIProviderSettings.resolvedModel
    @State private var baseURLText = AIProviderSettings.resolvedBaseURL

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
            AIKeySheet(provider: activeProvider, onSaved: {
                maskedKey = AIKeyStore.maskedKey(for: activeProvider)
            })
        }
        .sheet(isPresented: $showConsentSheet) {
            AIConsentSheet()
        }
        .onChange(of: showConsentSheet) { _, presented in
            if !presented {
                consentGranted = AIConsent.isGranted(for: activeProvider)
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
        .onAppear { refreshProviderState() }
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

    /// A key saved with a model that later left the curated list must still
    /// be selectable, or the picker shows no selection and the teacher cannot
    /// see — let alone change — what marking is using.
    private var modelOptions: [String] {
        let base = AIProviderCatalog.models(for: activeProvider)
        let current = AIProviderSettings.model(for: activeProvider)
        return current.isEmpty || base.contains(current) ? base : base + [current]
    }

    private var aiSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(system: "cpu", tint: MAColor.primary)
                Text("Provider")
                Spacer()
                Picker("Provider", selection: providerBinding) {
                    ForEach(AIProviderID.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            if activeProvider == .custom {
                HStack(spacing: 12) {
                    SettingsIcon(system: "character.cursor.ibeam", tint: MAColor.primary)
                    Text("Model")
                    Spacer()
                    TextField("Model name", text: modelBinding)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout.monospaced())
                }

                HStack(spacing: 12) {
                    SettingsIcon(system: "link", tint: MAColor.primary)
                    Text("Base URL")
                    Spacer()
                    TextField("https://…", text: baseURLBinding)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout.monospaced())
                }

                if !baseURLIsValid {
                    Label("Enter a full https:// address.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(MAColor.error)
                }
            } else {
                HStack(spacing: 12) {
                    SettingsIcon(system: "cpu", tint: MAColor.primary)
                    Text("Model")
                    Spacer()
                    Picker("Model", selection: modelBinding) {
                        ForEach(modelOptions, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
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
                        AIKeyStore.clear(for: activeProvider)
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

            HStack(spacing: 12) {
                SettingsIcon(
                    system: consentGranted ? "checkmark.shield.fill" : "shield.slash",
                    tint: consentGranted ? MAColor.primary : MAColor.error
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("Send papers to \(activeProvider.displayName)")
                        .font(.maBodyMD)
                    Text(consentGranted ? "Agreed — marking may send pages" : "Off — nothing is sent")
                        .font(.maCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(consentGranted ? "Turn Off" : "Review") {
                    if consentGranted {
                        AIConsent.revoke(for: activeProvider)
                        consentGranted = false
                    } else {
                        showConsentSheet = true
                    }
                }
                .font(.footnote)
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
                .disabled(isTestingKey || !modelIsUsable || !baseURLIsValid)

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
            Text("Marking runs on \(activeProvider.displayName) using your own API key. The key is stored in this iPad's Keychain and sent only to \(providerHost).")
        }
    }

    private var providerHost: String {
        AIProviderCatalog.apiHost(for: activeProvider)
    }

    private var modelIsUsable: Bool {
        !modelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var baseURLIsValid: Bool {
        activeProvider != .custom || AIProviderSettings.isAcceptableBaseURL(baseURLText)
    }

    private var providerBinding: Binding<AIProviderID> {
        Binding(
            get: { activeProvider },
            set: { selectProvider($0) }
        )
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { modelText },
            set: { value in
                modelText = value
                AIProviderSettings.setModel(value, for: activeProvider)
            }
        )
    }

    private var baseURLBinding: Binding<String> {
        Binding(
            get: { baseURLText },
            set: { value in
                baseURLText = value
                AIProviderSettings.setBaseURL(value, for: activeProvider)
            }
        )
    }

    private func selectProvider(_ provider: AIProviderID) {
        guard provider != activeProvider else { return }
        AIProviderSettings.activeProvider = provider
        // The old provider's key and consent stay exactly where they are; the
        // rows simply stop showing them.
        keyTest = nil
        refreshProviderState()
    }

    private func refreshProviderState() {
        activeProvider = AIProviderSettings.activeProvider
        modelText = AIProviderSettings.model(for: activeProvider)
        baseURLText = AIProviderSettings.baseURL(for: activeProvider)
        maskedKey = AIKeyStore.maskedKey(for: activeProvider)
        consentGranted = AIConsent.isGranted(for: activeProvider)
    }

    /// GET /models costs no tokens and answers the only question that matters:
    /// is this key accepted?
    private func testKey() {
        guard let key = AIKeyStore.key(for: activeProvider), !isTestingKey else { return }
        let provider = activeProvider
        isTestingKey = true
        keyTest = nil
        Task {
            defer { isTestingKey = false }
            do {
                let message = try await AIKeyValidator.verify(
                    key: key,
                    for: provider,
                    baseURL: AIProviderSettings.baseURL(for: provider),
                    model: AIProviderSettings.model(for: provider)
                )
                keyTest = .success(message)
            } catch {
                keyTest = .failure("\(provider.displayName): \(error.localizedDescription)")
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

/// Adds or replaces the selected provider's credential.
///
/// Presented from Settings, and from the root when a marking run is attempted
/// with none — so the fix is one tap from wherever the run was started. The
/// provider is captured when the sheet opens; saving never touches another
/// provider's Keychain item.
struct AIKeySheet: View {
    var provider: AIProviderID = AIProviderSettings.activeProvider
    var onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var errorMessage: String?
    @State private var isSaving = false

    private var descriptor: AIProviderDescriptor {
        AIProviderCatalog.descriptor(for: provider)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(descriptor.keyPlaceholder, text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .font(.body.monospaced())
                } header: {
                    Text("\(provider.displayName) API Key")
                } footer: {
                    Text("Paste the key for \(provider.displayName). It is saved in this iPad's Keychain and used only for marking requests.")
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
                    .disabled(isSaving || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let signupURL = descriptor.signupURL {
                        Link(destination: signupURL) {
                            Label(
                                "Get a key at \(descriptor.signupLabel ?? provider.displayName)",
                                systemImage: "arrow.up.right.square"
                            )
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
            try AIKeyStore.save(candidate, for: provider)
        } catch {
            isSaving = false
            errorMessage = error.localizedDescription
            return
        }

        // Saved before verifying: a flaky network must not cost the paste.
        Task {
            defer { isSaving = false }
            do {
                try await AIKeyValidator.verify(
                    key: candidate,
                    for: provider,
                    baseURL: AIProviderSettings.baseURL(for: provider),
                    model: AIProviderSettings.model(for: provider)
                )
            } catch let error as URLError {
                // Saved, but unverified. Keep the sheet up so the message can
                // be read; the next marking run will surface a bad key as a
                // plain 401 instead of a silent failure.
                errorMessage = "Saved. \(provider.displayName) could not be reached to confirm it (\(error.localizedDescription))."
                onSaved?()
                return
            } catch {
                errorMessage = "Saved, but \(provider.displayName) rejected it: \(error.localizedDescription)"
                onSaved?()
                return
            }
            onSaved?()
            MarkingQueueMonitor.shared.clearPrompt()
            dismiss()
        }
    }
}
