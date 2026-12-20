// SPDX-License-Identifier: MIT

import CoreServices
import Foundation

extension NativeSwiftMailEngine {
    func startOAuth() async throws -> OAuthRequest {
        try await oauthClient.startOAuth()
    }

    func startOAuth(access: GoogleMailboxAccess) async throws -> OAuthRequest {
        try await oauthClient.startOAuth(access: access)
    }

    func googleAccess(accountID: Account.ID) async throws -> GoogleMailboxAccess {
        let account = try explicitAccount(id: accountID)
        let grant = try await oauthClient.access(for: account.email)
        if account.isMicrosoft && !grant.isMicrosoft { return MailboxAccess(microsoft: true, clientID: "") }
        return grant
    }

    func finishOAuth(callbackURL: String) async throws -> Account {
        let account = try await oauthClient.finishOAuth(callbackURL: callbackURL, accounts: persistence.accounts())
        try persistence.upsertAccount(account, makeActive: true)
        await accountLifecycle.reactivate(accountID: account.id, email: account.email)
        await syncScheduler.accountChanged(account.id)
        return account
    }

    func finishReconnectOAuth(callbackURL: String, expectedAccountID: Account.ID) async throws -> Account {
        let existingAccount = try explicitAccount(id: expectedAccountID)
        return try await withAccountWork(existingAccount) {
            let account: Account
            do {
                account = try await oauthClient.finishReconnectOAuth(
                    callbackURL: callbackURL,
                    expectedAccountID: expectedAccountID,
                    beforeTokenStore: { email in
                        try registerCredentialAlias(accountID: expectedAccountID, email: email)
                    }
                )
            } catch NativeOAuthClientError.accountMismatch {
                throw SwiftMailEngineReconnectError.accountMismatch
            }
            if normalizedEmail(account.email) != normalizedEmail(existingAccount.email) {
                try await removeStoredTokens(existingAccount.email)
            }
            try persistence.upsertAccount(account, makeActive: false)
            try clearCredentialAliases(accountID: expectedAccountID)
            return account
        }
    }

    func accounts() async throws -> [Account] {
        try persistence.accounts()
    }

    func switchAccount(id: String) async throws {
        guard try persistence.accounts().contains(where: { $0.id == id }) else {
            throw MailPersistenceError.accountNotFound(id: id)
        }
        let previousAccountID = try persistence.activeAccountID()
        if let previousAccountID, previousAccountID != id {
            await draftAutosaveCoordinator.fenceAccount(previousAccountID)
        }
        try persistence.setActiveAccount(id: id)
    }

    func activeAccountID() async throws -> String? {
        try persistence.activeAccountID()
    }

    func resumeSync(accountID: Account.ID) async throws {
        try await syncScheduler.resumeAndTrigger(accountID: accountID)
    }

    func removeAccount(id: Account.ID) async throws -> AccountRemovalResult {
        let existingAccounts = try persistence.accounts()
        guard let account = existingAccounts.first(where: { $0.id == id }) else {
            return AccountRemovalResult(
                accounts: existingAccounts,
                activeAccountID: try persistence.activeAccountID(),
                removed: false
            )
        }

        var removal: AccountLifecycleBarrier.Removal
        do {
            removal = try await accountLifecycle.beginRemoval(accountID: id)
        } catch {
            throw SwiftMailExplicitOperationError.accountNotFound
        }
        do {
            try await syncScheduler.pause(accountID: id)
            guard !(await draftAutosaveCoordinator.hasUnflushedChanges(id)),
                  try !persistence.hasUnfinishedWork(accountID: id) else { throw AccountHasUnfinishedWork() }
            if let queue = actionQueue as? NativeActionQueue { await queue.cancelDeadline(id) }
            let safeCredentialEmails = try removableCredentialEmails(for: account)
            for email in safeCredentialEmails {
                removal = try await accountLifecycle.extendRemoval(removal, email: email)
            }
            let cleanupMarkerKey = Self.outgoingAttachmentAccountCleanupMetaKeyPrefix + id
            try persistence.setMetaValue(
                accountID: "",
                key: cleanupMarkerKey,
                value: try outgoingAttachmentAccountCleanupMarkerValue(accountID: id, emails: safeCredentialEmails)
            )
            let activeAccountID = try removePersistedAccount(id)
            do {
                try await purgeRemovedAccount(id, emails: safeCredentialEmails)
                try persistence.deleteMetaValue(accountID: "", key: cleanupMarkerKey)
            } catch {
                AppLog.send.error("outgoing attachment cleanup failed after account removal: \(String(describing: type(of: error)), privacy: .public)")
            }
            let remainingAccounts = existingAccounts.filter { $0.id != id }
            await syncScheduler.clearPause(accountID: id)
            do {
                try await syncScheduler.triggerNow()
            } catch {
                AppLog.sync.error("post-removal sync trigger failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            emitEvent(EngineEvent(
                kind: .emailUpdated, accountID: activeAccountID, threadID: nil, newCount: nil
            ))
            await accountLifecycle.finishRemoval(removal, removed: true)
            return AccountRemovalResult(
                accounts: remainingAccounts,
                activeAccountID: activeAccountID,
                removed: true
            )
        } catch {
            if let accountStillExists = try? persistence.accounts().contains(where: { $0.id == id }),
               accountStillExists {
                try? persistence.deleteMetaValue(
                    accountID: "",
                    key: Self.outgoingAttachmentAccountCleanupMetaKeyPrefix + id
                )
            }
            await syncScheduler.clearPause(accountID: id)
            await accountLifecycle.finishRemoval(removal, removed: false)
            await syncScheduler.accountChanged(id)
            throw error
        }
    }

    func reconcilePendingOutgoingAttachmentAccountCleanup() async throws {
        let existingAccountIDs = Set(try persistence.accounts().map(\.id))
        var firstError: Error?
        for obligation in try persistence.metaValues(
            accountID: "",
            keyPrefix: Self.outgoingAttachmentAccountCleanupMetaKeyPrefix
        ) {
            guard let marker = try? JSONDecoder().decode(
                OutgoingAttachmentAccountCleanupMarker.self,
                from: Data(obligation.value.utf8)
            ), marker.status == "pendingRemoval"
            else {
                AppLog.send.error("invalid outgoing attachment account cleanup marker retained")
                continue
            }
            do {
                if !existingAccountIDs.contains(marker.accountID) {
                    try await purgeRemovedAccount(marker.accountID, emails: marker.credentialEmails ?? [])
                }
                try persistence.deleteMetaValue(accountID: "", key: obligation.key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    private func purgeRemovedAccount(_ id: String, emails: [String]) async throws {
        let retained = Set(try persistence.accounts().map { normalizedEmail($0.email) })
        for email in emails where !retained.contains(normalizedEmail(email)) {
            try await removeStoredTokens(email)
        }
        try? await CalendarAlerts.reconcile(id, storage: nil)
        try attachmentFileStore.removePreviews(accountID: id)
        try removeOutgoingAttachmentAccount(id)
    }

    private func outgoingAttachmentAccountCleanupMarkerValue(accountID: String, emails: [String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(OutgoingAttachmentAccountCleanupMarker(
            accountID: accountID,
            status: "pendingRemoval", credentialEmails: emails
        ))
        return String(decoding: data, as: UTF8.self)
    }

    private func removableCredentialEmails(for account: Account) throws -> [String] {
        let accounts = try persistence.accounts()
        let currentEmail = accounts.first { $0.id == account.id }?.email
        let aliases = try credentialAliases(accountID: account.id)
        let protected = Set(accounts.filter { $0.id != account.id }.map { normalizedEmail($0.email) })
        let candidates = Set([account.email, currentEmail].compactMap { $0 } + aliases)
        return candidates.filter { !protected.contains(normalizedEmail($0)) }.sorted()
    }
}
