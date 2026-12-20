import Foundation
import Security

struct GoogleOAuthTokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let idToken: String?
    let expirationDate: Date

    func hasUsableAccessToken(
        at date: Date = Date(),
        expirationLeeway: TimeInterval = 60
    ) -> Bool {
        !accessToken.isEmpty && expirationDate.timeIntervalSince(date) > expirationLeeway
    }
}

protocol GoogleOAuthTokenStoring: Sendable {
    func save(_ tokens: GoogleOAuthTokens, for account: String) async throws
    func load(for account: String) async throws -> GoogleOAuthTokens
    func delete(for account: String) async throws
    func accounts() async throws -> [String]
}

actor KeychainGoogleOAuthTokenStore: GoogleOAuthTokenStoring {
    private let service: String

    init(service: String = "app.zenmail.ios.google-oauth") {
        self.service = service
    }

    func save(_ tokens: GoogleOAuthTokens, for account: String) throws {
        let account = try normalizedAccount(account)
        let encoded = try JSONEncoder().encode(tokens)
        let query = identityQuery(account: account)
        let updates: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw GoogleOAuthTokenStoreError.keychain(updateStatus)
        }

        var item = query
        item[kSecValueData as String] = encoded
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrSynchronizable as String] = kCFBooleanFalse
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw GoogleOAuthTokenStoreError.keychain(addStatus)
        }
    }

    func load(for account: String) throws -> GoogleOAuthTokens {
        let account = try normalizedAccount(account)
        var query = identityQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            throw GoogleOAuthTokenStoreError.notFound
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw GoogleOAuthTokenStoreError.keychain(status)
        }

        do {
            return try JSONDecoder().decode(GoogleOAuthTokens.self, from: data)
        } catch {
            throw GoogleOAuthTokenStoreError.corruptRecord
        }
    }

    func delete(for account: String) throws {
        let account = try normalizedAccount(account)
        let status = SecItemDelete(identityQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GoogleOAuthTokenStoreError.keychain(status)
        }
    }

    func accounts() throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw GoogleOAuthTokenStoreError.keychain(status)
        }

        let rows: [[String: Any]]
        if let multiple = result as? [[String: Any]] {
            rows = multiple
        } else if let single = result as? [String: Any] {
            rows = [single]
        } else {
            throw GoogleOAuthTokenStoreError.invalidQueryResult
        }

        return rows.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    private func identityQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func normalizedAccount(_ account: String) throws -> String {
        let normalized = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            throw GoogleOAuthTokenStoreError.invalidAccount
        }
        return normalized
    }
}

enum GoogleOAuthTokenStoreError: Error, Equatable, Sendable {
    case corruptRecord
    case invalidAccount
    case invalidQueryResult
    case keychain(OSStatus)
    case notFound
}
