// SPDX-License-Identifier: MIT

// Owns observable mailbox state. Feature extensions share the same bounded caches.

import Foundation
import Observation

@Observable
final class MailStore {
    /// Core Data and the UI exchange fixed pages so mailbox size never affects
    /// the amount of summary work required for one interaction.
    static let threadPageSize = 50
    /// Three pages retain the visible viewport plus look-ahead in both directions.
    static let threadWindowLimit = threadPageSize * 3
    /// Begin the adjacent fetch before a 20-30-row macOS viewport reaches an edge.
    static let threadPagePrefetchThreshold = 12
    static let messageCacheLimit = 32
    static let messageCacheCostLimit = 16 * 1_024 * 1_024
    static let warningMessageCacheLimit = 8
    static let warningMessageCacheCostLimit = 4 * 1_024 * 1_024
    /// Warm only the rows closest to the viewport. Metadata-only historical
    /// pages hydrate their bodies here, so a large look-ahead would recreate
    /// the archive-wide network and parsing work demand paging is meant to avoid.
    static let messagePrefetchLimit = 12
    static let remoteMessagePrefetchLimit = 2
    static let localMessagePrefetchLimit = 4
    /// Retain a tiny guard band opposite the current scroll direction so a
    /// reversal remains instant without spending equal work behind the user.
    static let reverseMessagePrefetchLimit = 2
    static let messagePrefetchConcurrency = 2
    static let documentPrefetchLimit = 2
    static let documentPrefetchConcurrency = 1
    static let labelDetailRefreshInterval: TimeInterval = 5 * 60

    var mailbox: Mailbox = .inbox
    var syncStatus: SyncStatus = .idle
    var syncProgressText: String?
    var isPreparingInbox: Bool {
        mailbox == .inbox
            && threads.isEmpty
            && syncStatus == .syncing
            && !justHitInboxZero
    }
    var draftDurabilityDegraded = false
    /// Set when Gmail permanently refused a mailbox action in any account and its row was rolled
    /// back, so the row moving back reads as an explained failure rather than a glitch. Shown for
    /// `actionRejectionNoticeDuration`, independent of sync timing.
    var mailboxActionRejectionNotice: String?
    let actionRejectionNoticeDuration: TimeInterval
    var actionRejectionNoticeTask: Task<Void, Never>?
    var queuedActionCount = 0
    var threads: [MailThread] = [] {
        didSet {
            guard threads != oldValue else { return }
            rebuildThreadListProjection(replacing: oldValue)
            threadIndexByID = Dictionary(
                uniqueKeysWithValues: threads.enumerated().map { ($0.element.id, $0.offset) }
            )
        }
    }
    /// Preformatted, pregrouped list values for the current bounded window.
    /// Selection and hover changes can redraw without repeating collection or
    /// date work for every row.
    var threadListProjection = ThreadListProjection.empty
    /// Carries the date-label cache and row memo between projection updates.
    @ObservationIgnored var threadListProjector: ThreadListProjector
    var splitInboxSettings = SplitInboxSettings()
    @ObservationIgnored var listCategory: String?

    var presentedThreadIDs: [MailThread.ID] {
        guard mailbox == .inbox, selectedUserLabelID == nil, let listCategory else {
            return threads.map(\.id)
        }
        return threadListProjection.rows(mailbox: mailbox, activeCategory: listCategory).ids
    }

    var selectedThreadID: MailThread.ID?
    var bulkSelectedThreadIDs = Set<MailThread.ID>()
    var bulkSelectionAnchorID: MailThread.ID?
    var hasBulkSelection: Bool { !bulkSelectedThreadIDs.isEmpty }
    var bulkSelectionCount: Int { bulkSelectedThreadIDs.count }
    /// Explicit keyboard-navigation request for the list to reveal a row.
    /// Pointer opens do not set it, avoiding a redundant center-scroll/layout.
    var selectionScrollTargetID: MailThread.ID?
    var openedThreadID: MailThread.ID? {
        didSet {
            openedDocumentRevision &+= 1
            pendingRead = nil
            openedLoadFailed = false
        }
    }
    @ObservationIgnored var pendingRead: ThreadMutationKey?
    var openedLoadFailed = false

    var isReplyCardVisible = false
    /// Which kind of reply the card is composing; nil while the card is hidden.
    var replyMode: ReplyMode?
    /// Nil means the normal latest-message reply. A value pins the reply card
    /// to one immutable message in the open Gmail conversation.
    var replyTargetMessageID: MailMessage.ID?
    /// Optimistic, session-local acknowledgement of reply drafts that were
    /// collapsed with Escape. The durable draft remains engine-owned.
    var collapsedReplyDrafts: [DraftEditorSlot: CollapsedReplyDraft] = [:]
    /// Email of the active account — filters "me" out of reply-all recipients.
    var activeAccountEmail: String?
    var visibleAccountID: String?
    /// One-shot prefill applied by ComposeView the next time it opens (forward).
    var composePrefill: ComposePrefill?
    var pendingSends: [PendingSendPresentation] = []
    var pendingSendUndoActionID: String?
    var pendingSendsForOpenedThread: [PendingSendPresentation] {
        pendingSends.filter { pending in
            guard pending.accountID == visibleAccountID,
                  let threadID = pending.email.threadID,
                  !threadID.isEmpty
            else { return false }
            return threadID == openedThreadID
        }
    }
    var pendingSendsOutsideOpenedThread: [PendingSendPresentation] {
        let openedIDs = Set(pendingSendsForOpenedThread.map(\.id))
        return pendingSends.filter { !openedIDs.contains($0.id) }
    }
    var calendarResponses: [MailMessage.ID: ICSRSVPResponse] = [:]
    /// Messages of the currently opened thread, fetched from the backend.
    var openedMessages: [MailMessage] = [] {
        didSet { openedDocumentRevision &+= 1 }
    }
    /// Lightweight identity for the inputs that build the reading-pane HTML.
    /// The view keys its rendered-document cache from this counter so a height
    /// measurement does not rebuild and hash the complete thread document.
    var openedDocumentRevision: UInt64 = 0
    var openedThreadLoadToken: UInt64 = 0
    /// Explicit user navigation invalidates delayed optimistic rollback focus.
    /// Row restoration may still occur, but it must not reopen an email after
    /// the user has deliberately moved on—even if the ids happen to match.
    var navigationRevision: UInt64 = 0
    var userLabels: [GmailLabel] = [] {
        didSet {
            guard Self.labelPresentationChanged(from: oldValue, to: userLabels) else { return }
            rebuildThreadListProjection()
        }
    }
    var pendingLabelIDs = Set<GmailLabel.ID>()
    var selectedUserLabelID: GmailLabel.ID?
    /// Archive and Zen Mode are Inbox triage operations. A user-label smart
    /// view is deliberately excluded even if its backing mailbox changes.
    var allowsInboxTriage: Bool {
        isTutorialMode || (mailbox == .inbox && selectedUserLabelID == nil)
    }
    /// True only in the moment the user archives the last inbox thread — drives
    /// the one-shot confetti celebration. Never set on a cold empty inbox.
    var justHitInboxZero = false
    var isTutorialMode = false
    var tutorialCompleted = false
    var tutorialStepIndex = 0
    var tutorialFlash = false
    var onUnreadInboxCountChanged: ((Int) -> Void)? {
        didSet { lastPublishedUnreadInboxCount = nil }
    }

    // MARK: Zen mode session
    /// Snapshot of the queue size when Zen was entered, actions taken since,
    /// and the session start time — drives the counter and the end-of-session
    /// celebration stats, mirroring the Svelte zen store.
    var zenTotal = 0
    var zenActioned = 0
    var zenStartedAt = Date()
    /// Messages of the thread currently shown in Zen (fetched independently of
    /// the reading pane so both can be mounted at once).
    var zenMessages: [MailMessage] = []

    let engine: ZenMailEngine
    let operations: any MailOperationUIOperating
    let uuid: @Sendable () -> UUID
    let preferences: UserDefaults
    private let reachabilityMonitor: NetworkReachabilityMonitoring
    /// How long a burst of engine events waits before triggering a single
    /// coalesced `load(force:)` — a sync pass can emit one event per changed
    /// thread, and reloading the whole mailbox on each would churn the main
    /// actor (20 changed threads = 20 full reloads without this).
    let reloadDebounce: TimeInterval
    let forwardHTMLPreparer: @Sendable (String) async -> String
    var reloadTask: Task<Void, Never>?
    /// Engine events already carry exact dirty IDs. Accumulate one bounded set
    /// during the debounce window instead of repeatedly rebuilding page one.
    @ObservationIgnored var pendingEventThreadIDs = Set<MailThread.ID>()
    @ObservationIgnored var eventReloadRequiresFullPage = false
    var threadCache: [Mailbox.ID: [MailThread]] = [:]
    @ObservationIgnored var parkedAccountCaches: [Account.ID: ParkedAccountCache] = [:]
    /// True while the UI already shows an account the engine has not switched
    /// to yet. Reads the engine scopes to its active account wait for it.
    @ObservationIgnored var awaitsEngineAccount = false
    @ObservationIgnored var engineAccountWaiters: [CheckedContinuation<Void, Never>] = []
    /// Pagination metadata for each system mailbox or account-scoped label cache.
    var threadWindowStates: [String: ThreadWindowState] = [:]
    /// Exact unread Inbox count retained separately from the bounded row window.
    var unreadInboxCount = 0
    /// Visible thread IDs reported by SwiftUI's native scroll-target API.
    var visibleThreadListIDs = Set<MailThread.ID>()
    /// Constant-time lookup for high-frequency native visibility callbacks.
    @ObservationIgnored var threadIndexByID: [MailThread.ID: Int] = [:]
    /// Trimming waits for idle scrolling so trackpad momentum never competes
    /// with a structural list mutation.
    var threadListScrollIsIdle = true
    var threadListScrollDirection: ThreadScrollDirection = .older
    /// Keep one publication baseline so unchanged count refreshes do not redraw
    /// the Dock badge.
    var lastPublishedUnreadInboxCount: Int?
    var messageCache: [MailThread.ID: [MailMessage]] = [:]
    var messageCacheAccessOrder: [MailThread.ID] = []
    var messageCacheCosts: [MailThread.ID: Int] = [:]
    var staleMessageCacheThreadIDs: Set<MailThread.ID> = []
    var messageCacheTotalCost = 0
    var messageAttachmentCache: [MailMessage.ID: [MessageAttachment]] = [:]
    var labelCache: [Account.ID: [GmailLabel]] = [:]
    var labelDetailsRefreshedAt: [Account.ID: Date] = [:]
    @ObservationIgnored var labelDetailsTask: Task<Void, Never>?
    var loadingMailboxes: Set<Mailbox.ID> = []
    @ObservationIgnored var mailboxPageReads: [MailboxPageReadKey: ActiveRead<MailThreadPage>] = [:]
    @ObservationIgnored var readingPaneReads: [ReadingPaneReadKey: ActiveRead<ReadingPanePayload>] = [:]
    @ObservationIgnored var localReadingPaneReads: [ReadingPaneReadKey: ActiveRead<ReadingPanePayload?>] = [:]
    var nextReadToken: UInt64 = 0
    @ObservationIgnored var viewportPrefetchTask: Task<Void, Never>?
    @ObservationIgnored var viewportPrefetchKey: String?
    var cacheGeneration: UInt64 = 0
    var mailboxLoadTokens: [Mailbox.ID: UInt64] = [:]
    var nextMailboxLoadToken: UInt64 = 0
    var online = true
    var networkPath = NetworkPathState.unrestricted
    var pendingRemovedThreadIDs: [Mailbox.ID: Set<MailThread.ID>] = [:]
    var pendingInsertedThreads: [Mailbox.ID: [MailThread.ID: MailThread]] = [:]
    /// Reversible optimistic transitions retain one pre-chain baseline. If a
    /// burst contains multiple failures, the settled UI returns to that
    /// baseline instead of whichever intermediate optimistic value happened
    /// to be visible when the last request started.
    var starMutationStates: [ThreadMutationKey: ReversibleMutationState<Bool>] = [:]
    var unreadMutationStates: [ThreadMutationKey: ReversibleMutationState<Bool>] = [:]
    var followUpMutationStates: [ThreadMutationKey: ReversibleMutationState<FollowUpProjection>] = [:]
    var labelMutationStates: [LabelMutationKey: ReversibleMutationState<Bool>] = [:]
    /// Preserve user order before operations reach the engine. Task scheduling
    /// alone does not guarantee that two rapid inverse mutations start in the
    /// same order in which the user invoked them.
    var serializedMutationTails: [SerializedMutationKey: SerializedMutationTail] = [:]
    var nextSerializedMutationToken: UInt64 = 0
    var notificationOpenToken: UInt64 = 0
    var zenMessageLoadToken: UInt64 = 0
    var tutorialInbox: [MailThread] = []
    var tutorialSnoozed: [MailThread] = []
    var tutorialSent: [MailThread] = []
    var tutorialMessages: [MailThread.ID: [MailMessage]] = [:]
    var tutorialAdvanceTask: Task<Void, Never>?
    var tutorialReplyAllTask: Task<Void, Never>?
    /// A successful tutorial send owns its step transition even if the view's
    /// asynchronous completion callback runs twice or the shortcut is mashed.
    var completedTutorialSendSteps: Set<String> = []
    /// Draft existence is account-scoped and survives visible-account changes
    /// so already-captured operations can finish truthfully in the background.
    var knownDraftKeys: Set<DraftOperationKey> = []
    var draftOperationTails: [DraftOperationKey: DraftOperationTail] = [:]
    var nextDraftOperationToken: UInt64 = 0
    var draftDurabilityDegradedAccountIDs: Set<Account.ID> = []
    /// Guards the one compose prefill that is allowed to win while the user
    /// rapidly opens different draft rows.
    var draftOpenToken: UInt64 = 0
    var attachmentPreparationTasks: [DraftOperationKey: AttachmentPreparation] = [:]
    var composeSendOwner: ComposeAttachmentCompletionContext?

    init(
        engine: ZenMailEngine,
        operations: any MailOperationUIOperating,
        visibleAccountID: Account.ID? = nil,
        uuid: @escaping @Sendable () -> UUID = { UUID() },
        preferences: UserDefaults = .standard,
        reachabilityMonitor: NetworkReachabilityMonitoring = NetworkReachabilityMonitor(),
        reloadDebounce: TimeInterval = 0.25,
        actionRejectionNoticeDuration: TimeInterval = 6,
        threadListRowBuildObserver: (@Sendable () -> Void)? = nil,
        forwardHTMLPreparer: @escaping @Sendable (String) async -> String = { html in
            await Task.detached(priority: .userInitiated) {
                ReplyBuilder.replacingCIDImagesWithText(in: html)
            }.value
        }
    ) {
        self.engine = engine
        self.operations = operations
        self.uuid = uuid
        self.preferences = preferences
        self.visibleAccountID = visibleAccountID
        self.reachabilityMonitor = reachabilityMonitor
        self.reloadDebounce = reloadDebounce
        self.actionRejectionNoticeDuration = actionRejectionNoticeDuration
        self.threadListProjector = ThreadListProjector(rowBuildObserver: threadListRowBuildObserver)
        self.forwardHTMLPreparer = forwardHTMLPreparer
        reachabilityMonitor.start { [weak self] path in
            Task { @MainActor in
                self?.handleNetworkPath(path)
            }
        }
    }

    deinit {
        labelDetailsTask?.cancel()
        reachabilityMonitor.cancel()
    }

    let tutorialSteps: [TutorialStep] = [
        .init(id: .navDown, key: "j", label: "Press J to move down the inbox", display: "J"),
        .init(id: .navUp, key: "k", label: "Press K to move back up", display: "K"),
        .init(id: .archive, key: "e", label: "Press E to archive this email", display: "E"),
        .init(id: .reply, key: "r", label: "Press R to reply to Sarah", display: "R"),
        .init(id: .sendReply, key: nil, label: "Type a reply, then ⌘Enter to send", display: nil),
        .init(id: .closeReply, key: "Escape", label: "Press Esc to close the reply", display: "Esc"),
        .init(id: .replyAll, key: "Enter", label: "Sarah replied — press Enter to reply all", display: "Enter"),
        .init(id: .closeReplyAll, key: "Escape", label: "Press Esc to close the reply", display: "Esc"),
        .init(id: .newEmail, key: nil, label: "A new email just arrived", display: nil),
        .init(id: .snooze, key: "h", label: "Press H to snooze it for later", display: "H"),
        .init(id: .compose, key: "c", label: "Press C to compose a new email", display: "C"),
        .init(id: .sendCompose, key: nil, label: "Type a message, then ⌘Enter to send", display: nil),
        .init(id: .zenMode, key: "z", label: "Press Z for Zen Mode — full-screen triage", display: "Z"),
        .init(id: .done, key: nil, label: "You're all set!", display: nil),
    ]

    var selectedThread: MailThread? {
        threads.first { $0.id == selectedThreadID }
    }

    var selectedUserLabel: GmailLabel? {
        userLabels.first { $0.id == selectedUserLabelID }
    }

    var currentThreadCacheKey: String {
        selectedUserLabelID.map(Self.labelThreadCacheKey) ?? mailbox.id
    }

    static func labelThreadCacheKey(_ labelID: GmailLabel.ID) -> String {
        "label:\(labelID)"
    }

    var offlineStatusText: String? {
        guard syncStatus == .offline else { return nil }
        return queuedActionCount == 0 ? "Offline" : "Offline — \(queuedActionCount) queued"
    }

    var openedThread: MailThread? {
        threads.first { $0.id == openedThreadID }
            ?? (openedExternalThread?.id == openedThreadID ? openedExternalThread : nil)
    }

    /// A thread opened from outside the loaded list (a remote search result);
    /// keeps `openedThread` resolvable so the reading pane can render it.
    var openedExternalThread: MailThread?

    /// Remote results for `remoteSearchQuery`; nil until a backend search for
    /// the *current* query lands (the UI shows the local filter meanwhile).
    var remoteSearchQuery: String?
    var remoteSearchResults: [MailThread]?
    var remoteSearchNextPageToken: String?
    var searchPageLoadID: UUID?
    /// The query the user currently has typed — stale remote responses are
    /// dropped against this.
    var activeSearchQuery = ""
    var searchGeneration = 0

    /// Attachments of the opened thread's messages, keyed by message id.
    var openedAttachments: [String: [MessageAttachment]] = [:] {
        didSet {
            guard openedAttachments != oldValue else { return }
            openedDocumentRevision &+= 1
        }
    }

    /// True while an email send is in flight; guards against double dispatch
    /// (⌘↩ mashing, or click + shortcut racing).
    var isSending = false
}
