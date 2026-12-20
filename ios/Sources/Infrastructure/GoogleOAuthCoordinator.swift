import AuthenticationServices
import Foundation

@MainActor
final class GoogleOAuthCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    typealias PresentationAnchorProvider = @MainActor () -> ASPresentationAnchor?

    private let configuration: GoogleOAuthConfiguration
    private let tokenStore: any GoogleOAuthTokenStoring
    private let session: URLSession
    private let presentationAnchorProvider: PresentationAnchorProvider
    private var activeAuthenticationSession: ASWebAuthenticationSession?
    private var activePresentationAnchor: ASPresentationAnchor?

    init(
        configuration: GoogleOAuthConfiguration,
        tokenStore: any GoogleOAuthTokenStoring,
        session: URLSession = .shared,
        presentationAnchor: @escaping PresentationAnchorProvider
    ) {
        self.configuration = configuration
        self.tokenStore = tokenStore
        self.session = session
        self.presentationAnchorProvider = presentationAnchor
    }

    func signIn(loginHint: String? = nil) async throws -> GoogleOAuthAccount {
        guard activeAuthenticationSession == nil else {
            throw GoogleOAuthError.sessionAlreadyActive
        }
        guard let presentationAnchor = presentationAnchorProvider() else {
            throw GoogleOAuthError.presentationAnchorUnavailable
        }

        let pkce = try GoogleOAuthPKCE.generate()
        let state = try GoogleOAuthRandom.urlSafeString()
        let nonce = try GoogleOAuthRandom.urlSafeString()
        let authorizationURL = try configuration.authorizationURL(
            pkce: pkce,
            state: state,
            nonce: nonce,
            loginHint: loginHint
        )

        activePresentationAnchor = presentationAnchor
        defer {
            activePresentationAnchor = nil
        }
        let callbackURL = try await authenticate(at: authorizationURL)
        let code = try authorizationCode(from: callbackURL, expectedState: state)
        let tokens = try await GoogleOAuthEndpoint.exchangeAuthorizationCode(
            code: code,
            verifier: pkce.verifier,
            configuration: configuration,
            session: session
        )
        let account = try await GoogleOAuthEndpoint.fetchAccount(
            accessToken: tokens.accessToken,
            configuration: configuration,
            session: session
        )
        try await tokenStore.save(tokens, for: account.email)
        return account
    }

    func cancel() {
        activeAuthenticationSession?.cancel()
    }

    func presentationAnchor(
        for session: ASWebAuthenticationSession
    ) -> ASPresentationAnchor {
        guard let activePresentationAnchor else {
            preconditionFailure("Google OAuth presentation was started without an anchor.")
        }
        return activePresentationAnchor
    }

    private func authenticate(at url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let callback = ASWebAuthenticationSession.Callback.customScheme(
                configuration.redirectScheme
            )
            let authenticationSession = ASWebAuthenticationSession(
                url: url,
                callback: callback
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeAuthenticationSession = nil
                    if let authenticationError = error as? ASWebAuthenticationSessionError,
                       authenticationError.code == .canceledLogin {
                        continuation.resume(throwing: GoogleOAuthError.signInCanceled)
                    } else if let error {
                        continuation.resume(
                            throwing: GoogleOAuthError.webAuthenticationFailed(
                                error.localizedDescription
                            )
                        )
                    } else if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else {
                        continuation.resume(throwing: GoogleOAuthError.callbackURLMismatch)
                    }
                }
            }

            authenticationSession.presentationContextProvider = self
            authenticationSession.prefersEphemeralWebBrowserSession = false
            guard authenticationSession.canStart, authenticationSession.start() else {
                continuation.resume(throwing: GoogleOAuthError.sessionCouldNotStart)
                return
            }
            activeAuthenticationSession = authenticationSession
        }
    }

    private func authorizationCode(from callbackURL: URL, expectedState: String) throws -> String {
        guard
            callbackURL.scheme?.caseInsensitiveCompare(configuration.redirectScheme) == .orderedSame,
            callbackURL.path == "/oauth2redirect",
            let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        else {
            throw GoogleOAuthError.callbackURLMismatch
        }

        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard values.updateValue(item.value ?? "", forKey: item.name) == nil else {
                throw GoogleOAuthError.callbackURLMismatch
            }
        }
        if let error = values["error"] {
            throw GoogleOAuthError.authorizationDenied(values["error_description"] ?? error)
        }
        guard values["state"] == expectedState else {
            throw GoogleOAuthError.callbackStateMismatch
        }
        guard let code = values["code"], !code.isEmpty else {
            throw GoogleOAuthError.callbackMissingCode
        }
        return code
    }
}
