import Foundation

/// How the marking queue treats the provider when it pushes back.
///
/// The queue used to send two papers at a time and turn every non-2xx reply
/// into a permanent failure — a burst that tripped a rate limit left a class
/// half-marked, each dead paper saying "check Settings". These three small
/// types are the policy that fixes that: how many papers are in flight, which
/// errors are worth waiting out, and what to tell the teacher when one isn't.
enum MarkingConcurrency {
    /// Papers in flight at once. Four is the practical ceiling for an
    /// image-heavy request: each paper uploads every page as base64 (~176 KB
    /// per page) and asks for up to 32k tokens of marking JSON back, so a
    /// bigger burst mostly buys provider rate limiting rather than speed.
    static let defaultValue = 4

    /// Tunable without a rebuild — `-markingConcurrency 6` on the command
    /// line, or a defaults write. Clamped to something a provider can serve.
    static var limit: Int {
        let stored = UserDefaults.standard.integer(forKey: "markingConcurrency")
        let requested = stored == 0 ? defaultValue : stored
        return min(max(requested, 1), 8)
    }
}

/// Which provider replies are worth another attempt.
enum ProviderRetryPolicy {
    /// Total attempts, including the first.
    static let maxAttempts = 4

    /// 429 is "slow down"; 5xx is "we broke". Everything else — a bad key, no
    /// credit, a rejected image, malformed output — will fail the same way
    /// however many times it is sent.
    static func isRetryable(status: Int) -> Bool {
        status == 429 || (500...599).contains(status)
    }

    /// Exponential backoff, capped, with caller-supplied jitter so a burst of
    /// papers doesn't retry in lockstep.
    static func delay(forAttempt attempt: Int, jitter: Double = 0) -> TimeInterval {
        let step = max(attempt - 1, 0)
        return min(0.5 * pow(2, Double(step)), 8) + max(jitter, 0)
    }

    /// Timeouts, dropped connections and DNS failures are all worth retrying;
    /// a cancelled task is not.
    static func isRetryable(urlError: Error) -> Bool {
        guard let error = urlError as? URLError else { return false }
        switch error.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .notConnectedToInternet, .dnsLookupFailed, .resourceUnavailable,
             .internationalRoamingOff, .callIsActive, .dataNotAllowed:
            return true
        default:
            return false
        }
    }
}

/// Turns a marking failure into something a teacher can act on.
///
/// One message for every failure is worse than none: "check Settings" is
/// actively wrong when the account is out of credit and the settings are fine.
enum MarkingFailure {
    static let fallback = "The AI provider could not mark this paper. Try again."

    static func describe(_ error: Error?) -> String {
        guard let error else { return fallback }
        guard let provider = error as? ProviderError else {
            if ProviderRetryPolicy.isRetryable(urlError: error) {
                return "Couldn't reach the AI provider. Check the connection and mark again."
            }
            return fallback
        }
        switch provider {
        case .http(401, _), .http(403, _):
            return "The AI provider rejected your API key. Replace it in Settings → AI Provider."
        case .http(402, _):
            return "The provider account has no credit left. Top it up, then mark again."
        case .http(429, _):
            return "The AI provider is busy. Try marking this paper again in a moment."
        case .http(404, _):
            return "This Gemini model is unavailable for your account. Choose the other model in Settings → AI Provider, then try again."
        case .http(400, _):
            return "The AI provider rejected the request for this paper."
        case .http(let status, _) where (500...599).contains(status):
            return "The AI provider had a problem (server \(status)). Try again shortly."
        case .http(let status, let detail):
            return "AI provider error \(status). \(detail.prefix(120))"
        case .imageRejected:
            return "Gemini could not read a page image. Try importing a fresh PDF, then mark the paper again."
        case .safetyBlocked:
            return "Gemini blocked this response. You can review and mark the paper by hand."
        case .regionUnavailable:
            return provider.localizedDescription
        case .payloadTooLarge, .structuredOutputUnsupported:
            return provider.localizedDescription
        case .badURL, .invalidModel:
            return provider.localizedDescription
        case .badResponse:
            return "The AI provider sent a response the app couldn't read."
        case .outputTruncated:
            return "Gemini ran out of space before finishing. Try a shorter paper or switch models in Settings → AI Provider."
        case .emptyResponse:
            return "The AI provider returned nothing for this paper."
        case .badJSON:
            return "The AI provider's marking came back in an unreadable format."
        case .missingAPIKey:
            return provider.localizedDescription
        case .consentRequired:
            return provider.localizedDescription
        }
    }
}
