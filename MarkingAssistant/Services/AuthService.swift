import AppAuth
import Security
import SwiftUI

/// Google OAuth via AppAuth. Authorization runs in **Safari** (external
/// browser) and returns through the app's URL scheme, so the login page is
/// always fully interactive — unlike an in-app authentication sheet.
@MainActor
final class AuthService: ObservableObject {
    static let shared = AuthService()

    @Published private(set) var authState: OIDAuthState?
    @Published private(set) var configurationError: String?
    @Published private(set) var isMockSignedIn = false

    let clientID: String?
    private let redirectURI: URL?
    private var currentFlow: OIDExternalUserAgentSession?

    /// Full Drive, not `drive.file`: the marked PDFs are written into a folder
    /// the teacher picked, and `drive.file` only grants access to files the
    /// app itself created or the user opened with Google Picker. Writes into a
    /// folder selected in-app therefore failed with HTTP 403.
    private static let driveScope = "https://www.googleapis.com/auth/drive"
    private let scopes = [
        "openid",
        "email",
        "profile",
        "https://www.googleapis.com/auth/drive",
    ]

    private static let keychainService = "com.markassist.MarkingAssistant.oauth"
    private static let keychainAccount = "authState"

    init() {
        if ProcessInfo.processInfo.arguments.contains("-mockDrive") {
            clientID = nil
            redirectURI = nil
            return
        }
        guard
            let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
            let plist = NSDictionary(contentsOf: url),
            let rawClientID = plist["CLIENT_ID"] as? String,
            !rawClientID.isEmpty,
            !rawClientID.contains("PASTE"),
            let reversed = plist["REVERSED_CLIENT_ID"] as? String,
            !reversed.isEmpty
        else {
            clientID = nil
            redirectURI = nil
            return
        }
        clientID = rawClientID
        redirectURI = URL(string: "\(reversed):/oauthredirect")
        authState = Self.loadAuthState()
        // A token granted before write access was requested can read Drive but
        // not create anything in it. Drop it so the next sign-in consents to
        // the write scope instead of failing every export with a 403.
        if let state = authState,
           !(state.scope ?? "").split(separator: " ").contains(Substring(Self.driveScope)) {
            Self.deleteAuthState()
            authState = nil
        }
    }

    var isSignedIn: Bool { isMockSignedIn || authState?.isAuthorized == true }

    var isDriveAvailable: Bool { clientID != nil || isMockSignedIn }

    var email: String? {
        if isMockSignedIn { return "teacher@ssc.edu.hk" }
        guard let token = authState?.lastTokenResponse?.idToken
            ?? authState?.lastAuthorizationResponse.idToken else { return nil }
        return Self.email(fromJWT: token)
    }

    /// Whether the connected account is on the school's domain.
    ///
    /// This is a label, not a permission: the app works with any Google
    /// account, because each teacher uses their own Drive and their own AI key.
    /// If that ever changes, change it here and delete the misleading name.
    var domainIsAllowed: Bool {
        guard let email else { return false }
        return email.hasSuffix("@ssc.edu.hk")
    }

    func signIn() async throws {
        if ProcessInfo.processInfo.arguments.contains("-mockDrive") {
            isMockSignedIn = true
            MAHaptic.fire(.success)
            return
        }
        guard let clientID, let redirectURI else {
            throw AuthError.notConfigured
        }
        guard Self.signInPresenter() != nil else {
            throw AuthError.noWindow
        }

        let configuration = OIDServiceConfiguration(
            authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!
        )
        let request = try OIDAuthorizationRequest(
            configuration: configuration,
            clientId: clientID,
            scopes: scopes,
            redirectURL: redirectURI,
            responseType: OIDResponseTypeCode,
            additionalParameters: nil
        )

        let state: OIDAuthState = try await withCheckedThrowingContinuation { continuation in
            let agent = OIDExternalUserAgentIOSCustomBrowser.customBrowserSafari()
            var finished = false

            let finish: (Result<OIDAuthState, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }

            let callback: OIDAuthorizationCallback = { response, error in
                if let error {
                    finish(.failure(error))
                    return
                }
                guard let response, let tokenRequest = response.tokenExchangeRequest() else {
                    finish(.failure(AuthError.notSignedIn))
                    return
                }
                OIDAuthorizationService.perform(tokenRequest) { tokenResponse, tokenError in
                    if let tokenError {
                        finish(.failure(tokenError))
                    } else if let tokenResponse {
                        finish(.success(OIDAuthState(
                            authorizationResponse: response,
                            tokenResponse: tokenResponse
                        )))
                    } else {
                        finish(.failure(AuthError.notSignedIn))
                    }
                }
            }

            currentFlow = OIDAuthorizationService.present(
                request,
                externalUserAgent: agent,
                callback: callback
            )
            if currentFlow == nil {
                finish(.failure(AuthError.noWindow))
            }
        }

        currentFlow = nil
        authState = state
        Self.saveAuthState(state)
        MAHaptic.fire(.success)
    }

    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        guard let currentFlow else { return false }
        do {
            try currentFlow.resumeExternalUserAgentFlow(url)
            self.currentFlow = nil
            return true
        } catch {
            return false
        }
    }

    func signOut() {
        authState = nil
        isMockSignedIn = false
        currentFlow = nil
        Self.deleteAuthState()
    }

    /// App Review walks the product without a school account: this is the same
    /// trusted state `-mockDrive` sets, with no token and no network.
    func enterDemo() {
        isMockSignedIn = true
    }

    func exitDemo() {
        isMockSignedIn = false
    }

    /// Fresh access token for Drive REST calls.
    func accessToken() async throws -> String {
        if isMockSignedIn { return "mock-token" }
        guard let authState else { throw AuthError.notSignedIn }
        return try await withCheckedThrowingContinuation { continuation in
            authState.performAction { accessToken, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let accessToken, !accessToken.isEmpty {
                    continuation.resume(returning: accessToken)
                } else {
                    continuation.resume(throwing: AuthError.notSignedIn)
                }
            }
        }
    }

    static func isUserCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        let text = nsError.localizedDescription.lowercased()
        return text.contains("cancel") || text.contains("user canceled")
    }

    // MARK: - Presentation anchor

    private static func signInPresenter() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        if let presented = root.presentedViewController {
            return topViewController(presented)
        }
        return root
    }

    private static func topViewController(_ base: UIViewController) -> UIViewController {
        if let nav = base as? UINavigationController, let visible = nav.visibleViewController {
            return topViewController(visible)
        }
        if let tab = base as? UITabBarController, let selected = tab.selectedViewController {
            return topViewController(selected)
        }
        if let presented = base.presentedViewController {
            return topViewController(presented)
        }
        return base
    }

    // MARK: - Keychain persistence

    private static func keychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
    }

    private static func saveAuthState(_ state: OIDAuthState) {
        guard let data = try? NSKeyedArchiver.archivedData(
            withRootObject: state,
            requiringSecureCoding: true
        ) else { return }
        var query = keychainQuery()
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func loadAuthState() -> OIDAuthState? {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard
            SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data,
            let state = try? NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: data)
        else { return nil }
        return state
    }

    private static func deleteAuthState() {
        SecItemDelete(keychainQuery() as CFDictionary)
    }

    // MARK: - ID token

    private static func email(fromJWT token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard
            let data = Data(base64Encoded: payload),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json["email"] as? String
    }

    enum AuthError: LocalizedError {
        case notConfigured
        case notSignedIn
        case noWindow

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                "Google Sign-In is not configured. Add GoogleService-Info.plist with the school OAuth client."
            case .notSignedIn:
                "Not signed in to Google."
            case .noWindow:
                "Sign-in could not open the Google page."
            }
        }
    }
}
