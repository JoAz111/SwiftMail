// SPDX-License-Identifier: MIT

import Foundation

enum DraftMode: String, Codable, Equatable, Hashable, Sendable {
    case compose
    case reply
    case replyAll = "reply_all"
}

struct AccountHasUnfinishedWork: Error {}

enum DraftSyncState: String, Codable, Equatable, Sendable {
    case dirty
    case creating
    case createUncertain
    case synced
    case deletePending
    case tombstoned
}

typealias MailOperationDraftSyncState = DraftSyncState

struct DraftSaveRequest: Equatable, Sendable {
    let draftID: String
    let mode: DraftMode
    let threadID: String?
    let replyToRFCMessageID: String?
    let to: [String]
    let cc: [String]
    let bcc: [String]
    let subject: String
    let bodyHTML: String
    var attachments: [OutgoingAttachment] = []
}

struct DraftRecord: Equatable, Sendable {
    let draftID: String
    let mode: DraftMode
    let threadID: String?
    let replyToRFCMessageID: String?
    let gmailDraftID: String?
    let to: [String]
    let cc: [String]
    let bcc: [String]
    let subject: String
    let bodyHTML: String
    let syncState: DraftSyncState
    let updatedAt: Date
    var createdAt: Date = Date(timeIntervalSince1970: 0)
    var attachments: [OutgoingAttachment] = []
    var requiresRemoteCreate: Bool = false
    var terminalCreateMayBeUnresolved: Bool = false
}

enum DraftRemoteCompletionResult: Equatable, Sendable {
    case synchronized(DraftRecord)
    case identifierAssociatedButNewerLocalContent(DraftRecord)
    case terminal(DraftRecord)
    case missing
}

/// Account reconnect failures that callers may safely handle without knowing
/// which OAuth implementation backs the engine.
enum SwiftMailEngineReconnectError: Error, Equatable, Sendable {
    case accountMismatch
    case unavailable
}

struct AccountRemovalResult: Equatable, Sendable {
    let accounts: [Account]
    let activeAccountID: Account.ID?
    let removed: Bool
}

enum SwiftMailEngineAccountLifecycleError: Error, Equatable, Sendable {
    case unsupported
}

enum SwiftMailExplicitOperationError: Error, Equatable, Sendable {
    case unsupported
    case accountNotFound
    case resourceNotFound
    case threadHasNoMessages
    case tooManyThreadMessages
    case previousActionFailed
    case alreadyExists
    case reconciliationRequired
}

enum NativeMailboxActionResult: Equatable, Sendable {
    case accepted
    case completed
    case alreadyInDesiredState
}

enum NativeDraftDeletionResult: Equatable, Sendable {
    case localTombstoned
    case remoteDeleted
    case remoteAlreadyAbsent
}

enum NativeDraftDeletionError: Error, Equatable, Sendable {
    case transient
    case permanent
    case cancelled
}

enum NativeDraftCreateError: Error, Equatable, Sendable {
    case uncertain
}
