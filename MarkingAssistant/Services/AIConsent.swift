import Foundation

/// Records the teacher's decision to send papers to the third-party AI
/// service. Kept in UserDefaults so the marking queue can read it without a
/// hop to the main actor.
///
/// Consent is per provider: agreeing to DeepSeek says nothing about sending
/// the same pages to Google. The v1 grant predates the choice, when DeepSeek
/// was the only service, so it counts as a DeepSeek grant and nothing else.
enum AIConsent {
    /// The defaults key is versioned on purpose. Consent covers one specific
    /// disclosure — these page images and this text going to this provider.
    /// If that ever changes materially (a different payload, a different
    /// purpose), bump this and every teacher is asked again instead of
    /// silently inheriting an older agreement.
    static let version = 2
    static let legacyVersion = 1

    private static var legacyKey: String { "aiConsent.v\(legacyVersion)" }
    private static func key(for provider: AIProviderID) -> String {
        "aiConsent.v\(version).\(provider.rawValue)"
    }

    static var isGranted: Bool { isGranted(for: AIProviderSettings.activeProvider) }

    static func isGranted(for provider: AIProviderID) -> Bool {
        if UserDefaults.standard.bool(forKey: key(for: provider)) { return true }
        // DeepSeek was the only provider when v1 was granted.
        return provider == .deepseek && UserDefaults.standard.bool(forKey: legacyKey)
    }

    static func grant() { grant(for: AIProviderSettings.activeProvider) }

    static func grant(for provider: AIProviderID) {
        UserDefaults.standard.set(true, forKey: key(for: provider))
    }

    static func revoke() { revoke(for: AIProviderSettings.activeProvider) }

    static func revoke(for provider: AIProviderID) {
        UserDefaults.standard.removeObject(forKey: key(for: provider))
        // Turning DeepSeek off must also clear the older grant, or the row
        // would stay "Agreed" and the queue would keep sending.
        if provider == .deepseek {
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
    }
}
