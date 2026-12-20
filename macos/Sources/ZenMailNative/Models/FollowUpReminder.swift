// SPDX-License-Identifier: MIT
//
// This file defines the Follow Up Reminder domain value types used across the native engine and UI. These types describe state and contracts; network and persistence behavior belongs to the surrounding services.

import Foundation

struct FollowUpReminder: Equatable, Sendable {
    let accountID: Account.ID
    let threadID: MailThread.ID
    let createdAt: Date
    let dueAt: Date
    let senderIdentity: String
}

struct FollowUpResurfaceRollback: Equatable, Sendable {
    let accountID: Account.ID
    let threadID: MailThread.ID
    /// The unsnooze intent the resurface staged, deleted on rollback while still pending. `nil`
    /// when the resurface joined an intent that was already active.
    let stagedActionID: String?
    let snoozedUntil: Date?
    let wasFollowUp: Bool
    let scheduledDueAt: Date?
}

enum FollowUpReminderPolicy {
    static func hasNewerInboundReply(
        _ reminder: FollowUpReminder,
        messages: [MailMessage]
    ) -> Bool {
        let ownIdentity = reminder.senderIdentity.lowercased()
        return messages.contains { message in
            guard Date(timeIntervalSince1970: TimeInterval(message.timestamp)) > reminder.createdAt,
                  let sender = message.senderEmail?.lowercased()
            else { return false }
            return sender != ownIdentity
        }
    }
}
