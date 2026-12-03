import Foundation

enum AIProviderSettings {
    static let googleBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    static let sayoBaseURL = "https://sayo-ai-gateway.vercel.app/v1"
    static let googleSignupURL = URL(string: "https://aistudio.google.com/app/apikey")!
    static let sayoSetupURL = URL(string: "https://sayo-ai-gateway.vercel.app/")!

    enum Connection: String, CaseIterable {
        case custom
        case gemini

        var label: String {
            return switch self {
            case .custom: "Custom endpoint"
            case .gemini: "Google Gemini directly"
            }
        }
    }

    enum Model: String, CaseIterable {
        case quality = "gemini-3.8-flash"
        case economy = "gemini-3.5-flash-lite"

        func label(for connection: Connection, destination: URL?) -> String {
            if connection == .custom, !AIProviderSettings.isSayo(destination) {
                return self == .quality ? "Quality" : "Lower cost"
            }
            return switch self {
            case .quality: "Gemini 3.8 Flash"
            case .economy where connection == .custom && AIProviderSettings.isSayo(destination):
                "Gemini 2.5 Flash (lower cost)"
            case .economy: "Gemini 3.5 Flash-Lite (lower cost)"
            }
        }
    }

    private static let activeKey = "aiProvider.active"
    private static let customBaseKey = "aiProvider.baseURL.custom"
    private static let legacyCustomModelKey = "aiProvider.model.custom"
    private static let legacyModelDestinationKey = "aiProvider.legacyCustomModelDestination"

    static var connection: Connection {
        get {
            UserDefaults.standard.string(forKey: activeKey).flatMap(Connection.init(rawValue:)) ?? .custom
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: activeKey) }
    }

    static var customBaseURL: String {
        get { UserDefaults.standard.string(forKey: customBaseKey) ?? sayoBaseURL }
        set {
            _ = legacyCustomModelDestination
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: customBaseKey)
        }
    }

    private static var legacyCustomModelDestination: String? {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: legacyModelDestinationKey) {
            return stored.isEmpty ? nil : stored
        }
        let destination = defaults.string(forKey: customBaseKey).flatMap(chatEndpoint(for:))?.absoluteString
        defaults.set(destination ?? "", forKey: legacyModelDestinationKey)
        return destination
    }

    static func destination(for connection: Connection) -> URL? {
        switch connection {
        case .gemini: googleBaseURL
        case .custom: chatEndpoint(for: customBaseURL)
        }
    }

    static func chatEndpoint(for value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !components.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
        else { return nil }
        components.scheme = "https"
        components.host = host
        if components.port == 443 { components.port = nil }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        if components.path.isEmpty && host == sayoSetupURL.host { components.path = "/v1" }
        if !components.path.hasSuffix("/chat/completions") { components.path += "/chat/completions" }
        return components.url
    }

    static func isSayo(_ destination: URL?) -> Bool {
        destination?.host == sayoSetupURL.host
    }

    private static func modelKey(for connection: Connection) -> String {
        connection == .gemini ? "aiProvider.model.gemini" : "aiProvider.preset.custom"
    }

    static func model(for connection: Connection) -> Model {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: modelKey(for: connection)) {
        case Model.economy.rawValue, "gemini-2.5-flash-lite": return .economy
        case Model.quality.rawValue: return .quality
        default:
            let legacy = defaults.string(forKey: legacyCustomModelKey) ?? ""
            if connection == .custom, legacy.lowercased().contains("gemini"),
               legacy.hasSuffix("2.5-flash") || legacy.hasSuffix("flash-lite") {
                return .economy
            }
            return .quality
        }
    }

    static func setModel(_ model: Model, for connection: Connection) {
        UserDefaults.standard.set(model.rawValue, forKey: modelKey(for: connection))
    }

    static func modelID(for connection: Connection, model: Model, destination: URL?) -> String {
        guard connection == .custom else { return model.rawValue }
        if isSayo(destination) {
            return model == .quality ? "google/gemini-3.8-flash" : "google/gemini-2.5-flash"
        }
        let defaults = UserDefaults.standard
        if let override = defaults.string(forKey: customModelKey(for: model, destination: destination)) {
            return override
        }
        if let legacy = defaults.string(forKey: legacyCustomModelKey),
           destination?.absoluteString == legacyCustomModelDestination,
           isGeminiModelID(legacy), model == self.model(for: .custom) {
            return legacy
        }
        return model.rawValue
    }

    static func setCustomModelID(_ value: String, for model: Model, destination: URL?) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: customModelKey(for: model, destination: destination))
    }

    private static func customModelKey(for model: Model, destination: URL?) -> String {
        "aiProvider.model.custom.\(destination?.absoluteString ?? "").\(model.rawValue)"
    }

    static func isGeminiModelID(_ id: String) -> Bool {
        id.range(of: #"^([a-z0-9_.-]+/)?gemini-[a-z0-9_.-]+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

}
