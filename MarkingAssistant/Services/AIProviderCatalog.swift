import Foundation

/// The AI services a teacher can mark with.
///
/// DeepSeek is the default so an install that already has a DeepSeek key keeps
/// marking without visiting Settings. The other two are opt-in.
enum AIProviderID: String, CaseIterable, Identifiable {
    case deepseek
    case gemini
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .gemini: "Google Gemini"
        case .custom: "Custom endpoint"
        }
    }
}

/// One provider's curated choices and key rules.
struct AIProviderDescriptor {
    let id: AIProviderID
    let models: [String]
    let defaultModel: String
    let defaultBaseURL: String
    let keyPlaceholder: String
    /// Shown at the front of a masked key. Empty when the service has no
    /// recognisable prefix (a custom endpoint).
    let keyPrefix: String
    let minimumKeyLength: Int
    let signupURL: URL?
    let signupLabel: String?
    /// The host named in consent copy, when it is fixed by the provider.
    let fixedHost: String?
}

enum AIProviderCatalog {
    static func descriptor(for provider: AIProviderID) -> AIProviderDescriptor {
        switch provider {
        case .deepseek:
            AIProviderDescriptor(
                id: provider,
                models: ["deepseek-chat", "deepseek-flash", "deepseek-reasoner"],
                // deepseek-flash is a reasoning model: on a real F.2 paper it
                // spent 7,200 reasoning tokens before printing a single page's
                // answer boxes, and overran an 8K budget with an EMPTY reply.
                // Chat answers the same prompt in ~400 tokens, so it is the
                // default for marking; flash stays available to opt into.
                defaultModel: "deepseek-chat",
                defaultBaseURL: "https://api.deepseek.com",
                keyPlaceholder: "sk-…",
                keyPrefix: "sk-",
                minimumKeyLength: 20,
                signupURL: URL(string: "https://platform.deepseek.com/api_keys"),
                signupLabel: "platform.deepseek.com",
                fixedHost: "api.deepseek.com"
            )
        case .gemini:
            AIProviderDescriptor(
                id: provider,
                models: ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite"],
                defaultModel: "gemini-2.5-flash",
                defaultBaseURL: "https://generativelanguage.googleapis.com/v1beta",
                keyPlaceholder: "AIza…",
                // Gemini keys normally start "AIza", but the length is the
                // only hard rule — prefix checks reject valid keys Google
                // has reissued under a different shape.
                keyPrefix: "AIza",
                minimumKeyLength: 30,
                signupURL: URL(string: "https://aistudio.google.com/app/apikey"),
                signupLabel: "aistudio.google.com",
                fixedHost: "generativelanguage.googleapis.com"
            )
        case .custom:
            AIProviderDescriptor(
                id: provider,
                models: [],
                defaultModel: "",
                defaultBaseURL: "",
                keyPlaceholder: "Your endpoint's API key",
                keyPrefix: "",
                minimumKeyLength: 1,
                signupURL: nil,
                signupLabel: nil,
                fixedHost: nil
            )
        }
    }

    static func models(for provider: AIProviderID) -> [String] {
        descriptor(for: provider).models
    }

    static func defaultModel(for provider: AIProviderID) -> String {
        descriptor(for: provider).defaultModel
    }

    static func defaultBaseURL(for provider: AIProviderID) -> String {
        descriptor(for: provider).defaultBaseURL
    }

    /// The service name used in copy where a bare "the AI provider" would be
    /// vaguer than the teacher needs.
    static func displayName(for provider: AIProviderID) -> String {
        provider.displayName
    }

    /// Where the teacher creates a key, if the service publishes one.
    static func signupURL(for provider: AIProviderID) -> URL? {
        descriptor(for: provider).signupURL
    }

    /// The host name consent copy discloses. Custom endpoints derive it from
    /// whatever the teacher entered, so the sheet never claims a host the
    /// request will not reach.
    static func apiHost(for provider: AIProviderID) -> String {
        if let fixed = descriptor(for: provider).fixedHost {
            return fixed
        }
        let base = AIProviderSettings.baseURL(for: provider)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URL(string: base)?.host, !host.isEmpty {
            return host
        }
        return "your configured endpoint"
    }

    /// Rejects the wrong shape at paste time instead of turning it into a 401
    /// in the middle of marking a class.
    static func validateKey(_ raw: String, for provider: AIProviderID) throws {
        let descriptor = descriptor(for: provider)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIKeyStore.StoreError.empty(provider)
        }
        guard trimmed.count >= descriptor.minimumKeyLength else {
            throw AIKeyStore.StoreError.malformed(provider)
        }
        if !descriptor.keyPrefix.isEmpty, !trimmed.hasPrefix(descriptor.keyPrefix) {
            throw AIKeyStore.StoreError.malformed(provider)
        }
    }
}

/// The teacher's provider choice, per-provider model and base URL.
///
/// UserDefaults, not Keychain: none of this is a credential. The key stays in
/// the Keychain, one account per provider, so switching providers can never
/// overwrite the key the teacher already saved for another service.
enum AIProviderSettings {
    private static let activeKey = "aiProvider.active"
    private static let modelKeyPrefix = "aiProvider.model."
    private static let baseURLKeyPrefix = "aiProvider.baseURL."

    static var activeProvider: AIProviderID {
        get {
            guard let raw = UserDefaults.standard.string(forKey: activeKey),
                  let provider = AIProviderID(rawValue: raw)
            else { return .deepseek }
            return provider
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: activeKey) }
    }

    static func model(for provider: AIProviderID) -> String {
        let stored = UserDefaults.standard.string(forKey: modelKeyPrefix + provider.rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? AIProviderCatalog.defaultModel(for: provider) : stored
    }

    static func setModel(_ value: String, for provider: AIProviderID) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = modelKeyPrefix + provider.rawValue
        if trimmed.isEmpty || trimmed == AIProviderCatalog.defaultModel(for: provider) {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }

    static func baseURL(for provider: AIProviderID) -> String {
        let stored = UserDefaults.standard.string(forKey: baseURLKeyPrefix + provider.rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? AIProviderCatalog.defaultBaseURL(for: provider) : stored
    }

    static func setBaseURL(_ value: String, for provider: AIProviderID) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = baseURLKeyPrefix + provider.rawValue
        if trimmed.isEmpty || trimmed == AIProviderCatalog.defaultBaseURL(for: provider) {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }

    static var resolvedModel: String { model(for: activeProvider) }
    static var resolvedBaseURL: String { baseURL(for: activeProvider) }

    /// True when the active provider has everything a request needs. The
    /// queue checks this before dispatch so a half-configured custom endpoint
    /// does not fail a whole class one paper at a time.
    static var isReadyForMarking: Bool {
        guard AIKeyStore.key(for: activeProvider) != nil else { return false }
        guard !resolvedModel.isEmpty else { return false }
        if activeProvider == .custom {
            return !resolvedBaseURL.isEmpty
        }
        return true
    }

    /// Custom endpoints must be https: a plain-http request carries the
    /// teacher's key and their students' pages in clear text.
    static func isAcceptableBaseURL(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false,
              !trimmed.contains("..")
        else { return false }
        return true
    }
}
