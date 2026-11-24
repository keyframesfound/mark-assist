import Foundation

/// Records the teacher's decision to send papers to the third-party AI
/// service. Kept in UserDefaults so the marking queue can read it without a
/// hop to the main actor.
enum AIConsent {
    /// The defaults key is versioned on purpose. Consent covers one specific
    /// disclosure — these page images and this text going to this provider.
    /// If that ever changes materially (a different payload, a different
    /// provider, a different purpose), bump this and every teacher is asked
    /// again instead of silently inheriting an older agreement.
    static let version = 1

    private static var key: String { "aiConsent.v\(version)" }

    static var isGranted: Bool { UserDefaults.standard.bool(forKey: key) }

    static func grant() { UserDefaults.standard.set(true, forKey: key) }

    static func revoke() { UserDefaults.standard.removeObject(forKey: key) }
}
