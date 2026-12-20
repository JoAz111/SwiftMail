// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func archive(threadID: String) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await archive(threadID: threadID, accountID: account.id, requestID: UUID())
        } catch SwiftMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func archive(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .archive,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: nil
        )
    }

    func markRead(threadID: String) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await markRead(threadID: threadID, accountID: account.id, requestID: UUID())
        } catch SwiftMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func markRead(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .markRead,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: nil
        )
    }

    func markUnread(threadID: String) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await markUnread(threadID: threadID, accountID: account.id, requestID: UUID())
        } catch SwiftMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func markUnread(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .markUnread,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: nil
        )
    }

    func snooze(threadID: String, until: Int64) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await snooze(threadID: threadID, until: until, accountID: account.id, requestID: UUID())
        } catch SwiftMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func snooze(threadID: String, until: Int64, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .snooze,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: until
        )
    }

    func setFollowUpReminder(
        threadID: String,
        dueAt: Int64?,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await mailboxMutationSequencer.run(accountID: accountID, threadID: threadID) {
            let account = try self.explicitAccount(id: accountID)
            return try await self.withAccountWork(account) {
                guard try self.persistence.threadExists(accountID: accountID, threadID: threadID) else {
                    throw SwiftMailExplicitOperationError.resourceNotFound
                }
                if let dueAt {
                    try self.persistence.upsertFollowUpReminder(FollowUpReminder(
                        accountID: accountID,
                        threadID: threadID,
                        createdAt: self.now(),
                        dueAt: Date(timeIntervalSince1970: TimeInterval(dueAt)),
                        senderIdentity: account.email
                    ))
                } else {
                    try self.persistence.removeFollowUpReminder(
                        accountID: accountID,
                        threadID: threadID
                    )
                }
                return .accepted
            }
        }
    }

    func trash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .trash, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func untrash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .untrash, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func markSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .markSpam, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func unmarkSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .unmarkSpam, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func star(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .star, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func unstar(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .unstar, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func applyLabel(
        threadID: String, labelID: String, accountID: String, requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .applyLabel, threadID: threadID, accountID: accountID,
            requestID: requestID, until: nil, labelID: labelID
        )
    }

    func removeLabel(
        threadID: String, labelID: String, accountID: String, requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .removeLabel, threadID: threadID, accountID: accountID,
            requestID: requestID, until: nil, labelID: labelID
        )
    }
}
