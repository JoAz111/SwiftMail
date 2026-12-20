// SPDX-License-Identifier: MIT

import Foundation

/// One Gmail history record's label change on one message.
struct MailHistoryLabelDelta: Equatable, Sendable {
    /// The history record's ID; records at or below a thread's stored history ID are already in it.
    let historyID: UInt64
    let threadID: String
    let messageID: String
    let added: [String]
    let removed: [String]
}

/// What applying history label deltas did.
struct MailHistoryApplication: Equatable, Sendable {
    /// Threads whose confirmed labels changed locally.
    let changedThreadIDs: Set<String>
    /// Threads the deltas could not be applied to (thread or message not cached); fetch them.
    let threadsNeedingFetch: Set<String>
}

/// Result of staging a mailbox action: the local change and its durable intent, committed together.
struct MailboxIntentStage: Equatable, Sendable {
    /// False when the thread already looked the way the action asks; nothing is sent to Gmail.
    let didChangeThread: Bool
    /// The intent carrying the change: newly staged, or the active duplicate this press repeats.
    let action: NativeUserAction?
}

struct MailboxIndexMigrationProgress: Sendable {
    /// True only when every row has reached the current index version.
    let isComplete: Bool
    /// True when the remaining rows deliberately retain their old index while
    /// Gmail reconciles an ambiguous archived+INBOX state.
    let hasProtectedRows: Bool
}

/// A bounded, resumable compatibility candidate whose cached mailbox fields
/// disagree with its cached Gmail labels. The expected state lets a later
/// remote-label reconciliation avoid overwriting a current local action.
struct LegacyInboxProjectionRepairCandidate: Sendable, Equatable {
    let accountID: String
    let threadID: String
    let expectedLabelIDs: [String]
    let expectedMailboxMutationRevision: Int64
    let expectedUpdatedAt: Date
}

/// One opaque-cursor page of legacy mailbox candidates. The cursor is only
/// advanced after every remote response in this batch is known.
struct LegacyInboxProjectionRepairBatch: Sendable {
    /// The actual durable marker value observed when this page was read.
    let markerValue: String
    /// The logical cursor to resume after a same-launch blocked page. This is
    /// normally identical to `markerValue`; a blocked marker wraps it.
    let resumeMarkerValue: String
    let candidates: [LegacyInboxProjectionRepairCandidate]
    let isComplete: Bool
}

enum LegacyInboxProjectionRemoteState: Sendable {
    case labels([String])
    /// Gmail confirmed the thread no longer exists. The conditional apply
    /// removes the stale cache row before allowing the cursor to progress.
    case missing
}

struct LegacyInboxProjectionRepairApplyResult: Sendable {
    struct UpdatedThread: Sendable {
        let accountID: String
        let threadID: String
    }

    let didAdvanceCursor: Bool
    let updatedThreads: [UpdatedThread]
}

enum NativeDraftDeletePreparation: Equatable, Sendable {
    case localTombstoned
    case remote(gmailDraftID: String)
}

struct DraftRemoteCreateReservation: Equatable, Sendable {
    let draft: DraftRecord
    let requiresDuplicateCleanup: Bool
}

enum DraftCreateNoMatchResult: Equatable, Sendable {
    case waiting(DraftRecord)
    case createEligible(DraftRecord)
}

enum DraftTerminalNoMatchResult: Equatable, Sendable {
    case waiting
    case cleanupEligible
}

enum MailPersistenceError: Error {
    case loadFailed(Error)
    case invalidAccountScopedModel(expected: [String], actual: [String])
    case projectionBackfillFailed(Error)
    case projectionMigrationRequired
    case operationRecoveryFailed(Error)
    case accountNotFound(id: String)
    case invalidLabelID
}

enum DomainAvatarCacheEntry: Equatable, Sendable {
    case missing
    case fallback
    case image(Data)
}

struct AttachmentRepairRecord: Equatable, Sendable {
    let rowURI: URL
    let accountID: String
    let messageID: String
    let attachmentID: String
    let filename: String
    let mimeType: String
    let sizeBytes: Int64
    let contentID: String?
    let inline: Bool
    /// Legacy schema field; remove at the next Core Data model-version bump.
    /// Cache reuse is deterministic and does not consult this path.
    let downloadedPath: String?
}

struct IndexedContactCandidate {
    let accountID: String
    let email: String
    var displayName: String?
    var firstSeenAt: Date
    var nameSeenAt: Date?
    var lastSeenAt: Date
}

enum AttachmentRepairPersistenceError: Error, Equatable, Sendable {
    case ambiguousOrCorruptRecord
    case invalidRowURI
    case rowNotFound
    case collision
    case staleState
}
