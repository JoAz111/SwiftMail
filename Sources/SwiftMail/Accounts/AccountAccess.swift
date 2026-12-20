// SPDX-License-Identifier: MIT

import CoreServices
import Foundation

extension NativeSwiftMailEngine {
    func withAccountWork<Value: Sendable>(
        _ account: Account,
        operation: () async throws -> Value
    ) async throws -> Value {
        let lease: AccountLifecycleBarrier.Lease
        do {
            lease = try await accountLifecycle.acquire(accountID: account.id)
        } catch {
            throw SwiftMailExplicitOperationError.accountNotFound
        }
        do {
            let value = try await operation()
            await accountLifecycle.release(lease)
            return value
        } catch {
            await accountLifecycle.release(lease)
            throw error
        }
    }

    func activeAccount() throws -> Account? {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return nil
        }
        return try persistence.accounts().first(where: { $0.id == activeAccountID })
    }

    func truthy(_ value: String?) -> Bool {
        Self.truthyMetaValue(value)
    }

    static func truthyMetaValue(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["1", "true", "yes", "on"].contains(value.lowercased())
    }

    func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func registerCredentialAlias(accountID: Account.ID, email: String) throws {
        let normalized = normalizedEmail(email)
        guard try !persistence.accounts().contains(where: {
            $0.id != accountID && normalizedEmail($0.email) == normalized
        }) else {
            throw CredentialAliasRegistrationError.emailOwnedByAnotherAccount
        }
        var aliases = try credentialAliases(accountID: accountID)
        aliases.append(normalized)
        let data = try JSONEncoder().encode(Array(Set(aliases)).sorted())
        try persistence.setMetaValue(
            accountID: accountID,
            key: Self.credentialAliasesMetaKey,
            value: String(decoding: data, as: UTF8.self)
        )
    }

    func credentialAliases(accountID: Account.ID) throws -> [String] {
        guard let value = try persistence.metaValue(
            accountID: accountID,
            key: Self.credentialAliasesMetaKey
        ) else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(value.utf8))
    }

    func clearCredentialAliases(accountID: Account.ID) throws {
        try persistence.setMetaValue(
            accountID: accountID,
            key: Self.credentialAliasesMetaKey,
            value: "[]"
        )
    }

    func draftService(for account: Account) throws -> any NativeGmailDraftService {
        let service = gmailServiceFactory(account)
        guard let draftService = service as? any NativeGmailDraftService else {
            throw NativeSwiftMailEngineError.customGmailServiceFactoryRequiresExplicitDraftService
        }
        return draftService
    }
}
