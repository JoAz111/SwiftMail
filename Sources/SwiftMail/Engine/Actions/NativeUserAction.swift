// SPDX-License-Identifier: MIT

// Defines the durable action-queue records shared by engine and persistence. Execution,
// retry classification, and Gmail mutations remain in `NativeActionQueue`; these values
// are Codable or immutable snapshots only.

import Foundation

enum NativeActionKind: String, Codable, Equatable, Sendable {
    case archive
    case snooze
    case unsnooze
    case markRead
    case markUnread
    case trash
    case untrash
    case markSpam
    case unmarkSpam
    case star
    case unstar
    case applyLabel
    case removeLabel
    case send
}

/// Rows written before rollback became the prediction fold also carry `originalLabelIDs`,
/// `expectedOptimisticLabelIDs`, `expectedMailboxMutationRevision`, and `predecessorActionID`;
/// decoding ignores those keys.
struct NativeUserActionPayload: Codable, Equatable, Sendable {
    let threadID: String
    let messageIDs: [String]
    let until: Int64?
    let labelID: String?
    let sendEmail: OutgoingEmail?

    init(
        threadID: String,
        messageIDs: [String],
        until: Int64?,
        labelID: String? = nil,
        sendEmail: OutgoingEmail? = nil
    ) {
        self.threadID = threadID
        self.messageIDs = messageIDs
        self.until = until
        self.labelID = labelID
        self.sendEmail = sendEmail
    }

    private enum CodingKeys: String, CodingKey {
        case threadID, messageIDs, until, labelID, sendEmail
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threadID = try container.decode(String.self, forKey: .threadID)
        messageIDs = try container.decode([String].self, forKey: .messageIDs)
        until = try container.decodeIfPresent(Int64.self, forKey: .until)
        labelID = try container.decodeIfPresent(String.self, forKey: .labelID)
        sendEmail = try container.decodeIfPresent(OutgoingEmail.self, forKey: .sendEmail)
    }
}

struct NativeUserAction: Equatable, Sendable {
    let actionID: String
    let accountID: String
    let kind: NativeActionKind
    let targetID: String
    let status: ActionStatus
    let tryCount: Int
    let lastError: String?
    let executeAfter: Date?
    let dedupeKey: String
    let operationRequestID: UUID?
    let payload: NativeUserActionPayload
    let createdAt: Date
    let updatedAt: Date
    /// Transport failures while online; see `NativeActionQueue.maxTransportAttempts`.
    var transportFailures = 0
}

struct NativeActionEnqueueResult: Equatable, Sendable {
    let action: NativeUserAction
    let inserted: Bool
}

enum NativeQueuedActionDedupeReason: Equatable, Sendable {
    case new
    case activeSemanticAction
}

struct NativeQueuedActionReceipt: Equatable, Sendable {
    let actionID: String
    let status: ActionStatus
    let inserted: Bool
    let dedupeReason: NativeQueuedActionDedupeReason
}
