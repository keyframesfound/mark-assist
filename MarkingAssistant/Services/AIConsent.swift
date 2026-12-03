import Foundation

enum AIConsent {
    private static func key(for connection: AIProviderSettings.Connection, destination: URL?) -> String? {
        guard let destination else { return nil }
        switch connection {
        case .gemini: return "aiConsent.v2.gemini"
        case .custom: return "aiConsent.v3.custom.\(destination.absoluteString)"
        }
    }

    static var isGranted: Bool {
        let connection = AIProviderSettings.connection
        return isGranted(for: connection, destination: AIProviderSettings.destination(for: connection))
    }

    static func isGranted(for connection: AIProviderSettings.Connection, destination: URL?) -> Bool {
        key(for: connection, destination: destination).map { UserDefaults.standard.bool(forKey: $0) } ?? false
    }

    static func grant(
        for connection: AIProviderSettings.Connection = AIProviderSettings.connection,
        destination: URL? = nil
    ) {
        guard let key = key(for: connection, destination: destination ?? AIProviderSettings.destination(for: connection))
        else { return }
        UserDefaults.standard.set(true, forKey: key)
    }

    static func revoke(
        for connection: AIProviderSettings.Connection = AIProviderSettings.connection,
        destination: URL? = nil
    ) {
        guard let key = key(for: connection, destination: destination ?? AIProviderSettings.destination(for: connection))
        else { return }
        UserDefaults.standard.removeObject(forKey: key)
    }
}
