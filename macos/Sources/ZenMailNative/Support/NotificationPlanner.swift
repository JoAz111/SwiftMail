// SPDX-License-Identifier: MIT

// Decides whether an engine event merits a user notification and supplies its copy.
// Posting and authorization remain in `Notifier`, keeping this policy deterministic
// and unit-testable.

import Foundation

/// Locally persisted message identity used to turn a generic new-mail event
/// into a useful communication notification. Avatar data is optional because
/// Contacts matching and the plain sender/subject fallback must still work
/// when a favicon has not been cached.
struct NewMailNotificationMetadata: Equatable, Sendable {
    let senderName: String
    let senderEmail: String
    let subject: String
    let avatarData: Data?

    var displayName: String {
        let name = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name
        }
        let email = senderEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return email.isEmpty ? "New email" : email
    }

    var subjectLine: String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(No subject)" : trimmed
    }

    var normalizedSenderEmail: String? {
        let email = senderEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return email.isEmpty ? nil : email
    }
}

/// What a notification should say, decided separately from how it's posted
/// so the policy is unit-testable without UNUserNotificationCenter.
struct NotificationContent: Equatable, Sendable {
    let title: String
    let body: String
}

enum NotificationPlanner {
    /// New-mail notifications fire whenever a sync lands a new Inbox thread.
    /// Foreground presentation is handled by the notification-center delegate.
    /// Full-sync backfills are excluded: they report existing threads (so the
    /// store reloads), not newly arrived mail.
    static func plan(
        for event: EngineEvent,
        newMail metadata: NewMailNotificationMetadata? = nil
    ) -> NotificationContent? {
        switch event.kind {
        case .reauthRequired:
            return NotificationContent(
                title: "Reconnect SwiftMail",
                body: "Open SwiftMail to reconnect your account."
            )
        case .newMail:
            guard event.threadID != nil else { return nil }
            if let metadata {
                return NotificationContent(
                    title: metadata.displayName,
                    body: metadata.subjectLine
                )
            }
            let count = max(1, event.newCount ?? 1)
            return NotificationContent(
                title: count == 1 ? "New email" : "\(count) new emails in this thread",
                body: "Open, archive, or mark it read."
            )
        case .syncStart, .syncProgress, .syncCompleted, .syncError, .emailUpdated,
             .emailUnsnoozed, .draftDurabilityDegraded, .draftDurabilityRecovered, .actionRejected:
            return nil
        }
    }
}
