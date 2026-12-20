// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    static func accountEntity() -> NSEntityDescription {
        entity("Account", [
            attr("accountID", defaultValue: ""),
            attr("email", defaultValue: ""),
            attr("displayName", optional: true),
            attr("avatarColor", optional: true),
            attr("position", .integer64AttributeType, defaultValue: Int64(0)),
            // Matches `upsertAccount`'s own behavior for a freshly inserted,
            // not-yet-activated account.
            attr("isActive", .booleanAttributeType, defaultValue: false),
            attr("historyID", optional: true),
            // Matches the literal `false` `upsertAccount` sets for every
            // newly inserted account.
            attr("needsFullSync", .booleanAttributeType, defaultValue: false),
        ], constraints: [["accountID"], ["email"]])
    }

    static func threadEntity() -> NSEntityDescription {
        let entity = entity("Thread", [
            attr("accountID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            // Gmail's labels for this thread as of the newest committed read. The prediction fold
            // uses them only when per-message labels are unavailable.
            attr("confirmedLabels", optional: true),
            attr("subject", defaultValue: ""),
            attr("snippet", optional: true),
            attr("labels", optional: true),
            // Matches `insertLocalSentMessage`'s own `?? false` fallback for
            // a freshly inserted thread.
            attr("unread", .booleanAttributeType, defaultValue: false),
            attr("starred", .booleanAttributeType, defaultValue: false),
            attr("archived", .booleanAttributeType, defaultValue: false),
            // Retained solely to preserve compatibility with existing local
            // stores. No active mail projection reads or writes this value.
            attr("screener", .booleanAttributeType, defaultValue: false),
            attr("snoozedUntil", .dateAttributeType, optional: true),
            attr("lastMessageAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("historyID", optional: true),
            attr("updatedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("projectionVersion", .integer64AttributeType, defaultValue: Int64(0)),
            attr("mailboxMutationRevision", .integer64AttributeType, defaultValue: Int64(0)),
            attr("mailboxIndexVersion", .integer64AttributeType, defaultValue: Int64(0)),
            attr("inInbox", .booleanAttributeType, defaultValue: false),
            attr("inSent", .booleanAttributeType, defaultValue: false),
            attr("inDraft", .booleanAttributeType, defaultValue: false),
            attr("inSpam", .booleanAttributeType, defaultValue: false),
            attr("inTrash", .booleanAttributeType, defaultValue: false),
            attr("latestSenderName", optional: true),
            attr("latestSenderEmail", optional: true),
            attr("latestGmailMessageID", optional: true),
            attr("messageCount", .integer64AttributeType, defaultValue: Int64(0)),
            attr("participantNames", optional: true),
            attr("attachmentNames", optional: true),
            attr("aiCategory", optional: true),
            attr("followUp", .booleanAttributeType, defaultValue: false),
            attr("followUpDueAt", .dateAttributeType, optional: true),
        ], constraints: [["accountID", "threadID"]])

        return entity
    }

    static func messageEntity() -> NSEntityDescription {
        entity("Message", [
            attr("accountID", defaultValue: ""),
            attr("gmailMessageID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            attr("rfcMessageID", optional: true),
            attr("inReplyTo", optional: true),
            attr("references", optional: true),
            attr("senderName", optional: true),
            attr("senderEmail", optional: true),
            attr("recipients", optional: true),
            attr("calendarInvite", optional: true),
            attr("date", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("labels", optional: true),
            attr("bodyPreview", optional: true),
        ], constraints: [["accountID", "gmailMessageID"]])
    }

    static func messageContentEntity() -> NSEntityDescription {
        entity("MessageContent", [
            attr("accountID", defaultValue: ""),
            attr("gmailMessageID", defaultValue: ""),
            attr("bodyHTML", optional: true),
            attr("bodyText", optional: true),
            attr("sanitizedHTML", optional: true),
            attr("summaryText", optional: true),
            attr(
                "sourceRevision",
                .integer64AttributeType,
                defaultValue: Int64(0)
            ),
        ], constraints: [["accountID", "gmailMessageID"]])
    }

    static func attachmentEntity() -> NSEntityDescription {
        entity("Attachment", [
            attr("accountID", defaultValue: ""),
            attr("gmailMessageID", defaultValue: ""),
            attr("attachmentID", defaultValue: ""),
            attr("filename", defaultValue: ""),
            attr("mimeType", defaultValue: ""),
            attr("sizeBytes", .integer64AttributeType, defaultValue: Int64(0)),
            attr("contentID", optional: true),
            // Legacy-only compatibility column. Remove with the next batched
            // model-version bump; deterministic cache lookup does not use it.
            attr("downloadedPath", optional: true),
            attr("inline", .booleanAttributeType, defaultValue: false),
        ], constraints: [["accountID", "gmailMessageID", "attachmentID"]])
    }

    /// Retained unchanged so older local stores open without a destructive
    /// Core Data migration. No active feature reads or writes this entity.
    static func legacySenderDecisionEntity() -> NSEntityDescription {
        entity("SenderRule", [
            attr("accountID", defaultValue: ""),
            attr("pattern", defaultValue: ""),
            attr("action", defaultValue: ""),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "pattern"]])
    }

    static func snoozedItemEntity() -> NSEntityDescription {
        let entity = entity("SnoozedItem", [
            attr("accountID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            attr("snoozedUntil", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "threadID"]])

        let bySnoozedUntil = NSFetchIndexDescription(
            name: "bySnoozedUntil",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["snoozedUntil"]!, collationType: .binary),
            ]
        )
        entity.indexes = [bySnoozedUntil]
        return entity
    }

    static func followUpReminderEntity() -> NSEntityDescription {
        let entity = entity("FollowUpReminder", [
            attr("accountID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("dueAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("senderIdentity", defaultValue: ""),
        ], constraints: [["accountID", "threadID"]])
        entity.indexes = [
            NSFetchIndexDescription(
                name: "byAccountDueAt",
                elements: [
                    NSFetchIndexElementDescription(
                        property: entity.attributesByName["accountID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: entity.attributesByName["dueAt"]!,
                        collationType: .binary
                    ),
                ]
            )
        ]
        return entity
    }
}
