// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native OAuth Client Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppAuth
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeOAuthClientTests {
    @Test func startBuildsGoogleAuthURLWithNativeScopesAndDerivedCallbackScheme() async throws {
        let client = NativeOAuthClient(
            tokenStore: makeStore("start"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { _ in
            Issue.record("token exchange should not run during startOAuth")
            throw CancellationError()
        }

        let request = try await client.startOAuth()
        let url = try #require(URL(string: request.authURL))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let queryItems: [URLQueryItem] = components.queryItems ?? []
        let items = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })

        #expect(request.callbackScheme == "com.googleusercontent.apps.123-abc")
        #expect(url.scheme == "https")
        #expect(url.host == "accounts.google.com")
        #expect(url.path == "/o/oauth2/v2/auth")
        #expect(items["client_id"] == "123-abc.apps.googleusercontent.com")
        #expect(items["redirect_uri"] == "com.googleusercontent.apps.123-abc:/oauth2redirect")
        #expect(items["response_type"] == "code")
        #expect(items["access_type"] == "offline")
        #expect(items["prompt"] == "consent")
        let expectedScopes = [
            "https://www.googleapis.com/auth/gmail.modify",
            "https://www.googleapis.com/auth/gmail.send",
            "https://www.googleapis.com/auth/gmail.settings.basic",
            "openid",
            "email",
            "profile",
        ]
        #expect(items["scope"] == expectedScopes.joined(separator: " "))
        #expect(items["state"]?.isEmpty == false)
        #expect(items["code_challenge"]?.isEmpty == false)
        #expect(items["code_challenge_method"] == "S256")
    }

    @Test func liveConfigurationPrefersPublicNativeClientIDOverDesktopDevClientID() {
        let configuration = NativeOAuthClient.Configuration.live(environment: [
            "ZENMAIL_CLIENT_ID": "ios-public.apps.googleusercontent.com",
            "ZENMAIL_DEV_CLIENT_ID": "desktop-dev.apps.googleusercontent.com",
        ], bundleInfo: [
            "CFBundleURLTypes": [[
                "CFBundleURLSchemes": ["com.googleusercontent.apps.bundled-public"],
            ]],
        ])

        #expect(configuration.clientID == "ios-public.apps.googleusercontent.com")
    }

    @Test func liveConfigurationUsesBundleURLSchemeWhenEnvironmentIsAbsent() {
        let configuration = NativeOAuthClient.Configuration.live(environment: [:], bundleInfo: [
            "CFBundleURLTypes": [
                [
                    "CFBundleURLSchemes": ["app.zenmail.native"],
                ],
                [
                    "CFBundleURLSchemes": ["com.googleusercontent.apps.bundle-public"],
                ],
            ],
        ])

        #expect(configuration.clientID == "bundle-public.apps.googleusercontent.com")
    }

    @Test func finishExchangesCallbackStoresTokensUnderLowercasedEmailAndReturnsIdentity() async throws {
        let store = makeStore("finish")
        defer { store.clear(email: "person@example.com") }
        let idToken = makeIDToken(
            email: "Person@Example.com",
            name: "Person Example",
            subject: "google-subject-1"
        )

        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            #expect(tokenRequest.clientID == "123-abc.apps.googleusercontent.com")
            #expect(tokenRequest.clientSecret == nil)
            #expect(tokenRequest.redirectURL?.absoluteString == "com.googleusercontent.apps.123-abc:/oauth2redirect")
            #expect(tokenRequest.authorizationCode == "auth-code-123")
            #expect(tokenRequest.codeVerifier?.isEmpty == false)

            return OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "access-secret",
                    refreshToken: "refresh-secret",
                    idToken: idToken
                )
            )
        }

        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())"

        let account = try await client.finishOAuth(callbackURL: callback)

        #expect(account.id == "google-subject-1")
        #expect(account.email == "Person@Example.com")
        #expect(account.displayName == "Person Example")
        #expect(try store.tokens(email: "person@example.com") == OAuthTokenPair(
            accessToken: "access-secret",
            refreshToken: "refresh-secret"
        ))
    }

    @Test func reconnectRejectsWrongSubjectBeforeWritingAnyTokens() async throws {
        let store = makeStore("reconnect-wrong-subject")
        store.clear(email: "wrong@example.com")
        defer { store.clear(email: "wrong@example.com") }
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "must-not-persist",
                    refreshToken: "must-not-persist",
                    idToken: makeIDToken(email: "wrong@example.com", name: "Wrong Person", subject: "wrong-subject")
                )
            )
        }
        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code&state=\(try await client.debugPendingState())"

        await #expect(throws: NativeOAuthClientError.accountMismatch) {
            _ = try await client.finishReconnectOAuth(
                callbackURL: callback,
                expectedAccountID: "expected-subject"
            )
        }
        #expect(throws: (any Error).self) {
            _ = try store.tokens(email: "wrong@example.com")
        }
    }

    @Test func finishErrorsClearlyWhenClientIDIsMissing() async {
        let client = NativeOAuthClient(
            tokenStore: makeStore("missing-client"),
            configuration: .init(clientID: nil)
        ) { _ in
            Issue.record("token exchange should not run without a client id")
            throw CancellationError()
        }

        await #expect(throws: NativeOAuthClientError.missingClientID) {
            _ = try await client.startOAuth()
        }
    }

    @Test func finishRedactsTokenValuesFromThrownErrors() async throws {
        let client = NativeOAuthClient(
            tokenStore: makeStore("redaction"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "access-secret-that-must-not-leak",
                    refreshToken: nil,
                    idToken: makeIDToken(email: "person@example.com", name: "Person Example", subject: "google-subject-1")
                )
            )
        }

        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())"

        do {
            _ = try await client.finishOAuth(callbackURL: callback)
            Issue.record("finishOAuth should have thrown")
        } catch let error as NativeOAuthClientError {
            let message = error.localizedDescription
            #expect(error == .missingTokenPayload)
            #expect(!message.contains("access-secret-that-must-not-leak"))
            #expect(!message.contains("auth-code-123"))
        }
    }

    @Test func finishPreservesRedactedTokenExchangeDetails() async throws {
        let client = NativeOAuthClient(
            tokenStore: makeStore("exchange-details"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { _ in
            throw NSError(
                domain: OIDOAuthTokenErrorDomain,
                code: -10,
                userInfo: [
                    NSLocalizedDescriptionKey: "Token endpoint rejected request",
                    OIDOAuthErrorResponseErrorKey: [
                        OIDOAuthErrorFieldError: "invalid_grant",
                        OIDOAuthErrorFieldErrorDescription: #"Bad Request {"access_token":"secret"}"#,
                    ],
                ]
            )
        }

        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())"

        do {
            _ = try await client.finishOAuth(callbackURL: callback)
            Issue.record("finishOAuth should have thrown")
        } catch let error as NativeOAuthClientError {
            guard case .tokenExchangeFailed = error else {
                Issue.record("authorization-code exchange must keep its existing error: \(error)")
                return
            }
            let message = error.localizedDescription
            #expect(message.contains("invalid_grant"))
            #expect(message.contains("Bad Request"))
            #expect(!message.contains("secret"))
        }
    }

    @Test func finishRejectsDuplicateCallbackQueryItemsWithoutExchangingTokens() async throws {
        let exchangeTracker = ExchangeTracker()
        let client = NativeOAuthClient(
            tokenStore: makeStore("duplicate-query"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await exchangeTracker.record()
            Issue.record("token exchange should not run for duplicate callback query items: \(tokenRequest)")
            throw CancellationError()
        }

        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())&state=evil-state"

        await #expect(throws: NativeOAuthClientError.invalidCallback) {
            _ = try await client.finishOAuth(callbackURL: callback)
        }
        #expect(await exchangeTracker.count() == 0)
    }

    @Test func finishRejectsWrongCallbackSchemeBeforeTokenExchange() async throws {
        let exchangeTracker = ExchangeTracker()
        let client = NativeOAuthClient(
            tokenStore: makeStore("wrong-scheme"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await exchangeTracker.record()
            Issue.record("token exchange should not run for wrong callback scheme: \(tokenRequest)")
            throw CancellationError()
        }

        _ = try await client.startOAuth()
        let callback = "wrong.scheme:/oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())"

        await #expect(throws: NativeOAuthClientError.invalidCallback) {
            _ = try await client.finishOAuth(callbackURL: callback)
        }
        #expect(await exchangeTracker.count() == 0)
    }

    @Test func finishRejectsMalformedAuthorityFormBeforeTokenExchange() async throws {
        let exchangeTracker = ExchangeTracker()
        let client = NativeOAuthClient(
            tokenStore: makeStore("malformed-authority"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await exchangeTracker.record()
            Issue.record("token exchange should not run for malformed callback authority: \(tokenRequest)")
            throw CancellationError()
        }

        _ = try await client.startOAuth()
        let callback = "com.googleusercontent.apps.123-abc:///oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())"

        await #expect(throws: NativeOAuthClientError.invalidCallback) {
            _ = try await client.finishOAuth(callbackURL: callback)
        }
        #expect(await exchangeTracker.count() == 0)
    }

    @Test func finishRejectsWrongCallbackPathBeforeTokenExchange() async throws {
        let exchangeTracker = ExchangeTracker()
        let client = NativeOAuthClient(
            tokenStore: makeStore("wrong-path"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await exchangeTracker.record()
            Issue.record("token exchange should not run for wrong callback path: \(tokenRequest)")
            throw CancellationError()
        }

        _ = try await client.startOAuth()
        let callback = "com.googleusercontent.apps.123-abc:/oauth2redirect/extra?code=auth-code-123&state=\(try await client.debugPendingState())"

        await #expect(throws: NativeOAuthClientError.invalidCallback) {
            _ = try await client.finishOAuth(callbackURL: callback)
        }
        #expect(await exchangeTracker.count() == 0)
    }

    @Test func refreshAccessTokenExchangesRefreshGrantAndStoresRotatedPair() async throws {
        let store = makeStore("refresh")
        defer { store.clear(email: "a@b.c") }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-1"), email: "a@b.c")

        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            #expect(tokenRequest.grantType == OIDGrantTypeRefreshToken)
            #expect(tokenRequest.clientSecret == nil)
            #expect(tokenRequest.refreshToken == "refresh-1")
            return OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "fresh",
                    refreshToken: nil,
                    idToken: makeIDToken(email: "a@b.c", name: "A B", subject: "sub-1")
                )
            )
        }

        let token = try await client.refreshAccessToken(email: "a@b.c")

        #expect(token == "fresh")
        // Google may omit refresh_token on refresh: the old one must be preserved.
        #expect(try store.tokens(email: "a@b.c").refreshToken == "refresh-1")
        #expect(try store.tokens(email: "a@b.c").accessToken == "fresh")
    }

    @Test(arguments: ["invalid_grant", "unauthorized_client"])
    func refreshMapsStructuredPermanentOAuthRejectionToReauthentication(code: String) async throws {
        let store = makeStore("permanent-\(code)")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-secret"), email: email)
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { _ in
            throw structuredOAuthError(code: code)
        }

        await #expect(throws: NativeOAuthClientError.reauthenticationRequired) {
            _ = try await client.refreshAccessToken(email: email)
        }
    }

    @Test(arguments: ["server_error", "temporarily_unavailable"])
    func refreshKeepsStructuredTemporaryOAuthRejectionAsTokenExchangeFailure(code: String) async throws {
        let store = makeStore("temporary-\(code)")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-secret"), email: email)
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { _ in
            throw structuredOAuthError(code: code)
        }

        do {
            _ = try await client.refreshAccessToken(email: email)
            Issue.record("temporary OAuth rejection should fail refresh")
        } catch let error as NativeOAuthClientError {
            guard case .tokenExchangeFailed(let details) = error else {
                Issue.record("unexpected refresh error: \(error)")
                return
            }
            #expect(details.contains(code))
        }
    }

    @Test func refreshDoesNotClassifyLocalizedInvalidGrantTextAsReauthentication() async throws {
        let store = makeStore("incidental-invalid-grant")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-secret"), email: email)
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { _ in
            throw NSError(
                domain: NSURLErrorDomain,
                code: NSURLErrorNotConnectedToInternet,
                userInfo: [NSLocalizedDescriptionKey: #"network failed with incidental invalid_grant {"refresh_token":"must-not-leak"}"#]
            )
        }

        do {
            _ = try await client.refreshAccessToken(email: email)
            Issue.record("network failure should fail refresh")
        } catch let error as NativeOAuthClientError {
            guard case .tokenExchangeFailed(let details) = error else {
                Issue.record("unexpected refresh error: \(error)")
                return
            }
            #expect(details.contains("invalid_grant"))
            #expect(!details.contains("must-not-leak"))
        }
    }

    @Test func refreshDoesNotClassifyMalformedStructuredErrorAsReauthentication() async throws {
        let store = makeStore("malformed-oauth-error")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-secret"), email: email)
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { _ in
            throw NSError(
                domain: OIDOAuthTokenErrorDomain,
                code: -10,
                userInfo: [OIDOAuthErrorResponseErrorKey: [OIDOAuthErrorFieldError: 10]]
            )
        }

        do {
            _ = try await client.refreshAccessToken(email: email)
            Issue.record("malformed OAuth response should fail refresh")
        } catch let error as NativeOAuthClientError {
            guard case .tokenExchangeFailed = error else {
                Issue.record("unexpected refresh error: \(error)")
                return
            }
        }
    }

    @Test func equivalentAccountRefreshesShareOneExchangeAndRotatedTokenWrite() async throws {
        let store = makeStore("single-flight-equivalent")
        let canonicalEmail = "person@example.com"
        let variantEmail = "  Person@Example.com\n"
        defer {
            store.clear(email: canonicalEmail)
            store.clear(email: variantEmail)
        }
        let stalePair = OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-1")
        try store.store(stalePair, email: canonicalEmail)
        // Seed the pre-fix lookup identity too, so RED proves actor reentrancy starts
        // two exchanges instead of failing early on the missing trim.
        try store.store(stalePair, email: variantEmail)

        let gate = OAuthExchangeGate()
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await gate.arrive()
            await gate.waitForRelease()
            return OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "fresh",
                    refreshToken: "refresh-2",
                    idToken: makeIDToken(email: canonicalEmail, name: "Person", subject: "sub-1")
                )
            )
        }

        let first = Task { try await client.refreshAccessToken(email: canonicalEmail) }
        await gate.waitForArrivals(1)
        let second = Task { try await client.refreshAccessToken(email: variantEmail) }
        await allowConcurrentTasksToReachSuspension()

        #expect(await gate.arrivalCount == 1)
        await gate.release()
        #expect(try await first.value == "fresh")
        #expect(try await second.value == "fresh")
        #expect(await gate.arrivalCount == 1)
        #expect(try store.tokens(email: canonicalEmail) == OAuthTokenPair(accessToken: "fresh", refreshToken: "refresh-2"))
    }

    @Test func differentAccountsRefreshIndependentlyWhileBothExchangesAreSuspended() async throws {
        let store = makeStore("single-flight-different")
        let firstEmail = "first@example.com"
        let secondEmail = "second@example.com"
        defer {
            store.clear(email: firstEmail)
            store.clear(email: secondEmail)
        }
        try store.store(OAuthTokenPair(accessToken: "stale-1", refreshToken: "refresh-1"), email: firstEmail)
        try store.store(OAuthTokenPair(accessToken: "stale-2", refreshToken: "refresh-2"), email: secondEmail)

        let gate = OAuthExchangeGate()
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { request in
            await gate.arrive()
            await gate.waitForRelease()
            let suffix = request.refreshToken == "refresh-1" ? "1" : "2"
            return OIDTokenResponse(
                request: request,
                parameters: oauthParameters(
                    accessToken: "fresh-\(suffix)",
                    refreshToken: nil,
                    idToken: makeIDToken(email: "person@example.com", name: "Person", subject: "sub-\(suffix)")
                )
            )
        }

        let first = Task { try await client.refreshAccessToken(email: firstEmail) }
        let second = Task { try await client.refreshAccessToken(email: secondEmail) }
        await gate.waitForArrivals(2)

        #expect(await gate.arrivalCount == 2)
        await gate.release()
        #expect(try await first.value == "fresh-1")
        #expect(try await second.value == "fresh-2")
    }

    @Test func failedRefreshDoesNotPoisonTheNextAttempt() async throws {
        let store = makeStore("single-flight-retry")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-1"), email: email)

        let exchange = FailureThenSuccessOAuthExchange()
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com"),
            exchange: { request in try await exchange.perform(request) }
        )

        let first = Task { try await client.refreshAccessToken(email: email) }
        await exchange.gate.waitForArrivals(1)
        #expect(await exchange.attemptCount == 1)
        await exchange.gate.release()

        await #expect(throws: NativeOAuthClientError.tokenExchangeFailed("first refresh failed")) {
            _ = try await first.value
        }

        let recovered = try await client.refreshAccessToken(email: email)
        #expect(recovered == "fresh-after-retry")
        #expect(await exchange.attemptCount == 2)
        #expect(try store.tokens(email: email).accessToken == "fresh-after-retry")
    }

    @Test func cancellingOneWaiterDoesNotCancelTheSharedRefresh() async throws {
        let store = makeStore("single-flight-cancellation")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-1"), email: email)

        let gate = OAuthExchangeGate()
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { request in
            await gate.arrive()
            await gate.waitForRelease()
            return OIDTokenResponse(
                request: request,
                parameters: oauthParameters(
                    accessToken: "fresh",
                    refreshToken: nil,
                    idToken: makeIDToken(email: email, name: "Person", subject: "sub-1")
                )
            )
        }

        let cancelledWaiter = Task { try await client.refreshAccessToken(email: email) }
        await gate.waitForArrivals(1)
        let activeWaiter = Task { try await client.refreshAccessToken(email: email) }
        cancelledWaiter.cancel()
        await allowConcurrentTasksToReachSuspension()
        #expect(await gate.arrivalCount == 1)

        await gate.release()
        #expect(try await activeWaiter.value == "fresh")
        _ = try? await cancelledWaiter.value
        #expect(await gate.arrivalCount == 1)
        #expect(try store.tokens(email: email).accessToken == "fresh")
    }

    /// The refreshed token's lifetime comes from Google's `expires_in`, not a
    /// fixed local guess, so the next refresh happens just before expiry.
    @Test func refreshRecordsGoogleReportedAccessTokenExpiry() async throws {
        let clock = OAuthTestClock()
        let store = makeStore("expiry", clock: clock)
        defer { store.clear(email: "a@b.c") }
        try store.store(OAuthTokenPair(accessToken: "stale", refreshToken: "refresh-1"), email: "a@b.c")
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "fresh",
                    refreshToken: nil,
                    idToken: makeIDToken(email: "a@b.c", name: "A B", subject: "sub-1")
                )
            )
        }

        _ = try await client.refreshAccessToken(email: "a@b.c")

        // expires_in = 3600: fresh at 58 minutes, due for refresh at 59:30.
        clock.advance(by: 58 * 60)
        #expect(try store.accessTokenLookup(email: "a@b.c") == .init(token: "fresh", needsRefresh: false))
        clock.advance(by: 90)
        #expect(try store.accessTokenLookup(email: "a@b.c") == .init(token: "fresh", needsRefresh: true))
    }

    /// Concurrent Gmail calls that all see an expiring token share one
    /// refresh-grant exchange, and only the expiring account refreshes.
    @Test func concurrentRequestsWithAnExpiringTokenShareOneProactiveRefresh() async throws {
        let clock = OAuthTestClock()
        let store = makeStore("proactive-single-flight", clock: clock)
        let expiring = "expiring@example.com"
        let valid = "valid@example.com"
        defer {
            store.clear(email: expiring)
            store.clear(email: valid)
        }
        try store.store(
            OAuthTokenPair(accessToken: "expiring-access", refreshToken: "refresh-expiring"),
            email: expiring,
            accessTokenExpiresAt: clock.now.addingTimeInterval(20)
        )
        try store.store(
            OAuthTokenPair(accessToken: "valid-access", refreshToken: "refresh-valid"),
            email: valid,
            accessTokenExpiresAt: clock.now.addingTimeInterval(3600)
        )
        let gate = OAuthExchangeGate()
        let refreshTokens = RefreshTokenRecorder()
        let client = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await refreshTokens.record(tokenRequest.refreshToken)
            await gate.arrive()
            await gate.waitForRelease()
            return OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "fresh-access",
                    refreshToken: nil,
                    idToken: makeIDToken(email: expiring, name: "Person", subject: "sub-1")
                )
            )
        }
        let transport = AuthorizationRecordingTransport()
        func service(_ email: String) -> GmailService {
            GmailService(
                account: Account(id: email, email: email, displayName: nil, avatarColor: "#505058"),
                tokenStore: store,
                transport: transport,
                tokenRefresher: { email in try await client.refreshAccessToken(email: email) }
            )
        }
        let first = service(expiring)
        let second = service(expiring)
        let other = service(valid)

        let a = Task { try await first.fetchProfile() }
        // Bounded so a missing proactive refresh fails instead of hanging.
        var waited = 0
        while await gate.arrivalCount < 1, waited < 500 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        let b = Task { try await second.fetchProfile() }
        _ = try await other.fetchProfile()
        await allowConcurrentTasksToReachSuspension()
        await gate.release()
        _ = try await a.value
        _ = try await b.value

        #expect(await refreshTokens.values == ["refresh-expiring"])
        #expect(await transport.authorizations.sorted() == [
            "Bearer fresh-access", "Bearer fresh-access", "Bearer valid-access",
        ])
    }

    @Test func staleWaiterCleanupCannotClearAReplacementFlight() {
        let account = "person@example.com"
        var flights = OAuthRefreshFlightRegistry<String>()
        flights[account] = .init(token: 1, value: "old-flight")
        let staleWaiter = flights[account]

        // The first old waiter completes, then a replacement begins while this
        // waiter still holds the old completion token.
        flights.clear(account: account, completingToken: 1)
        flights[account] = .init(token: 2, value: "replacement-flight")
        flights.clear(account: account, completingToken: staleWaiter?.token ?? 0)

        // A subsequent caller must observe and join the replacement flight.
        #expect(flights[account]?.token == 2)
        #expect(flights[account]?.value == "replacement-flight")
    }

    @Test(arguments: [
        ("wrong-issuer", "https://evil.example", "123-abc.apps.googleusercontent.com", 3600),
        ("wrong-audience", "https://accounts.google.com", "other-client.apps.googleusercontent.com", 3600),
        ("expired", "https://accounts.google.com", "123-abc.apps.googleusercontent.com", -60),
    ])
    func finishRejectsInvalidIDTokenClaims(tag: String, issuer: String, audience: String, expiresIn: Int) async throws {
        let client = NativeOAuthClient(
            tokenStore: makeStore(tag),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: oauthParameters(
                    accessToken: "access-secret",
                    refreshToken: "refresh-secret",
                    idToken: makeIDToken(
                        email: "person@example.com",
                        name: "Person Example",
                        subject: "google-subject-1",
                        issuer: issuer,
                        audience: audience,
                        expiresIn: expiresIn
                    )
                )
            )
        }

        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await client.debugPendingState())"

        await #expect(throws: NativeOAuthClientError.invalidIdentityToken) {
            _ = try await client.finishOAuth(callbackURL: callback)
        }
    }

    @Test func finishRejectsWrongCallbackStateBeforeTokenExchange() async throws {
        let exchangeTracker = ExchangeTracker()
        let client = NativeOAuthClient(
            tokenStore: makeStore("wrong-state"),
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            await exchangeTracker.record()
            Issue.record("token exchange should not run for wrong callback state: \(tokenRequest)")
            throw CancellationError()
        }

        let start = try await client.startOAuth()
        let callback = "\(start.callbackScheme):/oauth2redirect?code=auth-code-123&state=evil-state"

        await #expect(throws: NativeOAuthClientError.stateMismatch) {
            _ = try await client.finishOAuth(callbackURL: callback)
        }
        #expect(await exchangeTracker.count() == 0)
    }
}

private func makeStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-native-oauth-access-\(tag)-\(run)",
        refreshService: "zenmail-native-oauth-refresh-\(tag)-\(run)",
        idService: "zenmail-native-oauth-id-\(tag)-\(run)"
    )
}

private func makeStore(_ tag: String, clock: OAuthTestClock) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-native-oauth-access-\(tag)-\(run)",
        refreshService: "zenmail-native-oauth-refresh-\(tag)-\(run)",
        idService: "zenmail-native-oauth-id-\(tag)-\(run)",
        accessTokenCache: OAuthAccessTokenMemoryCache(now: { clock.now })
    )
}

/// Starts at the real time because AppAuth derives expiry from `Date()`.
private final class OAuthTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date()
    var now: Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current += interval } }
}

private actor RefreshTokenRecorder {
    private(set) var values: [String?] = []
    func record(_ value: String?) { values.append(value) }
}

private actor AuthorizationRecordingTransport: GmailHTTPTransport {
    private(set) var authorizations: [String] = []

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        authorizations.append(request.headers["Authorization"] ?? "")
        return GmailHTTPResponse(
            statusCode: 200,
            headers: [:],
            body: Data(#"{"emailAddress":"person@example.com","historyId":"1"}"#.utf8)
        )
    }
}

private func makeIDToken(
    email: String,
    name: String,
    subject: String,
    issuer: String = "https://accounts.google.com",
    audience: String = "123-abc.apps.googleusercontent.com",
    expiresIn: Int = 3600
) -> String {
    let header = #"{"alg":"none","typ":"JWT"}"#
    let now = Int(Date().timeIntervalSince1970)
    let payload = """
    {"iss":"\(issuer)","aud":"\(audience)","exp":\(now + expiresIn),"iat":\(now),"email":"\(email)","name":"\(name)","sub":"\(subject)"}
    """
    return "\(base64URL(header)).\(base64URL(payload))."
}

private func base64URL(_ value: String) -> String {
    Data(value.utf8)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func oauthParameters(
    accessToken: String,
    refreshToken: String?,
    idToken: String
) -> [String: NSObject & NSCopying] {
    var parameters: [String: NSObject & NSCopying] = [
        "access_token": accessToken as NSString,
        "token_type": "Bearer" as NSString,
        "expires_in": 3600 as NSNumber,
        "id_token": idToken as NSString,
    ]
    if let refreshToken {
        parameters["refresh_token"] = refreshToken as NSString
    }
    return parameters
}

private func structuredOAuthError(code: String) -> NSError {
    NSError(
        domain: OIDOAuthTokenErrorDomain,
        code: code == "invalid_grant" ? -10 : -3,
        userInfo: [
            NSLocalizedDescriptionKey: "Token endpoint rejected refresh",
            OIDOAuthErrorResponseErrorKey: [
                OIDOAuthErrorFieldError: code,
                OIDOAuthErrorFieldErrorDescription: "Structured OAuth response",
            ],
        ]
    )
}

private actor ExchangeTracker {
    private var recordedCalls = 0

    func record() {
        recordedCalls += 1
    }

    func count() -> Int {
        recordedCalls
    }
}

private actor OAuthExchangeGate {
    private var arrivals = 0
    private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var released = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    var arrivalCount: Int { arrivals }

    func arrive() async {
        arrivals += 1
        let ready = arrivalWaiters.filter { arrivals >= $0.count }
        arrivalWaiters.removeAll { arrivals >= $0.count }
        ready.forEach { $0.continuation.resume() }
    }

    func waitForArrivals(_ count: Int) async {
        guard arrivals < count else { return }
        await withCheckedContinuation { continuation in
            arrivalWaiters.append((count, continuation))
        }
    }

    func waitForRelease() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private actor FailureThenSuccessOAuthExchange {
    let gate = OAuthExchangeGate()
    private var attempts = 0

    var attemptCount: Int { attempts }

    func perform(_ request: OIDTokenRequest) async throws -> OIDTokenResponse {
        attempts += 1
        if attempts == 1 {
            await gate.arrive()
            await gate.waitForRelease()
            throw NSError(domain: "NativeOAuthClientTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "first refresh failed",
            ])
        }
        return OIDTokenResponse(
            request: request,
            parameters: oauthParameters(
                accessToken: "fresh-after-retry",
                refreshToken: nil,
                idToken: makeIDToken(email: "person@example.com", name: "Person", subject: "sub-1")
            )
        )
    }
}

private func allowConcurrentTasksToReachSuspension() async {
    for _ in 0..<20 {
        await Task.yield()
    }
}
