// SPDX-License-Identifier: MIT
//
// Builds and validates native Google and Microsoft OAuth flows, exchanges authorization and refresh grants, and stores credentials.
// Browser presentation belongs to `OAuthPresenter`; account persistence and Gmail requests remain engine responsibilities.

import AppAuth
import Foundation
import Security

actor NativeOAuthClient {
    private typealias RefreshFlight = OAuthRefreshFlightRegistry<Task<String, Error>>.Entry

    private let graphTransport: any GmailHTTPTransport
    private let tokenStore: any MailCredentialStore
    private let configuration: Configuration
    private let exchange: @Sendable (OIDTokenRequest) async throws -> OIDTokenResponse
    private let accountLifecycle: AccountLifecycleBarrier
    private var pending: (request: OIDAuthorizationRequest, grant: GoogleMailboxAccess)?
    private var refreshFlights = OAuthRefreshFlightRegistry<Task<String, Error>>()
    private var nextRefreshFlightToken: UInt64 = 0

    init(
        tokenStore: any MailCredentialStore = OAuthTokenStore(),
        graphTransport: any GmailHTTPTransport = URLSessionGmailHTTPTransport(),
        configuration: Configuration = .live(),
        accountLifecycle: AccountLifecycleBarrier = AccountLifecycleBarrier(),
        exchange: @escaping @Sendable (OIDTokenRequest) async throws -> OIDTokenResponse = { request in
            try await NativeOAuthClient.liveExchange(request)
        }
    ) {
        self.graphTransport = graphTransport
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

    func graphBearer(email: String, force: Bool) async throws -> String {
        guard try access(for: email).isMicrosoft else { throw NativeOAuthClientError.accountMismatch }
        if !force, let cached = try? tokenStore.accessTokenLookup(email: email), !cached.needsRefresh {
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
        #if SWIFTMAIL_WINDOW_SAMPLE
        throw NativeOAuthClientError.accountUnavailable
        #else
        let grant = try access ?? GoogleMailboxAccess(clientID: resolvedClientID(), calendarAccess: true)
        guard grant.isValid else { throw NativeOAuthClientError.missingClientID }
        if grant.isMicrosoft {
            let request = Self.microsoftRequest(grant)
            pending = (request, grant)
            return OAuthRequest(authURL: request.authorizationRequestURL().absoluteString,
                                callbackScheme: Self.microsoftScheme)
        }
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

    func finishOAuth(callbackURL: String, accounts: [Account] = []) async throws -> Account {
        try await finishOAuth(callbackURL: callbackURL, expectedAccountID: nil, accounts: accounts)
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
        accounts: [Account] = [],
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

        guard let accessToken = tokenResponse.accessToken, let refreshToken = tokenResponse.refreshToken else {
            throw NativeOAuthClientError.missingTokenPayload
        }
        let account: Account
        if grant.isMicrosoft {
            account = try await Self.microsoftAccount(accessToken, grant: grant, scopes: tokenResponse.scope,
                                                       transport: graphTransport)
        } else {
            account = try Self.googleAccount(tokenResponse, grant: grant, request: request)
        }
        let email = account.email
        guard expectedAccountID == nil || expectedAccountID == account.id,
              !accounts.contains(where: { $0.email.lowercased() == email.lowercased() && $0.id != account.id })
        else { throw NativeOAuthClientError.accountMismatch }
        try register(account, pair: OAuthTokenPair(accessToken: accessToken, refreshToken: refreshToken),
                     expires: tokenResponse.accessTokenExpirationDate, grant: grant, beforeTokenStore: beforeTokenStore)
        return account
    }

    private func register(_ account: Account, pair: OAuthTokenPair, expires: Date?, grant: MailboxAccess,
                          beforeTokenStore: @Sendable (String) throws -> Void) throws {
        let email = account.email
        do {
            try beforeTokenStore(email)
        } catch {
            throw NativeOAuthClientError.credentialRegistrationFailed
        }

        do {
            try tokenStore.store(pair, email: email, accessTokenExpiresAt: expires, grant: grant)
            // A late refresh from the previous project must never replace this grant.
            let key = Self.normalizedAccount(email)
            refreshFlights[key]?.value.cancel()
            refreshFlights[key] = nil
        } catch {
            throw NativeOAuthClientError.tokenStoreFailed
        }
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
        let service = grant.isMicrosoft ? Self.microsoftEndpoints : OIDServiceConfiguration(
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
}
