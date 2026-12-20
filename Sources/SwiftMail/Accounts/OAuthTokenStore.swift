// SPDX-License-Identifier: MIT
//
// This file persists Gmail OAuth credentials in the local Keychain. It owns credential storage
// mechanics only; OAuth state validation, refresh policy, and account records live elsewhere.

import Foundation
import Security

struct OAuthTokenPair: Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
}

/// The grant belongs to the refresh token, including when the packaged
/// fallback client changes. No account configuration is shared across users.
typealias GoogleMailboxAccess = MailboxAccess

struct MailboxAccess: Codable, Equatable, Sendable {
    var microsoft: Bool?
    var isMicrosoft: Bool { microsoft == true }
    var providerName: String { isMicrosoft ? "Microsoft" : "Google" }
    var clientID: String
    var idleEnabled: Bool = false
    // Older Keychain grants have no Calendar field.
    var calendarAccess: Bool?
    var calendarEnabled: Bool {
        get { calendarAccess == true }
        set { calendarAccess = newValue }
    }
    static let calendarScopes = [
        "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
        "https://www.googleapis.com/auth/calendar.events",
    ]
    static let fullMail = "https://mail.google.com/"
    static let suffix = ".apps.googleusercontent.com"
    var isValid: Bool {
        if isMicrosoft { return UUID(uuidString: clientID) != nil && !idleEnabled }
        let prefix = clientID.dropLast(Self.suffix.count)
        return clientID.hasSuffix(Self.suffix) && !prefix.isEmpty && clientID.utf8.count < 256
            && prefix.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || $0 == 45 }
    }
}

struct OAuthRefreshCredential: Sendable, Equatable {
    let token: String
    let access: GoogleMailboxAccess?
}

protocol MailCredentialStore: Sendable {
    func refreshCredential(email: String) throws -> OAuthRefreshCredential
    func store(_ tokens: OAuthTokenPair, email: String, accessTokenExpiresAt: Date?, grant: GoogleMailboxAccess?) throws
    func accessTokenLookup(email: String) throws -> OAuthAccessTokenLookup
}

/// A bearer credential plus whether it is inside the proactive-refresh
/// margin of its Google-reported expiry.
struct OAuthAccessTokenLookup: Equatable, Sendable {
    let token: String
    let needsRefresh: Bool
}

struct OAuthTokenStore: MailCredentialStore {
    private static let deletionQueue = DispatchQueue(label: "com.swiftmail.oauth-token-removal")
    private let accessService: String
    private let refreshService: String
    // Account removal also clears identity tokens left by earlier versions.
    private let idService: String
    private let deleteItem: @Sendable (String, String) -> OSStatus
    private let accessTokenCache: OAuthAccessTokenMemoryCache

    init(
        accessService: String = "swiftmail-access",
        refreshService: String = "swiftmail-refresh",
        idService: String = "swiftmail-id-token",
        accessTokenCache: OAuthAccessTokenMemoryCache = OAuthAccessTokenMemoryCache(),
        deleteItem: @escaping @Sendable (String, String) -> OSStatus = { service, account in
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ] as CFDictionary)
        }
    ) {
        self.accessService = accessService
        self.refreshService = refreshService
        self.idService = idService
        self.accessTokenCache = accessTokenCache
        self.deleteItem = deleteItem
    }

    func store(_ tokens: OAuthTokenPair, email: String, accessTokenExpiresAt: Date? = nil,
               grant: GoogleMailboxAccess? = nil) throws {
        let metadata = try grant.map { try JSONEncoder().encode($0) }
        try setPassword(tokens.accessToken, service: accessService, account: email)
        // Store the ID and refresh token together in one Keychain item. The
        // password stays raw for compatibility with pre-migration clients.
        try setPassword(tokens.refreshToken, service: refreshService, account: email, metadata: metadata)
        accessTokenCache.store(
            tokens.accessToken,
            email: normalized(email),
            expiresAt: accessTokenExpiresAt
        )
    }

    /// Only the Gmail bearer token enters the short-lived memory cache.
    func accessToken(email: String) throws -> String {
        try accessTokenLookup(email: email).token
    }

    /// Returns the bearer credential and whether Google's reported expiry is
    /// close enough that callers should refresh before using it. A token read
    /// back from the Keychain has no known expiry (it is not persisted), so it
    /// is served for a short bounded interval and the 401 path refreshes it.
    func accessTokenLookup(email: String) throws -> OAuthAccessTokenLookup {
        let email = normalized(email)
        if let cached = accessTokenCache.lookup(email: email) {
            return cached
        }
        let token = try password(service: accessService, account: email)
        accessTokenCache.store(token, email: email)
        return OAuthAccessTokenLookup(token: token, needsRefresh: false)
    }

    func invalidateCachedAccessToken(email: String) {
        accessTokenCache.remove(email: normalized(email))
    }

    func tokens(email: String) throws -> OAuthTokenPair {
        OAuthTokenPair(
            accessToken: try password(service: accessService, account: email),
            refreshToken: try password(service: refreshService, account: email)
        )
    }

    func refreshCredential(email: String) throws -> OAuthRefreshCredential {
        var query = identityQuery(service: refreshService, account: normalized(email))
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw OAuthTokenStoreError.keychain(status) }
        guard let item = result as? [String: Any], let bytes = item[kSecValueData as String] as? Data,
              let token = String(data: bytes, encoding: .utf8), !token.isEmpty else {
            throw OAuthTokenStoreError.keychain(errSecDecode)
        }
        let metadata = item[kSecAttrGeneric as String] as? Data
        let grant: GoogleMailboxAccess? = try metadata.flatMap {
            $0.isEmpty ? nil : try JSONDecoder().decode(GoogleMailboxAccess.self, from: $0)
        }
        return OAuthRefreshCredential(token: token, access: grant)
    }

    func clear(email: String) {
        accessTokenCache.remove(email: normalized(email))
        _ = delete(service: accessService, account: email)
        _ = delete(service: refreshService, account: email)
        _ = delete(service: idService, account: email)
    }

    /// Deletes both account credentials off the caller's executor. Missing
    /// items are successful so an interrupted account removal can be retried.
    func removeTokens(email: String) async throws {
        accessTokenCache.remove(email: normalized(email))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.deletionQueue.async {
                let accessStatus = delete(service: accessService, account: email)
                let refreshStatus = delete(service: refreshService, account: email)
                let idStatus = delete(service: idService, account: email)
                let failure = [accessStatus, refreshStatus, idStatus].first {
                    $0 != errSecSuccess && $0 != errSecItemNotFound
                }
                if let failure {
                    continuation.resume(throwing: OAuthTokenStoreError.keychain(failure))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    /// Updates an existing item in place and adds one only when none exists. Deleting and
    /// re-adding would mint a new item whose access list trusts only this exact binary, which
    /// discards the user's "Always Allow" on every token refresh; and when the delete is
    /// refused, the add fails as a duplicate and every refresh fails.
    private func setPassword(_ value: String, service: String, account: String, metadata: Data? = nil) throws {
        let key = normalized(account)
        let data = Data(value.utf8)
        let query = identityQuery(service: service, account: key)
        var change: [String: Any] = [kSecValueData as String: data]
        if let metadata { change[kSecAttrGeneric as String] = metadata }
        let updateStatus = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw OAuthTokenStoreError.keychain(updateStatus)
        }
        var add = query
        add.merge(change) { _, new in new }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw OAuthTokenStoreError.keychain(status) }
    }

    private func password(service: String, account: String) throws -> String {
        var query = identityQuery(service: service, account: normalized(account))
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw OAuthTokenStoreError.keychain(status)
        }
        return value
    }

    private func delete(service: String, account: String) -> OSStatus {
        deleteItem(service, normalized(account))
    }

    private func identityQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func normalized(_ account: String) -> String {
        account.lowercased()
    }
}

/// Process-local cache for access tokens only. Values are cleared on sign-out
/// or authentication failure. A token with a Google-reported expiry stays
/// cached until replaced and is flagged for refresh once fewer than
/// `refreshMargin` seconds remain; one without (read back from the Keychain)
/// is dropped after the bounded `lifetime`.
final class OAuthAccessTokenMemoryCache: @unchecked Sendable {
    private struct Entry {
        let value: String
        /// Google-reported token expiry, when known.
        let tokenExpiresAt: Date?
        /// Local retention bound for tokens without a known expiry.
        let cachedUntil: Date
    }

    private let lock = NSLock()
    private let lifetime: TimeInterval
    private let refreshMargin: TimeInterval
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]

    init(
        lifetime: TimeInterval = 5 * 60,
        refreshMargin: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.lifetime = lifetime
        self.refreshMargin = refreshMargin
        self.now = now
    }

    func value(email: String) -> String? {
        lookup(email: email)?.token
    }

    func lookup(email: String) -> OAuthAccessTokenLookup? {
        lock.withLock {
            guard let entry = entries[email] else { return nil }
            let now = now()
            if let tokenExpiresAt = entry.tokenExpiresAt {
                return OAuthAccessTokenLookup(
                    token: entry.value,
                    needsRefresh: tokenExpiresAt.timeIntervalSince(now) < refreshMargin
                )
            }
            guard entry.cachedUntil > now else {
                entries[email] = nil
                return nil
            }
            return OAuthAccessTokenLookup(token: entry.value, needsRefresh: false)
        }
    }

    func store(_ value: String, email: String, expiresAt: Date? = nil) {
        lock.withLock {
            entries[email] = Entry(
                value: value,
                tokenExpiresAt: expiresAt,
                cachedUntil: now().addingTimeInterval(lifetime)
            )
        }
    }

    func remove(email: String) {
        lock.withLock {
            entries[email] = nil
        }
    }
}

enum OAuthTokenStoreError: Error, Equatable {
    case keychain(OSStatus)

    /// A log-safe description: the type name, plus the Keychain status for token-store
    /// failures. Other errors log only their type, since their descriptions can carry
    /// addresses or message content.
    static func diagnostic(_ error: Error) -> String {
        if case let .keychain(status) = error as? OAuthTokenStoreError {
            return "OAuthTokenStoreError.keychain(\(status))"
        }
        return String(describing: type(of: error))
    }
}
