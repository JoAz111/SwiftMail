// SPDX-License-Identifier: MIT
//
// Builds and validates Google's native OAuth flow, exchanges authorization and refresh grants, and stores credentials.
// Browser presentation belongs to `OAuthPresenter`; account persistence and Gmail requests remain engine responsibilities.

import AppAuth
import Foundation
import Security

actor NativeOAuthClient {
    private typealias RefreshFlight = OAuthRefreshFlightRegistry<Task<String, Error>>.Entry

    struct Configuration: Sendable {
        private static let defaultScopes = [
            "https://www.googleapis.com/auth/gmail.modify",
            "https://www.googleapis.com/auth/gmail.send",
            "https://www.googleapis.com/auth/gmail.settings.basic",
            "openid",
            "email",
            "profile",
        ]

        var clientID: String?
        var authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
        var scopes: [String]
        var redirectPath = "/oauth2redirect"
        var legacyCallbackScheme = "dev.zenmail.app"

        init(
            clientID: String?,
            authorizationEndpoint: URL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL = URL(string: "https://oauth2.googleapis.com/token")!,
            scopes: [String] = Self.defaultScopes,
            redirectPath: String = "/oauth2redirect",
            legacyCallbackScheme: String = "dev.zenmail.app"
        ) {
            self.clientID = clientID
            self.authorizationEndpoint = authorizationEndpoint
            self.tokenEndpoint = tokenEndpoint
            self.scopes = scopes
            self.redirectPath = redirectPath
            self.legacyCallbackScheme = legacyCallbackScheme
        }

        static func live(
            environment: [String: String] = ProcessInfo.processInfo.environment,
            bundleInfo: [String: Any]? = Bundle.main.infoDictionary
        ) -> Self {
            Self(
                clientID: environment["ZENMAIL_CLIENT_ID"]
                    ?? environment["ZENMAIL_DEV_CLIENT_ID"]
                    ?? bundledClientID(from: bundleInfo)
            )
        }

        static func bundledClientID(from bundleInfo: [String: Any]?) -> String? {
            guard let urlTypes = bundleInfo?["CFBundleURLTypes"] as? [[String: Any]] else {
                return nil
            }
            for urlType in urlTypes {
                guard let schemes = urlType["CFBundleURLSchemes"] as? [String] else { continue }
                for scheme in schemes {
                    if let clientID = clientID(fromCallbackScheme: scheme) {
                        return clientID
                    }
                }
            }
            return nil
        }

        private static func clientID(fromCallbackScheme scheme: String) -> String? {
            let prefix = "com.googleusercontent.apps."
            guard scheme.hasPrefix(prefix) else { return nil }
            let clientPrefix = scheme.dropFirst(prefix.count)
            guard !clientPrefix.isEmpty else { return nil }
            return "\(clientPrefix).apps.googleusercontent.com"
        }
    }

    private let tokenStore: any MailCredentialStore
    private let configuration: Configuration
    private let exchange: @Sendable (OIDTokenRequest) async throws -> OIDTokenResponse
    private let accountLifecycle: AccountLifecycleBarrier
    private var pending: (request: OIDAuthorizationRequest, grant: GoogleMailboxAccess)?
    private var refreshFlights = OAuthRefreshFlightRegistry<Task<String, Error>>()
    private var nextRefreshFlightToken: UInt64 = 0

    init(
        tokenStore: any MailCredentialStore = OAuthTokenStore(),
        configuration: Configuration = .live(),
        accountLifecycle: AccountLifecycleBarrier = AccountLifecycleBarrier(),
        exchange: @escaping @Sendable (OIDTokenRequest) async throws -> OIDTokenResponse = { request in
            try await NativeOAuthClient.liveExchange(request)
        }
    ) {
        self.tokenStore = tokenStore
        self.configuration = configuration
        self.accountLifecycle = accountLifecycle
        self.exchange = exchange
    }

    func access(for email: String) throws -> GoogleMailboxAccess {
        do {
            if let stored = try tokenStore.refreshCredential(email: email).access { return stored }
        } catch OAuthTokenStoreError.keychain(errSecItemNotFound) {
            // Allow reconnecting an account whose credentials were deleted.
        }
        return GoogleMailboxAccess(clientID: configuration.clientID ?? "")
    }

    func idleBearer(email: String, forceRefresh: Bool) async throws -> String? {
        guard try tokenStore.refreshCredential(email: email).access?.idleEnabled == true else { return nil }
        if !forceRefresh, let cached = try? tokenStore.accessTokenLookup(email: email), !cached.needsRefresh {
            return cached.token
        }
        return try await refreshAccessToken(email: email)
    }

    func calendarBearer(email: String, forceRefresh: Bool) async throws -> String {
        guard try access(for: email).calendarEnabled else { throw ScheduleError.disconnected }
        if !forceRefresh, let cached = try? tokenStore.accessTokenLookup(email: email), !cached.needsRefresh {
            return cached.token
        }
        return try await refreshAccessToken(email: email)
    }

    func startOAuth(access: GoogleMailboxAccess? = nil) throws -> OAuthRequest {
        #if ZENMAIL_WINDOW_SAMPLE
        throw NativeOAuthClientError.accountUnavailable
        #else
        let grant = try access ?? GoogleMailboxAccess(clientID: resolvedClientID())
        guard grant.isValid else { throw NativeOAuthClientError.missingClientID }
        let clientID = grant.clientID
        var scopes = configuration.scopes
        if grant.idleEnabled {
            scopes.removeAll { $0 == "https://www.googleapis.com/auth/gmail.modify"
                || $0 == "https://www.googleapis.com/auth/gmail.send" }
            scopes.append(GoogleMailboxAccess.fullMail)
        }
        if grant.calendarEnabled { scopes += GoogleMailboxAccess.calendarScopes }
        let callbackScheme = derivedCallbackScheme(for: clientID) ?? configuration.legacyCallbackScheme
        let redirectURL = URL(string: "\(callbackScheme):\(configuration.redirectPath)")!
        let service = OIDServiceConfiguration(
            authorizationEndpoint: configuration.authorizationEndpoint,
            tokenEndpoint: configuration.tokenEndpoint
        )
        let request = OIDAuthorizationRequest(
            configuration: service,
            clientId: clientID,
            scopes: scopes,
            redirectURL: redirectURL,
            responseType: "code",
            additionalParameters: [
                "access_type": "offline",
                "prompt": "consent",
            ]
        )
        pending = (request, grant)
        return OAuthRequest(
            authURL: request.authorizationRequestURL().absoluteString,
            callbackScheme: callbackScheme
        )
        #endif
    }

    func finishOAuth(callbackURL: String) async throws -> Account {
        try await finishOAuth(callbackURL: callbackURL, expectedAccountID: nil)
    }

    func finishReconnectOAuth(
        callbackURL: String,
        expectedAccountID: Account.ID,
        beforeTokenStore: @Sendable (String) throws -> Void = { _ in }
    ) async throws -> Account {
        try await finishOAuth(
            callbackURL: callbackURL,
            expectedAccountID: expectedAccountID,
            beforeTokenStore: beforeTokenStore
        )
    }

    private func finishOAuth(
        callbackURL: String,
        expectedAccountID: Account.ID?,
        beforeTokenStore: @Sendable (String) throws -> Void = { _ in }
    ) async throws -> Account {
        guard let (request, grant) = pending else {
            throw NativeOAuthClientError.oauthNotStarted
        }
        pending = nil

        let callback = try parsedCallbackURL(callbackURL)
        guard matchesExpectedRedirect(callbackURL, callback: callback, expected: request.redirectURL) else {
            throw NativeOAuthClientError.invalidCallback
        }
        let queryItems = try parsedQueryItems(from: callback)
        if queryItems["error"] != nil {
            throw NativeOAuthClientError.oauthDenied
        }
        guard queryItems["state"] == request.state else {
            throw NativeOAuthClientError.stateMismatch
        }
        guard let code = queryItems["code"], !code.isEmpty else {
            throw NativeOAuthClientError.invalidCallback
        }

        let response = OIDAuthorizationResponse(
            request: request,
            parameters: [
                "code": code as NSString,
                "state": (request.state ?? "") as NSString,
            ]
        )
        guard let tokenRequest = response.tokenExchangeRequest() else {
            throw NativeOAuthClientError.invalidCallback
        }

        let tokenResponse: OIDTokenResponse
        do {
            tokenResponse = try await exchange(tokenRequest)
        } catch {
            throw NativeOAuthClientError.tokenExchangeFailed(Self.redactedTokenExchangeError(error))
        }

        guard
            let accessToken = tokenResponse.accessToken,
            let refreshToken = tokenResponse.refreshToken,
            let idTokenString = tokenResponse.idToken
        else {
            throw NativeOAuthClientError.missingTokenPayload
        }
        guard let idToken = OIDIDToken(idTokenString: idTokenString) else {
            throw NativeOAuthClientError.invalidIdentityToken
        }
        try Self.validateIDTokenClaims(idToken, clientID: grant.clientID)
        // OAuth allows omission of scope when all requested scopes were granted.
        if grant.idleEnabled, let granted = tokenResponse.scope,
           !granted.split(separator: " ").contains(Substring(GoogleMailboxAccess.fullMail)) {
            throw NativeOAuthClientError.oauthDenied
        }
        if grant.calendarEnabled, let granted = tokenResponse.scope {
            // A partial reconnect must not replace a working mail grant.
            let required = (request.scope ?? "").split(separator: " ").filter { $0.hasPrefix("https://") }
            guard Set(granted.split(separator: " ")).isSuperset(of: required) else {
                throw NativeOAuthClientError.oauthDenied
            }
        }
        guard let email = idToken.claims["email"] as? String, !email.isEmpty else {
            throw NativeOAuthClientError.missingIdentity
        }
        let displayName = idToken.claims["name"] as? String
        let subject = (idToken.claims["sub"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let accountID = subject ?? email.lowercased()
        if let expectedAccountID, subject != expectedAccountID {
            throw NativeOAuthClientError.accountMismatch
        }

        do {
            try beforeTokenStore(email)
        } catch {
            throw NativeOAuthClientError.credentialRegistrationFailed
        }

        do {
            try tokenStore.store(
                OAuthTokenPair(
                    accessToken: accessToken,
                    refreshToken: refreshToken
                ),
                email: email,
                accessTokenExpiresAt: tokenResponse.accessTokenExpirationDate,
                grant: grant
            )
            // A late refresh from the previous project must never replace this grant.
            let key = Self.normalizedAccount(email)
            refreshFlights[key]?.value.cancel()
            refreshFlights[key] = nil
        } catch {
            throw NativeOAuthClientError.tokenStoreFailed
        }

        return Account(id: accountID, email: email, displayName: displayName, avatarColor: "#505058")
    }

    func refreshAccessToken(email: String) async throws -> String {
        let account = Self.normalizedAccount(email)
        let lease: AccountLifecycleBarrier.Lease
        do {
            lease = try await accountLifecycle.acquire(email: account)
        } catch {
            throw NativeOAuthClientError.accountUnavailable
        }
        do {
            let value = try await refreshAccessToken(account: account, lease: lease)
            await accountLifecycle.release(lease)
            return value
        } catch {
            await accountLifecycle.release(lease)
            throw error
        }
    }

    private func refreshAccessToken(
        account: String,
        lease: AccountLifecycleBarrier.Lease
    ) async throws -> String {
        if let flight = refreshFlights[account] {
            return try await result(of: flight, account: account)
        }

        nextRefreshFlightToken += 1
        let token = nextRefreshFlightToken
        // An unstructured task is owned by the actor, so cancelling one waiter
        // cannot cancel refresh work that another waiter still needs.
        let task = Task {
            try await performRefresh(account: account, lease: lease)
        }
        let flight = RefreshFlight(token: token, value: task)
        refreshFlights[account] = flight

        return try await result(of: flight, account: account)
    }

    private func performRefresh(
        account: String,
        lease: AccountLifecycleBarrier.Lease
    ) async throws -> String {
        try Task.checkCancellation()
        let existing = try tokenStore.refreshCredential(email: account)
        let grant = try existing.access ?? GoogleMailboxAccess(clientID: resolvedClientID())
        guard grant.isValid else { throw NativeOAuthClientError.missingClientID }
        let clientID = grant.clientID
        let service = OIDServiceConfiguration(
            authorizationEndpoint: configuration.authorizationEndpoint,
            tokenEndpoint: configuration.tokenEndpoint
        )
        let request = OIDTokenRequest(
            configuration: service,
            grantType: OIDGrantTypeRefreshToken,
            authorizationCode: nil,
            redirectURL: nil,
            clientID: clientID,
            clientSecret: nil,
            scope: nil,
            refreshToken: existing.token,
            codeVerifier: nil,
            additionalParameters: nil
        )

        let response: OIDTokenResponse
        do {
            response = try await exchange(request)
        } catch {
            try Task.checkCancellation()
            if Self.isPermanentRefreshRejection(error) {
                throw NativeOAuthClientError.reauthenticationRequired
            }
            throw NativeOAuthClientError.tokenExchangeFailed(Self.redactedTokenExchangeError(error))
        }

        guard let fresh = response.accessToken else {
            throw NativeOAuthClientError.missingTokenPayload
        }

        do {
            try await accountLifecycle.validate(lease)
        } catch {
            throw NativeOAuthClientError.accountUnavailable
        }

        try Task.checkCancellation()
        do {
            try tokenStore.store(
                OAuthTokenPair(accessToken: fresh, refreshToken: response.refreshToken ?? existing.token),
                email: account,
                accessTokenExpiresAt: response.accessTokenExpirationDate,
                grant: grant
            )
        } catch {
            throw NativeOAuthClientError.tokenStoreFailed
        }

        return fresh
    }

    private func clearRefreshFlight(account: String, token: UInt64) {
        refreshFlights.clear(account: account, completingToken: token)
    }

    private func result(of flight: RefreshFlight, account: String) async throws -> String {
        // A late waiter may resume after a newer flight starts; the token check
        // prevents that waiter from clearing the replacement.
        defer { clearRefreshFlight(account: account, token: flight.token) }
        return try await flight.value.value
    }

    private static func normalizedAccount(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func debugPendingState() throws -> String {
        guard let state = pending?.request.state else {
            throw NativeOAuthClientError.oauthNotStarted
        }
        return state
    }

    private func resolvedClientID() throws -> String {
        try Self.resolvedClientID(configuration: configuration)
    }

    private static func resolvedClientID(configuration: Configuration) throws -> String {
        guard let clientID = configuration.clientID?.trimmingCharacters(in: .whitespacesAndNewlines), !clientID.isEmpty else {
            throw NativeOAuthClientError.missingClientID
        }
        return clientID
    }

    private func derivedCallbackScheme(for clientID: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else { return nil }
        let prefix = clientID.dropLast(suffix.count)
        guard !prefix.isEmpty else { return nil }
        return "com.googleusercontent.apps.\(prefix)"
    }

    private func parsedCallbackURL(_ callbackURL: String) throws -> URL {
        guard let url = URL(string: callbackURL) else {
            throw NativeOAuthClientError.invalidCallback
        }
        return url
    }

    private func matchesExpectedRedirect(_ rawCallbackURL: String, callback: URL, expected: URL?) -> Bool {
        guard
            let expected,
            let callbackComponents = URLComponents(url: callback, resolvingAgainstBaseURL: false),
            let expectedComponents = URLComponents(url: expected, resolvingAgainstBaseURL: false),
            callbackComponents.scheme?.lowercased() == expectedComponents.scheme?.lowercased(),
            callbackComponents.path == expectedComponents.path
        else {
            return false
        }

        guard callbackComponents.host == nil,
              callbackComponents.user == nil,
              callbackComponents.password == nil,
              callbackComponents.port == nil else {
            return false
        }

        let schemePrefix = "\(expected.scheme?.lowercased() ?? ""):"
        guard rawCallbackURL.lowercased().hasPrefix(schemePrefix) else {
            return false
        }
        let suffix = rawCallbackURL.dropFirst(schemePrefix.count)
        return !suffix.hasPrefix("//")
    }

    private func parsedQueryItems(from callback: URL) throws -> [String: String] {
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
            throw NativeOAuthClientError.invalidCallback
        }

        var queryItems: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if queryItems.updateValue(item.value ?? "", forKey: item.name) != nil {
                throw NativeOAuthClientError.invalidCallback
            }
        }
        return queryItems
    }

    private static func validateIDTokenClaims(
        _ idToken: OIDIDToken,
        clientID: String,
        minimumRemainingLifetime: TimeInterval = 0
    ) throws {
        let claims = idToken.claims
        guard let issuer = claims["iss"] as? String,
              issuer == "https://accounts.google.com" || issuer == "accounts.google.com",
              audienceMatches(claims["aud"], clientID: clientID),
              let expiry = numericDate(claims["exp"]),
              expiry > Date().addingTimeInterval(minimumRemainingLifetime).timeIntervalSince1970
        else {
            throw NativeOAuthClientError.invalidIdentityToken
        }
    }

    private static func audienceMatches(_ value: Any?, clientID: String) -> Bool {
        if let audience = value as? String {
            return audience == clientID
        }
        if let audiences = value as? [String] {
            return audiences.contains(clientID)
        }
        if let audiences = value as? [Any] {
            return audiences.contains { ($0 as? String) == clientID }
        }
        return false
    }

    private static func numericDate(_ value: Any?) -> TimeInterval? {
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            return TimeInterval(string)
        }
        return nil
    }

    private static func liveExchange(_ request: OIDTokenRequest) async throws -> OIDTokenResponse {
        try await withCheckedThrowingContinuation { continuation in
            OIDAuthorizationService.perform(request) { response, error in
                if let response {
                    continuation.resume(returning: response)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: NativeOAuthClientError.tokenExchangeFailed("unknown error"))
                }
            }
        }
    }

    private static func redactedTokenExchangeError(_ error: Error) -> String {
        let nsError = error as NSError
        var parts = [nsError.localizedDescription]
        if let response = nsError.userInfo[OIDOAuthErrorResponseErrorKey] as? [String: Any] {
            if let code = response[OIDOAuthErrorFieldError] {
                parts.append(String(describing: code))
            }
            if let description = response[OIDOAuthErrorFieldErrorDescription] {
                parts.append(String(describing: description))
            }
        }
        return redactOAuthSecrets(parts.joined(separator: " "))
    }

    private static func isPermanentRefreshRejection(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard
            nsError.domain == OIDOAuthTokenErrorDomain,
            let response = nsError.userInfo[OIDOAuthErrorResponseErrorKey] as? [String: Any],
            let code = response[OIDOAuthErrorFieldError] as? String
        else {
            return false
        }
        return code == "invalid_grant" || code == "unauthorized_client"
    }

    private static func redactOAuthSecrets(_ message: String) -> String {
        var redacted = message
        for key in ["access_token", "refresh_token", "id_token"] {
            redacted = redacted.replacingOccurrences(
                of: #""\#(key)"\s*:\s*"[^"]+""#,
                with: #""\#(key)":"REDACTED""#,
                options: .regularExpression
            )
        }
        return redacted
    }
}

struct OAuthRefreshFlightRegistry<Value> {
    struct Entry {
        let token: UInt64
        let value: Value
    }

    private var entries: [String: Entry] = [:]

    subscript(account: String) -> Entry? {
        get { entries[account] }
        set { entries[account] = newValue }
    }

    mutating func clear(account: String, completingToken: UInt64) {
        guard entries[account]?.token == completingToken else { return }
        entries[account] = nil
    }
}

enum NativeOAuthClientError: Error, Equatable {
    case missingClientID
    case oauthNotStarted
    case invalidCallback
    case oauthDenied
    case stateMismatch
    case tokenExchangeFailed(String)
    case reauthenticationRequired
    case accountMismatch
    case missingTokenPayload
    case invalidIdentityToken
    case missingIdentity
    case tokenStoreFailed
    case accountUnavailable
    case credentialRegistrationFailed
}

extension NativeOAuthClientError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingClientID:
            "Enter the Google OAuth client ID for this account."
        case .oauthNotStarted:
            "OAuth finish called without a pending start."
        case .invalidCallback:
            "OAuth callback was invalid."
        case .oauthDenied:
            "OAuth authorization was denied."
        case .stateMismatch:
            "OAuth callback state did not match the pending request."
        case .tokenExchangeFailed(let details):
            "OAuth token exchange failed: \(details)"
        case .reauthenticationRequired:
            "Google authorization must be renewed."
        case .accountMismatch:
            "The authorized Google account did not match."
        case .missingTokenPayload:
            "OAuth token exchange did not return the required tokens."
        case .invalidIdentityToken:
            "OAuth identity token was invalid."
        case .missingIdentity:
            "OAuth identity token did not include an email."
        case .tokenStoreFailed:
            "OAuth tokens could not be stored securely."
        case .accountUnavailable:
            "The account is no longer available."
        case .credentialRegistrationFailed:
            "Credential cleanup registration could not be persisted."
        }
    }
}
