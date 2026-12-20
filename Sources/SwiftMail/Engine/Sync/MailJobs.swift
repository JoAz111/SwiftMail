// SPDX-License-Identifier: MIT

import Foundation

extension NativeSyncScheduler {
    /// Keep a slow folder import from delaying another provider's inbox.
    /// beginRun already coalesces callers and serializes passes for each account.
    func synchronizeMail(_ accounts: [Account], target: Account.ID?,
                         sync: @escaping @Sendable (Account) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            var count = 0
            for account in accounts {
                try Task.checkCancellation()
                guard target == nil || target == account.id else { continue }
                if count == 3 {
                    _ = try await group.next()
                    count -= 1
                }
                guard shouldSync(accountID: account.id, targetAccountID: target),
                      (mailRetry[account.id]?.due ?? .distantPast) <= Date() else { continue }
                count += 1
                group.addTask {
                    do {
                        try await sync(account)
                        await self.recordRetry(account.id, nil)
                    } catch {
                        try Task.checkCancellation()
                        await self.recordRetry(account.id, SyncRetry.transient(error))
                        AppLog.sync.error("Account sync failed. Scheduled sync will retry.")
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    private func recordRetry(_ id: String, _ reason: SyncRetryReason?) {
        guard let reason else { mailRetry[id] = nil; return }
        mailRetry[id, default: SyncRetry()].postpone(until: reason.deadline)
    }
}
