// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    /// Sweeps `account`'s expired snoozes: clears the local snooze state so
    /// the thread re-enters the inbox projection immediately, enqueues the
    /// remote `.unsnooze` (Gmail `batchModify addLabelIDs: ["INBOX"]` +
    /// `removeSnoozedItem`), and emits `.emailUnsnoozed` for the UI. Called
    /// from the sync heartbeat, so it takes an explicit `account` rather than
    /// relying on the active account. Idempotent: once a thread's
    /// SnoozedItem row is removed (by the `.unsnooze` executor), it no longer
    /// matches the expired-scan, so re-running this is a no-op for it.
    func unsnoozeExpired(account: Account, now: Date = Date()) async throws {
        try persistence.reapExpiredOrphanedSnoozes(accountID: account.id, now: now)
        let expiredThreadIDs = try persistence.expiredSnoozedThreadIDs(accountID: account.id, now: now)
        for threadID in expiredThreadIDs {
            let messageIDs = try persistence.messageIDsForThread(accountID: account.id, threadID: threadID)
            guard !messageIDs.isEmpty else { continue }
            let requestID = UUID()
            let payload = NativeUserActionPayload(threadID: threadID, messageIDs: messageIDs, until: nil)
            _ = try persistence.stageMailboxIntent(
                accountID: account.id,
                kind: .unsnooze,
                dedupeKey: "unsnooze:\(threadID)",
                payload: payload,
                operationRequestID: requestID
            )
            _ = try await actionQueue.enqueueAndRun(
                kind: .unsnooze,
                targetID: threadID,
                dedupeKey: "unsnooze:\(threadID)",
                payload: payload,
                account: account,
                requestID: requestID
            )
            emitEvent(EngineEvent(kind: .emailUnsnoozed, accountID: account.id, threadID: threadID, newCount: nil))
        }
    }

    /// Runs only after a successful account sync, so a newly arrived reply is
    /// observed before deciding to resurface the thread. The local projection
    /// updates before the existing unsnooze queue reaches Gmail; if queueing
    /// itself fails, the exact prior labels and marker are restored.
    func processDueFollowUpReminders(account: Account, now: Date) async throws {
        let reminders = try persistence.dueFollowUpReminders(accountID: account.id, now: now, limit: 25)
        for reminder in reminders {
            try Task.checkCancellation()
            let messages = try persistence.messageProjection(
                accountID: account.id,
                threadID: reminder.threadID
            )
            if FollowUpReminderPolicy.hasNewerInboundReply(reminder, messages: messages) {
                try persistence.removeFollowUpReminder(accountID: account.id, threadID: reminder.threadID)
                continue
            }
            let messageIDs = try persistence.messageIDsForThread(
                accountID: account.id,
                threadID: reminder.threadID
            )
            guard !messageIDs.isEmpty else {
                try persistence.removeFollowUpReminder(accountID: account.id, threadID: reminder.threadID)
                continue
            }
            let requestID = UUID()
            guard let rollback = try persistence.prepareFollowUpResurface(
                reminder,
                messageIDs: messageIDs,
                requestID: requestID
            ) else {
                try persistence.removeFollowUpReminder(accountID: account.id, threadID: reminder.threadID)
                continue
            }
            do {
                _ = try await actionQueue.enqueueAndRun(
                    kind: .unsnooze, targetID: reminder.threadID,
                    dedupeKey: "unsnooze:\(reminder.threadID)",
                    payload: .init(threadID: reminder.threadID, messageIDs: messageIDs, until: nil),
                    account: account, requestID: requestID
                )
                try persistence.removeFollowUpReminder(
                    accountID: account.id,
                    threadID: reminder.threadID,
                    clearResurfacedFlag: false
                )
                emitEvent(EngineEvent(
                    kind: .emailUnsnoozed, accountID: account.id, threadID: reminder.threadID,
                    newCount: nil
                ))
            } catch {
                try persistence.rollbackFollowUpResurface(rollback)
                throw error
            }
        }
    }
}
