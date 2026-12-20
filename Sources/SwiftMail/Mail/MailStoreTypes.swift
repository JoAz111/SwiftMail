// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    struct PrefetchedMailbox: Sendable {
        let mailbox: Mailbox
        let page: MailThreadPage
    }

    /// The edge discarded after an adjacent page expands a bounded window.
    enum ThreadWindowTrimEdge: Sendable {
        case newer
        case older
    }

    /// The chronological edge requested when a viewport approaches its boundary.
    enum ThreadWindowLoadEdge: Equatable, Sendable {
        case newer
        case older
    }

    /// Direction of travel through the newest-first thread list.
    enum ThreadScrollDirection: Sendable {
        case newer
        case older
    }

    /// Cursor continuation and in-flight state for one cached thread list.
    ///
    /// Rows remain in `threadCache` because optimistic mutations already update
    /// that shared source of truth. This metadata describes only what surrounds
    /// the bounded array and never duplicates its thread models.
    struct ThreadWindowState: Sendable {
        var hasNewer: Bool
        var hasOlder: Bool
        var loadingNewer = false
        var loadingOlder = false
        var pendingTrimEdge: ThreadWindowTrimEdge?
    }

    struct PrefetchedMessages: Sendable {
        let threadID: MailThread.ID
        let payload: ReadingPanePayload
    }

    struct ReadingPanePayload: Sendable {
        let snapshot: ReadingPaneSnapshot
        let retainedCost: Int
    }

    enum MessagePrefetchSource: Sendable {
        case local
        case remote
    }

    struct MessagePrefetchJob: Sendable {
        let threadID: MailThread.ID
        let source: MessagePrefetchSource
    }

    enum ReadIntent: Equatable, Sendable {
        case demand
        case speculative
    }

    struct MailboxPageReadKey: Hashable, Sendable {
        let accountID: Account.ID?
        let mailboxID: Mailbox.ID
        let cacheGeneration: UInt64
    }

    struct ReadingPaneReadKey: Hashable, Sendable {
        let accountID: Account.ID?
        let threadID: MailThread.ID
        let cacheGeneration: UInt64
    }

    struct ActiveRead<Value: Sendable> {
        let token: UInt64
        let intent: ReadIntent
        let task: Task<Value, Error>

        func promotedToDemand() -> Self {
            Self(token: token, intent: .demand, task: task)
        }
    }

    enum SendOperationError: LocalizedError {
        case missingDraft
        case failed

        var errorDescription: String? {
            switch self {
            case .missingDraft: "The draft could not be prepared for sending."
            case .failed: "The message could not be sent."
            }
        }
    }

    struct DraftOperationKey: Hashable, Sendable {
        let accountID: Account.ID
        let draftID: String
    }

    struct ThreadMutationKey: Hashable, Sendable {
        let accountID: Account.ID
        let threadID: MailThread.ID
    }

    struct LabelMutationKey: Hashable, Sendable {
        let accountID: Account.ID
        let threadID: MailThread.ID
        let labelID: GmailLabel.ID
    }

    enum SerializedMutationKey: Hashable, Sendable {
        case unread(ThreadMutationKey)
        case starred(ThreadMutationKey)
        case followUp(ThreadMutationKey)
        case label(LabelMutationKey)
    }

    struct DraftOperationTail {
        let token: UInt64
        let completion: Task<Void, Never>
    }
    struct SerializedMutationTail {
        let token: UInt64
        let completion: Task<Void, Never>
    }
    struct AttachmentPreparation {
        let token: UUID
        let task: Task<PreparedForwardContent, Error>
        var consumed: Bool
    }
    enum ReversibleMutationOutcome: Equatable {
        case pending
        case succeeded
        case failed
    }
    struct ReversibleMutation<Value: Equatable> {
        let token: UUID
        let desiredValue: Value
        var outcome: ReversibleMutationOutcome = .pending
    }
    struct ReversibleMutationState<Value: Equatable> {
        let baselineValue: Value
        var mutations: [ReversibleMutation<Value>]
    }
    struct FollowUpProjection: Equatable {
        let dueAt: Date?
        let isFollowUp: Bool
    }
    struct OptimisticThreadRemoval {
        let thread: MailThread
        let index: Int
        let mailboxID: Mailbox.ID
        let selectedThreadID: MailThread.ID?
        let openedThreadID: MailThread.ID?
        let replyMode: ReplyMode?
        let replyTargetMessageID: MailMessage.ID?
        let replyWasVisible: Bool
        let postRemovalSelectedThreadID: MailThread.ID?
        let postRemovalOpenedThreadID: MailThread.ID?
        let postRemovalNavigationRevision: UInt64
    }
    /// One hidden account's warm lists, kept so switching back paints them
    /// in the same turn instead of an empty list and a 0 badge.
    struct ParkedAccountCache {
        let threadCache: [Mailbox.ID: [MailThread]]
        let threadWindowStates: [String: ThreadWindowState]
        let unreadInboxCount: Int
        let projection: ThreadListProjection
    }
    struct OptimisticThreadRelocation {
        let destination: Mailbox
        let thread: MailThread
    }
}
