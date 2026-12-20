// SPDX-License-Identifier: MIT
//
// This file contains executable tests for O Auth Token Store Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Security
import Testing
@testable import ZenMailNative

private func makeStore(_ tag: String) -> OAuthTokenStore {
    // Unique per test run so parallel/repeated runs never collide.
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-test-access-\(tag)-\(run)",
        refreshService: "zenmail-test-refresh-\(tag)-\(run)",
        idService: "zenmail-test-id-\(tag)-\(run)"
    )
}

@Test func tokensRoundTripPerEmail() throws {
    let store = makeStore("roundtrip")
    defer { store.clear(email: "a@example.com") }
    let pair = OAuthTokenPair(accessToken: "at-1", refreshToken: "rt-1")
    try store.store(pair, email: "a@example.com")
    #expect(try store.tokens(email: "a@example.com") == pair)
}

@Test func emailsCaseFoldToOneIdentity() throws {
    let store = makeStore("casefold")
    defer { store.clear(email: "jordan@example.com") }
    try store.store(OAuthTokenPair(accessToken: "at", refreshToken: "rt"), email: "Jordan@EXAMPLE.com")
    #expect(try store.tokens(email: "jordan@example.com").accessToken == "at")
}

@Test func storeOverwritesExistingTokens() throws {
    let store = makeStore("overwrite")
    defer { store.clear(email: "a@example.com") }
    try store.store(OAuthTokenPair(accessToken: "old", refreshToken: "old"), email: "a@example.com")
    try store.store(OAuthTokenPair(accessToken: "new", refreshToken: "new"), email: "a@example.com")
    #expect(try store.tokens(email: "a@example.com").accessToken == "new")
}

@Test func clearRemovesAllCredentialEntriesAndOnlyThatEmail() throws {
    let store = makeStore("clear")
    defer {
        store.clear(email: "a@example.com")
        store.clear(email: "b@example.com")
    }
    try store.store(OAuthTokenPair(accessToken: "a-at", refreshToken: "a-rt"), email: "a@example.com")
    try store.store(OAuthTokenPair(accessToken: "b-at", refreshToken: "b-rt"), email: "b@example.com")

    store.clear(email: "a@example.com")

    // Account removal must delete every credential (access, refresh, and ID)…
    #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
        _ = try store.tokens(email: "a@example.com")
    }
    // …and must not touch any other account's tokens.
    #expect(try store.tokens(email: "b@example.com").accessToken == "b-at")
}

@Test func missingTokensThrowItemNotFound() {
    let store = makeStore("missing")
    #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
        _ = try store.tokens(email: "nobody@example.com")
    }
}

@Test func accessTokenMemoryCacheIsBoundedAndExplicitlyInvalidatable() {
    let cache = OAuthAccessTokenMemoryCache(lifetime: 0)
    cache.store("access", email: "a@example.com")
    #expect(cache.value(email: "a@example.com") == nil)

    let liveCache = OAuthAccessTokenMemoryCache(lifetime: 60)
    liveCache.store("access", email: "a@example.com")
    #expect(liveCache.value(email: "a@example.com") == "access")
    liveCache.remove(email: "a@example.com")
    #expect(liveCache.value(email: "a@example.com") == nil)
}

@Test func checkedRemovalIsIdempotentAndAccountScoped() async throws {
    let store = makeStore("checked-remove")
    defer { store.clear(email: "b@example.com") }
    try store.store(.init(accessToken: "a-at", refreshToken: "a-rt"), email: "a@example.com")
    try store.store(.init(accessToken: "b-at", refreshToken: "b-rt"), email: "b@example.com")

    try await store.removeTokens(email: "a@example.com")
    try await store.removeTokens(email: "a@example.com")

    #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
        _ = try store.tokens(email: "a@example.com")
    }
    #expect(try store.tokens(email: "b@example.com") == .init(accessToken: "b-at", refreshToken: "b-rt"))
}

@MainActor
@Test func checkedRemovalPerformsKeychainDeletesOffMain() async throws {
    let probe = TokenDeletionThreadProbe()
    let store = OAuthTokenStore(
        accessService: "access",
        refreshService: "refresh",
        idService: "id",
        deleteItem: { _, _ in
            probe.record(isMainThread: Thread.isMainThread)
            return errSecItemNotFound
        }
    )

    try await store.removeTokens(email: "a@example.com")

    #expect(probe.mainThreadValues == [false, false, false])
}

private final class TokenDeletionThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    func record(isMainThread: Bool) { lock.withLock { values.append(isMainThread) } }
    var mainThreadValues: [Bool] { lock.withLock { values } }
}

/// Google access tokens live ~1 hour. The cache must honor that reported
/// expiry instead of a fixed lifetime: fresh until 60 s remain, then flagged
/// for a proactive refresh (still returning the token as a fallback).
@Test func accessTokenWithReportedExpiryIsFreshUntilSixtySecondsRemain() {
    let clock = TokenTestClock()
    let cache = OAuthAccessTokenMemoryCache(now: { clock.now })
    cache.store("access", email: "a@example.com", expiresAt: clock.now.addingTimeInterval(3600))

    #expect(cache.lookup(email: "a@example.com") == .init(token: "access", needsRefresh: false))
    // Well past the old fixed five-minute lifetime, still inside Google's hour.
    clock.advance(by: 3600 - 61)
    #expect(cache.lookup(email: "a@example.com") == .init(token: "access", needsRefresh: false))
    clock.advance(by: 2)
    #expect(cache.lookup(email: "a@example.com") == .init(token: "access", needsRefresh: true))
    clock.advance(by: 600)
    #expect(cache.lookup(email: "a@example.com") == .init(token: "access", needsRefresh: true))
}

@Test func accessTokenExpiryIsScopedPerAccount() {
    let clock = TokenTestClock()
    let cache = OAuthAccessTokenMemoryCache(now: { clock.now })
    cache.store("a-access", email: "a@example.com", expiresAt: clock.now.addingTimeInterval(30))
    cache.store("b-access", email: "b@example.com", expiresAt: clock.now.addingTimeInterval(3600))

    #expect(cache.lookup(email: "a@example.com") == .init(token: "a-access", needsRefresh: true))
    #expect(cache.lookup(email: "b@example.com") == .init(token: "b-access", needsRefresh: false))

    cache.store("a-fresh", email: "a@example.com", expiresAt: clock.now.addingTimeInterval(3600))
    #expect(cache.lookup(email: "a@example.com") == .init(token: "a-fresh", needsRefresh: false))
    #expect(cache.lookup(email: "b@example.com") == .init(token: "b-access", needsRefresh: false))
}

@Test func storedTokenWithReportedExpirySignalsRefreshThroughTheStore() throws {
    let clock = TokenTestClock()
    let run = UUID().uuidString.prefix(8)
    let store = OAuthTokenStore(
        accessService: "zenmail-test-access-expiry-\(run)",
        refreshService: "zenmail-test-refresh-expiry-\(run)",
        idService: "zenmail-test-id-expiry-\(run)",
        accessTokenCache: OAuthAccessTokenMemoryCache(now: { clock.now })
    )
    defer { store.clear(email: "a@example.com") }
    try store.store(
        OAuthTokenPair(accessToken: "at", refreshToken: "rt"),
        email: "A@example.com",
        accessTokenExpiresAt: clock.now.addingTimeInterval(3600)
    )

    #expect(try store.accessTokenLookup(email: "a@example.com") == .init(token: "at", needsRefresh: false))
    clock.advance(by: 3570)
    #expect(try store.accessTokenLookup(email: "a@example.com") == .init(token: "at", needsRefresh: true))
}

private final class TokenTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current += interval } }
}

@Test func tokenRefreshUpdatesTheKeychainItemInPlaceSoAccessGrantsSurvive() throws {
    // A Keychain item's access list ("Always Allow") belongs to the item. Re-creating the item
    // on every token refresh threw that grant away, so the user was prompted again and again.
    // The item's creation date proves identity: a re-created item gets a new one.
    let run = UUID().uuidString.prefix(8)
    let accessService = "zenmail-test-access-inplace-\(run)"
    let store = OAuthTokenStore(
        accessService: accessService,
        refreshService: "zenmail-test-refresh-inplace-\(run)",
        idService: "zenmail-test-id-inplace-\(run)"
    )
    defer { store.clear(email: "a@example.com") }
    func creationDate() throws -> Date {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: accessService,
            kSecAttrAccount as String: "a@example.com",
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ] as CFDictionary, &result)
        guard status == errSecSuccess,
              let attributes = result as? [String: Any],
              let created = attributes[kSecAttrCreationDate as String] as? Date
        else { throw OAuthTokenStoreError.keychain(status) }
        return created
    }

    try store.store(OAuthTokenPair(accessToken: "first", refreshToken: "refresh"), email: "a@example.com")
    let created = try creationDate()
    // Keychain timestamps have one-second resolution.
    Thread.sleep(forTimeInterval: 1.2)
    try store.store(OAuthTokenPair(accessToken: "refreshed", refreshToken: "refresh"), email: "a@example.com")

    #expect(try creationDate() == created)
    #expect(try store.tokens(email: "a@example.com").accessToken == "refreshed")
}

@Test func refreshFailureLogsCarryTheKeychainStatusButNothingElse() {
    // Without the status, a Keychain denial and a duplicate item look identical in the log.
    #expect(OAuthTokenStoreError.diagnostic(OAuthTokenStoreError.keychain(errSecDuplicateItem))
        == "OAuthTokenStoreError.keychain(-25299)")
    // Other errors stay type-only: their descriptions can contain addresses.
    struct LeakyError: Error, CustomStringConvertible { var description: String { "jordan@example.com" } }
    #expect(OAuthTokenStoreError.diagnostic(LeakyError()) == "LeakyError")
}
