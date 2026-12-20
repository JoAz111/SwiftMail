// SPDX-License-Identifier: MIT

// Coordinates the observable mailbox, reading-pane, tutorial, search, and Zen
// Mode state consumed by SwiftUI. Backend access remains behind `ZenMailEngine`; this store
// adds warm caches and optimistic transitions so common mail interactions render immediately.

import Foundation
import Observation
import UniformTypeIdentifiers

@Observable
final class MailStore {
    /// Core Data and the UI exchange fixed pages so mailbox size never affects
    /// the amount of summary work required for one interaction.
    static let threadPageSize = 50
    /// Three pages retain the visible viewport plus look-ahead in both directions.
    static let threadWindowLimit = threadPageSize * 3
    /// Begin the adjacent fetch before a 20-30-row macOS viewport reaches an edge.
    static let threadPagePrefetchThreshold = 12
    private static let messageCacheLimit = 32
    private static let messageCacheCostLimit = 16 * 1_024 * 1_024
    private static let warningMessageCacheLimit = 8
    private static let warningMessageCacheCostLimit = 4 * 1_024 * 1_024
    /// Warm only the rows closest to the viewport. Metadata-only historical
    /// pages hydrate their bodies here, so a large look-ahead would recreate
    /// the archive-wide network and parsing work demand paging is meant to avoid.
    private static let messagePrefetchLimit = 12
    private static let remoteMessagePrefetchLimit = 2
    private static let localMessagePrefetchLimit = 4
    /// Retain a tiny guard band opposite the current scroll direction so a
    /// reversal remains instant without spending equal work behind the user.
    private static let reverseMessagePrefetchLimit = 2
    private static let messagePrefetchConcurrency = 2
    private static let documentPrefetchLimit = 2
    private static let documentPrefetchConcurrency = 1
    private static let labelDetailRefreshInterval: TimeInterval = 5 * 60

    private struct PrefetchedMailbox: Sendable {
        let mailbox: Mailbox
        let page: MailThreadPage
    }

    /// The edge discarded after an adjacent page expands a bounded window.
    private enum ThreadWindowTrimEdge: Sendable {
        case newer
        case older
    }

    /// The chronological edge requested when a viewport approaches its boundary.
    private enum ThreadWindowLoadEdge: Equatable, Sendable {
        case newer
        case older
    }

    /// Direction of travel through the newest-first thread list.
    private enum ThreadScrollDirection: Sendable {
        case newer
        case older
    }

    /// Cursor continuation and in-flight state for one cached thread list.
    ///
    /// Rows remain in `threadCache` because optimistic mutations already update
    /// that shared source of truth. This metadata describes only what surrounds
    /// the bounded array and never duplicates its thread models.
    private struct ThreadWindowState: Sendable {
        var hasNewer: Bool
        var hasOlder: Bool
        var loadingNewer = false
        var loadingOlder = false
        var pendingTrimEdge: ThreadWindowTrimEdge?
    }

    private struct PrefetchedMessages: Sendable {
        let threadID: MailThread.ID
        let payload: ReadingPanePayload
    }

    private struct ReadingPanePayload: Sendable {
        let snapshot: ReadingPaneSnapshot
        let retainedCost: Int
    }

    private enum MessagePrefetchSource: Sendable {
        case local
        case remote
    }

    private struct MessagePrefetchJob: Sendable {
        let threadID: MailThread.ID
        let source: MessagePrefetchSource
    }

    private enum ReadIntent: Equatable, Sendable {
        case demand
        case speculative
    }

    private struct MailboxPageReadKey: Hashable, Sendable {
        let accountID: Account.ID?
        let mailboxID: Mailbox.ID
        let cacheGeneration: UInt64
    }

    private struct ReadingPaneReadKey: Hashable, Sendable {
        let accountID: Account.ID?
        let threadID: MailThread.ID
        let cacheGeneration: UInt64
    }

    private struct ActiveRead<Value: Sendable> {
        let token: UInt64
        let intent: ReadIntent
        let task: Task<Value, Error>

        func promotedToDemand() -> Self {
            Self(token: token, intent: .demand, task: task)
        }
    }

    private enum SendOperationError: LocalizedError {
        case missingDraft
        case failed

        var errorDescription: String? {
            switch self {
            case .missingDraft: "The draft could not be prepared for sending."
            case .failed: "The message could not be sent."
            }
        }
    }

    private struct DraftOperationKey: Hashable, Sendable {
        let accountID: Account.ID
        let draftID: String
    }

    private struct ThreadMutationKey: Hashable, Sendable {
        let accountID: Account.ID
        let threadID: MailThread.ID
    }

    private struct LabelMutationKey: Hashable, Sendable {
        let accountID: Account.ID
        let threadID: MailThread.ID
        let labelID: GmailLabel.ID
    }

    private enum SerializedMutationKey: Hashable, Sendable {
        case unread(ThreadMutationKey)
        case starred(ThreadMutationKey)
        case followUp(ThreadMutationKey)
        case label(LabelMutationKey)
    }

    private struct DraftOperationTail {
        let token: UInt64
        let completion: Task<Void, Never>
    }
    private struct SerializedMutationTail {
        let token: UInt64
        let completion: Task<Void, Never>
    }
    private struct AttachmentPreparation {
        let token: UUID
        let task: Task<PreparedForwardContent, Error>
        var consumed: Bool
    }
    private enum ReversibleMutationOutcome: Equatable {
        case pending
        case succeeded
        case failed
    }
    private struct ReversibleMutation<Value: Equatable> {
        let token: UUID
        let desiredValue: Value
        var outcome: ReversibleMutationOutcome = .pending
    }
    private struct ReversibleMutationState<Value: Equatable> {
        let baselineValue: Value
        var mutations: [ReversibleMutation<Value>]
    }
    private struct FollowUpProjection: Equatable {
        let dueAt: Date?
        let isFollowUp: Bool
    }
    private struct OptimisticThreadRemoval {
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
    private struct ParkedAccountCache {
        let threadCache: [Mailbox.ID: [MailThread]]
        let threadWindowStates: [String: ThreadWindowState]
        let unreadInboxCount: Int
        let projection: ThreadListProjection
    }
    private struct OptimisticThreadRelocation {
        let destination: Mailbox
        let thread: MailThread
    }
    var mailbox: Mailbox = .inbox
    var syncStatus: SyncStatus = .idle
    private(set) var syncProgressText: String?
    var isPreparingInbox: Bool {
        mailbox == .inbox
            && threads.isEmpty
            && syncStatus == .syncing
            && !justHitInboxZero
    }
    private(set) var draftDurabilityDegraded = false
    /// Set when Gmail permanently refused a mailbox action in any account and its row was rolled
    /// back, so the row moving back reads as an explained failure rather than a glitch. Shown for
    /// `actionRejectionNoticeDuration`, independent of sync timing.
    private(set) var mailboxActionRejectionNotice: String?
    private let actionRejectionNoticeDuration: TimeInterval
    private var actionRejectionNoticeTask: Task<Void, Never>?
    private(set) var queuedActionCount = 0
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
    private(set) var threadListProjection = ThreadListProjection.empty
    /// Carries the date-label cache and row memo between projection updates.
    @ObservationIgnored private var threadListProjector: ThreadListProjector
    private var splitInboxSettings = SplitInboxSettings()
    @ObservationIgnored var listCategory: String?

    private var presentedThreadIDs: [MailThread.ID] {
        guard mailbox == .inbox, selectedUserLabelID == nil, let listCategory else {
            return threads.map(\.id)
        }
        return threadListProjection.rows(mailbox: mailbox, activeCategory: listCategory).ids
    }

    var selectedThreadID: MailThread.ID?
    private(set) var bulkSelectedThreadIDs = Set<MailThread.ID>()
    private var bulkSelectionAnchorID: MailThread.ID?
    var hasBulkSelection: Bool { !bulkSelectedThreadIDs.isEmpty }
    var bulkSelectionCount: Int { bulkSelectedThreadIDs.count }
    /// Explicit keyboard-navigation request for the list to reveal a row.
    /// Pointer opens do not set it, avoiding a redundant center-scroll/layout.
    private(set) var selectionScrollTargetID: MailThread.ID?
    var openedThreadID: MailThread.ID? {
        didSet {
            openedDocumentRevision &+= 1
            pendingRead = nil
            openedLoadFailed = false
        }
    }
    @ObservationIgnored private var pendingRead: ThreadMutationKey?
    private(set) var openedLoadFailed = false

    func setSplitInboxSettings(_ settings: SplitInboxSettings) {
        guard splitInboxSettings != settings else { return }
        splitInboxSettings = settings
        rebuildThreadListProjection()
    }

    /// Patches the published projection when `previousThreads` differs from
    /// `threads` by one row; otherwise rebuilds it, reusing unchanged rows.
    private func rebuildThreadListProjection(replacing previousThreads: [MailThread]? = nil) {
        threadListProjection = threadListProjector.project(
            threads,
            replacing: previousThreads,
            previous: threadListProjection,
            splitInbox: isTutorialMode ? SplitInboxSettings(mode: .off) : splitInboxSettings,
            userLabels: userLabels
        )
    }

    private static func labelPresentationChanged(
        from oldValue: [GmailLabel],
        to newValue: [GmailLabel]
    ) -> Bool {
        guard oldValue.count == newValue.count else { return true }
        return zip(oldValue, newValue).contains { pair in
            let (oldLabel, newLabel) = pair
            return oldLabel.id != newLabel.id
                || oldLabel.name != newLabel.name
                || oldLabel.colorHex != newLabel.colorHex
        }
    }
    var isReplyCardVisible = false
    /// Which kind of reply the card is composing; nil while the card is hidden.
    private(set) var replyMode: ReplyMode?
    /// Nil means the normal latest-message reply. A value pins the reply card
    /// to one immutable message in the open Gmail conversation.
    private(set) var replyTargetMessageID: MailMessage.ID?
    /// Optimistic, session-local acknowledgement of reply drafts that were
    /// collapsed with Escape. The durable draft remains engine-owned.
    private(set) var collapsedReplyDrafts: [DraftEditorSlot: CollapsedReplyDraft] = [:]
    /// Email of the active account — filters "me" out of reply-all recipients.
    var activeAccountEmail: String?
    private(set) var visibleAccountID: String?
    /// One-shot prefill applied by ComposeView the next time it opens (forward).
    var composePrefill: ComposePrefill?
    private(set) var pendingSends: [PendingSendPresentation] = []
    private var pendingSendUndoActionID: String?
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
    private var calendarResponses: [MailMessage.ID: ICSRSVPResponse] = [:]
    /// Messages of the currently opened thread, fetched from the backend.
    var openedMessages: [MailMessage] = [] {
        didSet { openedDocumentRevision &+= 1 }
    }
    /// Lightweight identity for the inputs that build the reading-pane HTML.
    /// The view keys its rendered-document cache from this counter so a height
    /// measurement does not rebuild and hash the complete thread document.
    private(set) var openedDocumentRevision: UInt64 = 0
    private var openedThreadLoadToken: UInt64 = 0
    /// Explicit user navigation invalidates delayed optimistic rollback focus.
    /// Row restoration may still occur, but it must not reopen an email after
    /// the user has deliberately moved on—even if the ids happen to match.
    private var navigationRevision: UInt64 = 0
    private(set) var userLabels: [GmailLabel] = [] {
        didSet {
            guard Self.labelPresentationChanged(from: oldValue, to: userLabels) else { return }
            rebuildThreadListProjection()
        }
    }
    private(set) var pendingLabelIDs = Set<GmailLabel.ID>()
    private(set) var selectedUserLabelID: GmailLabel.ID?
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

    private let engine: ZenMailEngine
    private let operations: any MailOperationUIOperating
    private let uuid: @Sendable () -> UUID
    private let preferences: UserDefaults
    private let reachabilityMonitor: NetworkReachabilityMonitoring
    /// How long a burst of engine events waits before triggering a single
    /// coalesced `load(force:)` — a sync pass can emit one event per changed
    /// thread, and reloading the whole mailbox on each would churn the main
    /// actor (20 changed threads = 20 full reloads without this).
    private let reloadDebounce: TimeInterval
    private let forwardHTMLPreparer: @Sendable (String) async -> String
    private var reloadTask: Task<Void, Never>?
    /// Engine events already carry exact dirty IDs. Accumulate one bounded set
    /// during the debounce window instead of repeatedly rebuilding page one.
    @ObservationIgnored private var pendingEventThreadIDs = Set<MailThread.ID>()
    @ObservationIgnored private var eventReloadRequiresFullPage = false
    private var threadCache: [Mailbox.ID: [MailThread]] = [:]
    @ObservationIgnored private var parkedAccountCaches: [Account.ID: ParkedAccountCache] = [:]
    /// True while the UI already shows an account the engine has not switched
    /// to yet. Reads the engine scopes to its active account wait for it.
    @ObservationIgnored private var awaitsEngineAccount = false
    @ObservationIgnored private var engineAccountWaiters: [CheckedContinuation<Void, Never>] = []
    /// Pagination metadata for each system mailbox or account-scoped label cache.
    private var threadWindowStates: [String: ThreadWindowState] = [:]
    /// Exact unread Inbox count retained separately from the bounded row window.
    private(set) var unreadInboxCount = 0
    /// Visible thread IDs reported by SwiftUI's native scroll-target API.
    private var visibleThreadListIDs = Set<MailThread.ID>()
    /// Constant-time lookup for high-frequency native visibility callbacks.
    @ObservationIgnored private var threadIndexByID: [MailThread.ID: Int] = [:]
    /// Trimming waits for idle scrolling so trackpad momentum never competes
    /// with a structural list mutation.
    private var threadListScrollIsIdle = true
    private var threadListScrollDirection: ThreadScrollDirection = .older
    /// Keep one publication baseline so unchanged count refreshes do not redraw
    /// the Dock badge.
    private var lastPublishedUnreadInboxCount: Int?
    private var messageCache: [MailThread.ID: [MailMessage]] = [:]
    private var messageCacheAccessOrder: [MailThread.ID] = []
    private var messageCacheCosts: [MailThread.ID: Int] = [:]
    private var staleMessageCacheThreadIDs: Set<MailThread.ID> = []
    private var messageCacheTotalCost = 0
    private var messageAttachmentCache: [MailMessage.ID: [MessageAttachment]] = [:]
    private var labelCache: [Account.ID: [GmailLabel]] = [:]
    private var labelDetailsRefreshedAt: [Account.ID: Date] = [:]
    @ObservationIgnored private var labelDetailsTask: Task<Void, Never>?
    private var loadingMailboxes: Set<Mailbox.ID> = []
    @ObservationIgnored private var mailboxPageReads: [MailboxPageReadKey: ActiveRead<MailThreadPage>] = [:]
    @ObservationIgnored private var readingPaneReads: [ReadingPaneReadKey: ActiveRead<ReadingPanePayload>] = [:]
    @ObservationIgnored private var localReadingPaneReads: [ReadingPaneReadKey: ActiveRead<ReadingPanePayload?>] = [:]
    private var nextReadToken: UInt64 = 0
    @ObservationIgnored private var viewportPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var viewportPrefetchKey: String?
    private var cacheGeneration: UInt64 = 0
    private var mailboxLoadTokens: [Mailbox.ID: UInt64] = [:]
    private var nextMailboxLoadToken: UInt64 = 0
    private var online = true
    private var networkPath = NetworkPathState.unrestricted
    private var pendingRemovedThreadIDs: [Mailbox.ID: Set<MailThread.ID>] = [:]
    private var pendingInsertedThreads: [Mailbox.ID: [MailThread.ID: MailThread]] = [:]
    /// Reversible optimistic transitions retain one pre-chain baseline. If a
    /// burst contains multiple failures, the settled UI returns to that
    /// baseline instead of whichever intermediate optimistic value happened
    /// to be visible when the last request started.
    private var starMutationStates: [ThreadMutationKey: ReversibleMutationState<Bool>] = [:]
    private var unreadMutationStates: [ThreadMutationKey: ReversibleMutationState<Bool>] = [:]
    private var followUpMutationStates: [ThreadMutationKey: ReversibleMutationState<FollowUpProjection>] = [:]
    private var labelMutationStates: [LabelMutationKey: ReversibleMutationState<Bool>] = [:]
    /// Preserve user order before operations reach the engine. Task scheduling
    /// alone does not guarantee that two rapid inverse mutations start in the
    /// same order in which the user invoked them.
    private var serializedMutationTails: [SerializedMutationKey: SerializedMutationTail] = [:]
    private var nextSerializedMutationToken: UInt64 = 0
    private var notificationOpenToken: UInt64 = 0
    private var zenMessageLoadToken: UInt64 = 0
    private var tutorialInbox: [MailThread] = []
    private var tutorialSnoozed: [MailThread] = []
    private var tutorialSent: [MailThread] = []
    private var tutorialMessages: [MailThread.ID: [MailMessage]] = [:]
    private var tutorialAdvanceTask: Task<Void, Never>?
    private var tutorialReplyAllTask: Task<Void, Never>?
    /// A successful tutorial send owns its step transition even if the view's
    /// asynchronous completion callback runs twice or the shortcut is mashed.
    private var completedTutorialSendSteps: Set<String> = []
    /// Draft existence is account-scoped and survives visible-account changes
    /// so already-captured operations can finish truthfully in the background.
    private var knownDraftKeys: Set<DraftOperationKey> = []
    private var draftOperationTails: [DraftOperationKey: DraftOperationTail] = [:]
    private var nextDraftOperationToken: UInt64 = 0
    private var draftDurabilityDegradedAccountIDs: Set<Account.ID> = []
    /// Guards the one compose prefill that is allowed to win while the user
    /// rapidly opens different draft rows.
    private var draftOpenToken: UInt64 = 0
    private var attachmentPreparationTasks: [DraftOperationKey: AttachmentPreparation] = [:]
    private(set) var composeSendOwner: ComposeAttachmentCompletionContext?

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

    private var currentThreadCacheKey: String {
        selectedUserLabelID.map(Self.labelThreadCacheKey) ?? mailbox.id
    }

    private static func labelThreadCacheKey(_ labelID: GmailLabel.ID) -> String {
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
    private var openedExternalThread: MailThread?

    var currentTutorialStep: TutorialStep {
        tutorialSteps[min(tutorialStepIndex, tutorialSteps.count - 1)]
    }

    @MainActor
    func startTutorial() {
        draftOpenToken &+= 1
        cancelTutorialPendingTransitions()
        tutorialFlash = false
        tutorialStepIndex = 0
        tutorialCompleted = false
        isTutorialMode = true
        mailbox = .inbox
        uiResetForTutorial()
        tutorialInbox = Self.initialTutorialThreads
        tutorialSnoozed = []
        tutorialSent = []
        tutorialMessages = Self.initialTutorialMessages
        completedTutorialSendSteps = []
        syncTutorialThreads()
        selectedThreadID = tutorialInbox.first?.id
    }

    @MainActor
    func finishTutorial(reloadMailbox: Bool = true) {
        draftOpenToken &+= 1
        cancelTutorialPendingTransitions()
        tutorialFlash = false
        tutorialCompleted = true
        isTutorialMode = false
        tutorialInbox = []
        tutorialSnoozed = []
        tutorialSent = []
        tutorialMessages = [:]
        completedTutorialSendSteps = []
        closeThread()
        // Snap back to the real inbox synchronously — using whatever is
        // already warm in threadCache — so the UI never shows tut-* threads
        // against the live backend while the forced reload below is in
        // flight (pressing E in that window would archive a "tut-..." id
        // for real). Also un-strands the user if they were left viewing
        // Snoozed/Sent inside the tutorial.
        mailbox = .inbox
        applyThreads(threadCache[mailbox.id] ?? [])
        if reloadMailbox {
            Task { @MainActor in await self.load(force: true) }
        }
    }

    private func uiResetForTutorial() {
        closeThread()
        hideReplyCard()
        justHitInboxZero = false
        zenMessages = []
        zenTotal = 0
        zenActioned = 0
    }

    /// Stop delayed tutorial work as soon as completion begins. Persistence
    /// may take longer than the reply-all/arrival delays; no stale task may
    /// mutate the walkthrough while the completion surface remains mounted.
    func cancelTutorialPendingTransitions() {
        tutorialAdvanceTask?.cancel()
        tutorialAdvanceTask = nil
        tutorialReplyAllTask?.cancel()
        tutorialReplyAllTask = nil
        tutorialFlash = false
    }

    func advanceTutorialStep(animated: Bool = true) {
        guard isTutorialMode, tutorialStepIndex < tutorialSteps.count - 1 else { return }
        tutorialAdvanceTask?.cancel()
        tutorialAdvanceTask = nil
        tutorialReplyAllTask?.cancel()
        tutorialReplyAllTask = nil
        if !animated {
            tutorialStepIndex += 1
            return
        }
        tutorialFlash = true
        tutorialAdvanceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            tutorialFlash = false
            tutorialStepIndex += 1
            tutorialAdvanceTask = nil
        }
    }

    /// Opens Sarah's reply editor and hands keyboard ownership to it in the
    /// same main-actor turn. Delaying the step change would swallow fast
    /// typing or Cmd+Enter while the overlay still described the R step.
    @MainActor
    func tutorialOpenReply() {
        guard isTutorialMode, currentTutorialStep.id == .reply else { return }
        mailbox = .inbox
        syncTutorialThreads()
        guard threads.contains(where: { $0.id == "tut-sarah" }) else { return }
        selectedThreadID = "tut-sarah"
        openSelectedThread()
        showReplyCard(mode: .reply)
        guard isReplyCardVisible else { return }
        advanceTutorialStep(animated: false)
    }

    /// Compose presentation is view-owned, but its input step must become
    /// current synchronously for the newly focused WebKit editor.
    func tutorialDidOpenCompose() {
        guard isTutorialMode, currentTutorialStep.id == .compose else { return }
        advanceTutorialStep(animated: false)
    }

    /// Escape is recoverable on both tutorial editors. Rewind to the opening
    /// instruction so R/C can reopen it instead of stranding the walkthrough
    /// on a send step with no editor.
    func tutorialCancelEditor() {
        guard isTutorialMode else {
            hideReplyCard()
            return
        }
        cancelTutorialPendingTransitions()
        switch currentTutorialStep.id {
        case .sendReply:
            hideReplyCard()
            tutorialStepIndex = max(0, tutorialStepIndex - 1)
        case .sendCompose:
            tutorialStepIndex = max(0, tutorialStepIndex - 1)
        default:
            hideReplyCard()
        }
    }

    func tutorialCloseReply() {
        hideReplyCard()
        if currentTutorialStep.id == .closeReply {
            tutorialSimulateSarahReply()
            advanceTutorialStep()
        } else if currentTutorialStep.id == .closeReplyAll {
            // Move to the arrival beat synchronously, then let one owned task
            // deliver Bill's message and advance to Snooze. The previous two
            // independent timers could resume out of order after a stalled
            // main actor and leave the walkthrough stranded on `.newEmail`.
            advanceTutorialStep(animated: false)
            tutorialAdvanceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled,
                      isTutorialMode,
                      currentTutorialStep.id == .newEmail
                else { return }
                tutorialAddIncomingEmail()
                tutorialStepIndex += 1
                tutorialAdvanceTask = nil
            }
        }
    }

    /// Enter pressed on the reply-all step. Mirrors the Svelte flow: surface
    /// Sarah's reply first, then open the reply-all card 500 ms later so the
    /// incoming message is visible before the editor covers it.
    func tutorialReplyAllRequested() {
        guard isTutorialMode,
              currentTutorialStep.id == .replyAll,
              tutorialReplyAllTask == nil
        else { return }
        tutorialSimulateSarahReply()
        tutorialReplyAllTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled,
                  isTutorialMode,
                  currentTutorialStep.id == .replyAll
            else {
                tutorialReplyAllTask = nil
                return
            }
            openSelectedThread()
            showReplyCard(mode: .replyAll)
            // The reply-all editor is now on screen; make Escape own the
            // close-reply-all step immediately instead of briefly treating it
            // as a cancellation of the preceding Enter instruction.
            tutorialReplyAllTask = nil
            advanceTutorialStep(animated: false)
        }
    }

    /// The final tutorial step shows a full-screen celebration inside Zen Mode
    /// (parity with the Svelte tutorial's zen-celebration handoff).
    var isTutorialCelebrating: Bool {
        isTutorialMode && currentTutorialStep.id == .done
    }

    func tutorialAddIncomingEmail() {
        guard !tutorialInbox.contains(where: { $0.id == Self.billThread.id }) else { return }
        tutorialInbox.insert(Self.billThread, at: 0)
        tutorialMessages[Self.billThread.id] = Self.initialTutorialMessages[Self.billThread.id]
        syncTutorialThreads()
        selectedThreadID = Self.billThread.id
    }

    func tutorialSimulateSarahReply() {
        guard var msgs = tutorialMessages["tut-sarah"],
              !msgs.contains(where: { $0.id == "msg-sarah-2" })
        else { return }
        msgs.append(Self.sarahReply)
        tutorialMessages["tut-sarah"] = msgs
        if openedThreadID == "tut-sarah" { openedMessages = msgs }
    }

    private func syncTutorialThreads() {
        switch mailbox {
        case .snoozed:
            threads = tutorialSnoozed
        case .sent:
            threads = tutorialSent
        default:
            threads = tutorialInbox
        }
        if let selectedThreadID, threads.contains(where: { $0.id == selectedThreadID }) {
            return
        }
        selectedThreadID = threads.first?.id
    }

    private func tutorialRemoveSelected(moveToSnoozed: Bool) {
        guard let selectedThreadID,
              let index = tutorialInbox.firstIndex(where: { $0.id == selectedThreadID })
        else { return }
        let removed = tutorialInbox.remove(at: index)
        if moveToSnoozed {
            tutorialSnoozed = [removed] + tutorialSnoozed
        }
        syncTutorialThreads()
        let nextIndex = min(index, threads.count - 1)
        self.selectedThreadID = threads[safe: nextIndex]?.id
        if openedThreadID == removed.id {
            openedThreadID = self.selectedThreadID
            openedMessages = self.selectedThreadID.flatMap { tutorialMessages[$0] } ?? []
        }
        hideReplyCard()
    }

    @MainActor
    private func tutorialSend(_ email: OutgoingEmail) async -> SentMessageResult {
        let body = email.bodyHTML.isEmpty ? "<p>Sounds good!</p>" : email.bodyHTML
        if let threadID = email.threadID {
            let messageID = "msg-user-\(Int(Date().timeIntervalSince1970 * 1000))"
            let message = MailMessage(
                id: messageID,
                threadID: threadID,
                senderName: "You",
                senderEmail: "you@swiftmail.example",
                subject: email.subject,
                timestamp: Int64(Date().timeIntervalSince1970),
                bodyHTML: body,
                bodyText: nil,
                recipients: email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
                    + email.cc.map { MessageRecipient(name: nil, email: $0, kind: "cc") }
            )
            tutorialMessages[threadID, default: []].append(message)
            if openedThreadID == threadID {
                openedMessages = tutorialMessages[threadID] ?? []
            }
            completeTutorialSendStep(.sendReply, requiredThreadID: "tut-sarah", actualThreadID: threadID)
            return SentMessageResult(
                gmailMessageID: messageID,
                threadID: threadID,
                date: Date(timeIntervalSince1970: TimeInterval(message.timestamp)),
                senderEmail: message.senderEmail ?? "",
                bodyHTML: body,
                subject: email.subject,
                rfcMessageID: message.rfcMessageID ?? ""
            )
        }

        let id = "tut-sent-\(Int(Date().timeIntervalSince1970 * 1000))"
        let subject = email.subject.isEmpty ? "No subject" : email.subject
        let sent = MailThread(
            id: id,
            sender: "You",
            senderEmail: "you@swiftmail.example",
            subject: subject,
            snippet: body.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            dateLabel: "",
            categories: [],
            avatarText: "Y",
            isUnread: false,
            bodyPreview: "",
            bodyHTML: body,
            date: Date()
        )
        tutorialSent.insert(sent, at: 0)
        tutorialMessages[id] = [
            MailMessage(
                id: "msg-\(id)",
                threadID: id,
                senderName: "You",
                senderEmail: "you@swiftmail.example",
                subject: subject,
                timestamp: Int64(Date().timeIntervalSince1970),
                bodyHTML: body,
                bodyText: nil,
                recipients: email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
            ),
        ]
        completeTutorialSendStep(.sendCompose, requiredThreadID: nil, actualThreadID: nil)
        return SentMessageResult(
            gmailMessageID: "msg-\(id)",
            threadID: id,
            date: Date(),
            senderEmail: "you@swiftmail.example",
            bodyHTML: body,
            subject: subject,
            rfcMessageID: ""
        )
    }

    private func completeTutorialSendStep(
        _ step: TutorialStepID,
        requiredThreadID: MailThread.ID?,
        actualThreadID: MailThread.ID?
    ) {
        guard isTutorialMode,
              currentTutorialStep.id == step,
              requiredThreadID == nil || requiredThreadID == actualThreadID,
              completedTutorialSendSteps.insert(step.rawValue).inserted
        else { return }
        // The editor closes immediately after a successful send. Move to the
        // matching close/next step in that same turn so a fast Escape or key
        // press cannot observe the stale send step.
        advanceTutorialStep(animated: false)
    }

    private static var now: Date { Date() }

    private static var initialTutorialThreads: [MailThread] {
        [
            tutorialThread(
                id: "tut-amazon",
                sender: "Amazon",
                email: "shipment-tracking@amazon.com",
                subject: "Your order has been delivered",
                snippet: "Your package was delivered to your front door.",
                hoursAgo: 4,
                unread: true,
                categories: ["Updates"]
            ),
            tutorialThread(
                id: "tut-sarah",
                sender: "Sarah Chen",
                email: "sarah@example.com",
                subject: "Quick question about this weekend",
                snippet: "Hey! Are we still on for Saturday?",
                hoursAgo: 2,
                unread: true,
                messageCount: 1,
                categories: ["Priority"]
            ),
            tutorialThread(
                id: "tut-uber",
                sender: "Uber Eats",
                email: "receipts@uber.com",
                subject: "Your receipt from last night",
                snippet: "Thanks for your order. Here's your receipt.",
                hoursAgo: 8,
                unread: false,
                categories: ["Updates"]
            ),
            tutorialThread(
                id: "tut-airbnb",
                sender: "Airbnb",
                email: "explore@airbnb.com",
                subject: "Start planning your next trip",
                snippet: "Explore new destinations and places to stay.",
                hoursAgo: 12,
                unread: false,
                categories: ["Promotions"]
            ),
        ]
    }

    private static var billThread: MailThread {
        tutorialThread(
            id: "tut-bill",
            sender: "Chase",
            email: "no-reply@chase.com",
            subject: "Your statement is ready",
            snippet: "Minimum payment of $42.18 due May 21.",
            hoursAgo: 0,
            unread: true,
            categories: ["Finance"]
        )
    }

    private static var initialTutorialMessages: [MailThread.ID: [MailMessage]] {
        [
            "tut-amazon": [
                tutorialMessage(
                    id: "msg-amazon-1",
                    threadID: "tut-amazon",
                    sender: "Amazon",
                    email: "shipment-tracking@amazon.com",
                    subject: "Your order has been delivered",
                    body: "<p>Your package was delivered to your front door. No action needed.</p>"
                ),
            ],
            "tut-sarah": [
                tutorialMessage(
                    id: "msg-sarah-1",
                    threadID: "tut-sarah",
                    sender: "Sarah Chen",
                    email: "sarah@example.com",
                    subject: "Quick question about this weekend",
                    body: "<p>Hey! Are we still on for Saturday? Let me know if the plan changed.</p>"
                ),
            ],
            "tut-uber": [
                tutorialMessage(
                    id: "msg-uber-1",
                    threadID: "tut-uber",
                    sender: "Uber Eats",
                    email: "receipts@uber.com",
                    subject: "Your receipt from last night",
                    body: "<p>Thanks for your order. Your receipt is ready.</p>"
                ),
            ],
            "tut-airbnb": [
                tutorialMessage(
                    id: "msg-airbnb-1",
                    threadID: "tut-airbnb",
                    sender: "Airbnb",
                    email: "explore@airbnb.com",
                    subject: "Start planning your next trip",
                    body: "<p>Explore new destinations and find the perfect place to stay.</p>"
                ),
            ],
            "tut-bill": [
                tutorialMessage(
                    id: "msg-bill-1",
                    threadID: "tut-bill",
                    sender: "Chase",
                    email: "no-reply@chase.com",
                    subject: "Your statement is ready",
                    body: "<p>Your March statement is now available. Minimum payment of $42.18 is due May 21.</p>"
                ),
            ],
        ]
    }

    private static var sarahReply: MailMessage {
        tutorialMessage(
            id: "msg-sarah-2",
            threadID: "tut-sarah",
            sender: "Sarah Chen",
            email: "sarah@example.com",
            subject: "Quick question about this weekend",
            body: "<p>Great, thanks. Alex may join too, so reply-all if that works.</p>"
        )
    }

    private static func tutorialThread(
        id: String,
        sender: String,
        email: String,
        subject: String,
        snippet: String,
        hoursAgo: Int,
        unread: Bool,
        messageCount: Int = 1,
        categories: [String] = []
    ) -> MailThread {
        let date = now.addingTimeInterval(TimeInterval(-hoursAgo * 3_600))
        return MailThread(
            id: id,
            sender: sender,
            senderEmail: email,
            subject: subject,
            snippet: snippet,
            dateLabel: "",
            categories: categories,
            avatarText: String(sender.prefix(1)),
            isUnread: unread,
            bodyPreview: snippet,
            bodyHTML: "",
            date: date,
            messageCount: messageCount
        )
    }

    private static func tutorialMessage(
        id: String,
        threadID: String,
        sender: String,
        email: String,
        subject: String,
        body: String
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadID: threadID,
            senderName: sender,
            senderEmail: email,
            subject: subject,
            timestamp: Int64(Date().timeIntervalSince1970),
            bodyHTML: body,
            bodyText: nil,
            recipients: [MessageRecipient(name: "You", email: "you@swiftmail.example", kind: "to")]
        )
    }

    // MARK: Full-mailbox search

    /// Remote results for `remoteSearchQuery`; nil until a backend search for
    /// the *current* query lands (the UI shows the local filter meanwhile).
    private var remoteSearchQuery: String?
    private var remoteSearchResults: [MailThread]?
    private var remoteSearchNextPageToken: String?
    private var searchPageLoadID: UUID?
    /// The query the user currently has typed — stale remote responses are
    /// dropped against this.
    private var activeSearchQuery = ""
    private var searchGeneration = 0

    /// Instant, local filter over the loaded threads (INSTANCY: shown while
    /// the Gmail-backed search is in flight).
    func localSearchMatches(_ query: String) -> [MailThread] {
        guard !query.isEmpty else { return threads }
        return threads.filter {
            $0.subject.localizedCaseInsensitiveContains(query)
                || $0.sender.localizedCaseInsensitiveContains(query)
                || $0.senderEmail.localizedCaseInsensitiveContains(query)
                || $0.snippet.localizedCaseInsensitiveContains(query)
        }
    }

    @MainActor
    func searchQueryChanged(to query: String) {
        searchGeneration &+= 1
        activeSearchQuery = query
        if remoteSearchQuery != query {
            remoteSearchQuery = nil
            remoteSearchResults = nil
            remoteSearchNextPageToken = nil
            searchPageLoadID = nil
        }
    }

    /// Remote results if they belong to this exact query, else nil.
    @MainActor
    func searchResults(for query: String) -> [MailThread]? {
        remoteSearchQuery == query ? remoteSearchResults : nil
    }

    /// The next cursor belongs to the exact query that produced it. Keeping
    /// that association in the store prevents delayed UI callbacks from
    /// paging a different account or search generation.
    @MainActor
    func searchNextPageToken(for query: String) -> String? {
        remoteSearchQuery == query ? remoteSearchNextPageToken : nil
    }

    /// A lazy stack can report its final row more than once while laying out.
    /// Coalesce those callbacks here so the view stays declarative and the
    /// same Gmail page is never requested concurrently.
    @MainActor
    func loadNextSearchPage(for query: String) async {
        guard searchPageLoadID == nil,
              let pageToken = searchNextPageToken(for: query)
        else { return }
        let loadID = UUID()
        searchPageLoadID = loadID
        defer {
            if searchPageLoadID == loadID {
                searchPageLoadID = nil
            }
        }
        _ = await runBackendSearch(query, pageToken: pageToken)
    }

    /// Recipient autocomplete for the compose fields. Fragments shorter than
    /// two characters would match half the mailbox, so they return nothing.
    func contactSuggestions(for token: String) async -> [Contact] {
        guard token.count >= 2 else { return [] }
        return (try? await engine.searchContacts(query: token)) ?? []
    }

    @MainActor
    func searchMailbox(_ query: String) async {
        guard !query.isEmpty, activeSearchQuery == query, let accountID = visibleAccountID else { return }
        guard !online else {
            _ = await runBackendSearch(query)
            return
        }
        let generation = searchGeneration
        guard let cached = try? await engine.cachedSearch(query: query, accountID: accountID),
              !Task.isCancelled, visibleAccountID == accountID, searchGeneration == generation,
              activeSearchQuery == query else { return }
        remoteSearchQuery = query
        remoteSearchResults = cached
        remoteSearchNextPageToken = nil
    }

    @MainActor
    func runBackendSearch(
        _ query: String,
        pageToken: String? = nil
    ) async -> MailOperationAdapterResult<SearchPage> {
        if let pageToken {
            guard activeSearchQuery == query,
                  remoteSearchQuery == query,
                  remoteSearchNextPageToken == pageToken
            else {
                return .localFailure(.staleRequest)
            }
        }
        activeSearchQuery = query
        searchGeneration &+= 1
        let generation = searchGeneration
        guard let accountID = visibleAccountID else { return .localFailure(.missingAccount) }
        guard !query.isEmpty else { return .localFailure(.emptyResource) }
        let requestID = uuid()
        let input = SearchMailInput(
            schemaVersion: 1,
            query: query,
            pageToken: pageToken,
            limit: 50
        )
        let envelope = await execute(
            id: "searchMail",
            input: input,
            accountID: accountID,
            requestID: requestID,
            scope: .mailboxReadOnly(accountID: accountID)
        )
        guard visibleAccountID == accountID else { return .localFailure(.staleAccount) }
        guard searchGeneration == generation, activeSearchQuery == query else {
            return .localFailure(.staleRequest)
        }
        guard case .success(_, .searchMail(let operationThreads, let nextPageToken)) = envelope.outcome else {
            if case .failure = envelope.outcome { return .executorFailure(envelope) }
            return .localFailure(.unexpectedOutput)
        }
        let page = SearchPage(
            threads: operationThreads.map(Self.mailThread(from:)),
            nextPageToken: nextPageToken
        )
        remoteSearchQuery = query
        if pageToken == nil {
            remoteSearchResults = page.threads
        } else {
            var merged = remoteSearchResults ?? []
            var seenThreadIDs = Set(merged.map(\.id))
            merged.append(contentsOf: page.threads.filter {
                seenThreadIDs.insert($0.id).inserted
            })
            remoteSearchResults = merged
        }
        remoteSearchNextPageToken = page.nextPageToken
        return .success(value: page, envelope: envelope)
    }

    /// Concatenated HTML of the opened thread's messages (real backend bodies),
    /// falling back to the thread's own preview HTML while messages load.
    var openedBodyHTML: String {
        let bodies = openedMessages.map(\.bodyHTML).filter { !$0.isEmpty }
        guard !bodies.isEmpty else { return openedThread?.bodyHTML ?? "" }
        return bodies.joined(separator: "\n<hr class=\"zen-msg-sep\"/>\n")
    }

    /// Loads the newest bounded page for the selected mailbox or label.
    ///
    /// A warm cache is published synchronously by selection methods before this
    /// function runs. Forced refreshes replace only the newest edge and preserve
    /// a deep reader's current window.
    ///
    /// - Parameter force: Whether to bypass a warm newest-page cache.
    /// - Parameter localOnly: Whether to read only the local projection and
    ///   leave remote reconciliation to the background sync pass.
    @MainActor
    func load(force: Bool = false, localOnly: Bool = false) async {
        if isTutorialMode {
            syncTutorialThreads()
            return
        }
        let key = currentThreadCacheKey
        if !force, let cached = threadCache[key] {
            applyThreads(cached)
            if localOnly { return }
            await loadLabels()
            return
        }
        // A deep window deliberately omits the newest edge. A background sync
        // must not teleport that reader to page one; adjacent pages will pick up
        // persisted changes as the user returns toward the top.
        if force,
           let state = threadWindowStates[key],
           state.hasNewer,
           threadCache[key] != nil {
            await refreshUnreadInboxCount()
            await loadLabels(force: true)
            return
        }
        guard force || !loadingMailboxes.contains(key) else { return }
        nextMailboxLoadToken &+= 1
        let loadToken = nextMailboxLoadToken
        mailboxLoadTokens[key] = loadToken
        loadingMailboxes.insert(key)
        defer {
            if mailboxLoadTokens[key] == loadToken {
                mailboxLoadTokens.removeValue(forKey: key)
                loadingMailboxes.remove(key)
            }
        }
        let mailboxToLoad = mailbox
        let labelIDToLoad = selectedUserLabelID
        let accountIDToLoad = visibleAccountID
        await waitForEngineAccount()
        do {
            let page: MailThreadPage
            if let labelIDToLoad, let accountIDToLoad {
                if localOnly {
                    let localThreads = try await engine.threads(
                        labelID: labelIDToLoad,
                        accountID: accountIDToLoad
                    )
                    let sorted = Self.sortedMailboxThreads(localThreads)
                    page = MailThreadPage(
                        threads: Array(sorted.prefix(Self.threadPageSize)),
                        hasMore: sorted.count > Self.threadPageSize
                    )
                } else {
                    page = try await engine.threadPage(
                        labelID: labelIDToLoad,
                        accountID: accountIDToLoad,
                        direction: .newest,
                        limit: Self.threadPageSize
                    )
                }
            } else if labelIDToLoad == nil {
                if force && !localOnly {
                    page = try await engine.threadPage(
                        in: mailboxToLoad,
                        direction: .newest,
                        limit: Self.threadPageSize
                    )
                } else {
                    page = try await mailboxPage(
                        for: mailboxToLoad,
                        intent: localOnly ? .speculative : .demand
                    )
                }
            } else {
                page = MailThreadPage(threads: [], hasMore: false)
            }
            guard mailboxLoadTokens[key] == loadToken,
                  mailbox == mailboxToLoad,
                  selectedUserLabelID == labelIDToLoad,
                  visibleAccountID == accountIDToLoad else { return }
            let pageThreads = labelIDToLoad == nil
                ? visibleThreads(page.threads, in: mailboxToLoad)
                : page.threads
            let existing = threadCache[key] ?? []
            let visibleIDs = visibleThreadListIDs
            let refreshedPageIDs = Set(pageThreads.map(\.id))
            let visibleRowRequiresExistingWindow = visibleIDs.contains { !refreshedPageIDs.contains($0) }
            let shouldMergeRefresh = force && !existing.isEmpty && visibleRowRequiresExistingWindow
            let loaded = shouldMergeRefresh
                ? Self.mergingThreadPages(existing, pageThreads)
                : pageThreads
            threadCache[key] = loaded
            threadWindowStates[key] = ThreadWindowState(
                hasNewer: false,
                hasOlder: page.hasMore || (shouldMergeRefresh && loaded.count > pageThreads.count),
                pendingTrimEdge: loaded.count > Self.threadWindowLimit ? .older : nil
            )
            applyThreads(loaded)
            if localOnly,
               mailboxToLoad == .inbox,
               labelIDToLoad == nil,
               loaded.isEmpty {
                syncStatus = .syncing
            }
            if mailboxToLoad == .inbox, labelIDToLoad == nil {
                if !localOnly && (page.hasMore || engine.unreadThreadCountIsAuthoritative) {
                    await refreshUnreadInboxCount()
                } else {
                    setUnreadInboxCount(pageThreads.lazy.filter(\.isUnread).count)
                }
            }
            settleCurrentThreadWindowIfPossible()
        } catch {
            guard mailboxLoadTokens[key] == loadToken,
                  mailbox == mailboxToLoad,
                  selectedUserLabelID == labelIDToLoad,
                  visibleAccountID == accountIDToLoad else { return }
            if let cached = threadCache[key] {
                applyThreads(cached)
            } else {
                threads = []
                selectedThreadID = nil
            }
        }
        if !threads.isEmpty { justHitInboxZero = false }
        if localOnly { return }
        await loadLabels(force: force)
    }

    /// Returns the one active newest-page read for this account/cache epoch.
    ///
    /// A selected mailbox can therefore await a prefetch already touching Core
    /// Data or Gmail. Swift concurrency donates the waiting task's priority to
    /// the shared task, so demand promotes useful speculative work.
    @MainActor
    private func mailboxPage(
        for mailbox: Mailbox,
        intent: ReadIntent
    ) async throws -> MailThreadPage {
        await waitForEngineAccount()
        let key = MailboxPageReadKey(
            accountID: visibleAccountID,
            mailboxID: mailbox.id,
            cacheGeneration: cacheGeneration
        )
        if let active = mailboxPageReads[key] {
            if intent == .demand, active.intent == .speculative {
                mailboxPageReads[key] = active.promotedToDemand()
            }
            let page = try await active.task.value
            if intent == .demand,
               active.intent == .speculative,
               page.threads.isEmpty {
                return try await engine.threadPage(
                    in: mailbox,
                    direction: .newest,
                    limit: Self.threadPageSize
                )
            }
            return page
        }

        nextReadToken &+= 1
        let token = nextReadToken
        let task = Task(priority: intent == .demand ? .userInitiated : .utility) { [engine] in
            if intent == .demand {
                try await engine.threadPage(
                    in: mailbox,
                    direction: .newest,
                    limit: Self.threadPageSize
                )
            } else {
                try await engine.localThreadPage(
                    in: mailbox,
                    direction: .newest,
                    limit: Self.threadPageSize
                )
            }
        }
        mailboxPageReads[key] = ActiveRead(token: token, intent: intent, task: task)
        defer {
            if mailboxPageReads[key]?.token == token {
                mailboxPageReads.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    /// Coalesces speculative reading-pane work with demand for the same target.
    ///
    /// Concurrent demand reads retain their existing last-request-wins behavior;
    /// only a speculative/demand overlap is shared. This preserves explicit
    /// refresh semantics while removing the interaction-time prefetch race.
    @MainActor
    private func readingPane(
        for threadID: MailThread.ID,
        intent: ReadIntent
    ) async throws -> ReadingPanePayload {
        await waitForEngineAccount()
        let key = ReadingPaneReadKey(
            accountID: visibleAccountID,
            threadID: threadID,
            cacheGeneration: cacheGeneration
        )
        if intent == .demand, let localRead = localReadingPaneReads[key] {
            localReadingPaneReads[key] = localRead.promotedToDemand()
            if let payload = try? await localRead.task.value {
                return payload
            }
        }
        if let active = readingPaneReads[key],
           intent == .speculative || active.intent == .speculative {
            if intent == .demand {
                readingPaneReads[key] = active.promotedToDemand()
            }
            return try await active.task.value
        }

        nextReadToken &+= 1
        let token = nextReadToken
        let task = Task(priority: intent == .demand ? .userInitiated : .utility) { [engine] in
            let snapshot = try await engine.readingPane(threadID: threadID)
            return await Task.detached(priority: .utility) {
                ReadingPanePayload(
                    snapshot: snapshot,
                    retainedCost: RetainedByteCost.readingPane(snapshot)
                )
            }.value
        }
        readingPaneReads[key] = ActiveRead(token: token, intent: intent, task: task)
        defer {
            if readingPaneReads[key]?.token == token {
                readingPaneReads.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    @MainActor
    private func locallyAvailableReadingPane(
        for threadID: MailThread.ID
    ) async throws -> ReadingPanePayload? {
        await waitForEngineAccount()
        let key = ReadingPaneReadKey(
            accountID: visibleAccountID,
            threadID: threadID,
            cacheGeneration: cacheGeneration
        )
        if let active = readingPaneReads[key] {
            return try await active.task.value
        }
        if let active = localReadingPaneReads[key] {
            return try await active.task.value
        }

        nextReadToken &+= 1
        let token = nextReadToken
        let task: Task<ReadingPanePayload?, Error> = Task(priority: .utility) { [engine] in
            guard let snapshot = try await engine.locallyAvailableReadingPane(
                threadID: threadID
            ) else { return nil }
            return await Task.detached(priority: .utility) {
                ReadingPanePayload(
                    snapshot: snapshot,
                    retainedCost: RetainedByteCost.readingPane(snapshot)
                )
            }.value
        }
        localReadingPaneReads[key] = ActiveRead(
            token: token,
            intent: .speculative,
            task: task
        )
        defer {
            if localReadingPaneReads[key]?.token == token {
                localReadingPaneReads.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    /// Warms every system mailbox from the local engine without changing the
    /// visible selection. Sidebar navigation can then swap projections
    /// synchronously instead of showing an empty pane while Core Data reads.
    @MainActor
    func prefetchMailboxes() async {
        let generation = cacheGeneration
        let accountID = visibleAccountID
        let mailboxes = [Mailbox.inbox, .sent].filter {
            threadCache[$0.id] == nil && !loadingMailboxes.contains($0.id)
        }
        guard !mailboxes.isEmpty else { return }

        await withTaskGroup(of: PrefetchedMailbox?.self) { group in
            for mailbox in mailboxes {
                group.addTask { @MainActor [weak self] in
                    guard let self,
                          let page = try? await self.mailboxPage(
                              for: mailbox,
                              intent: .speculative
                          )
                    else { return nil }
                    return PrefetchedMailbox(mailbox: mailbox, page: page)
                }
            }

            for await result in group {
                guard let result,
                      !result.page.threads.isEmpty,
                      cacheGeneration == generation,
                      visibleAccountID == accountID,
                      threadCache[result.mailbox.id] == nil
                else { continue }
                let loaded = visibleThreads(result.page.threads, in: result.mailbox)
                threadCache[result.mailbox.id] = loaded
                threadWindowStates[result.mailbox.id] = ThreadWindowState(
                    hasNewer: false,
                    hasOlder: result.page.hasMore
                )
                if selectedUserLabelID == nil, mailbox == result.mailbox {
                    applyThreads(loaded)
                }
                if result.mailbox == .inbox {
                    if result.page.hasMore || engine.unreadThreadCountIsAuthoritative {
                        await refreshUnreadInboxCount()
                    } else {
                        setUnreadInboxCount(loaded.lazy.filter(\.isUnread).count)
                    }
                }
            }
        }
    }

    /// Updates paging from the IDs SwiftUI reports as actually visible.
    ///
    /// The store starts an adjacent local-cache read before the viewport reaches
    /// an edge. Calls are idempotent while a page is already in flight.
    ///
    /// - Parameter visibleThreadIDs: Thread scroll targets intersecting the viewport.
    @MainActor
    @discardableResult
    func threadListViewportChanged(visibleThreadIDs: Set<MailThread.ID>) -> [MailThread] {
        visibleThreadListIDs = visibleThreadIDs
        guard !visibleThreadIDs.isEmpty,
              let cached = threadCache[currentThreadCacheKey],
              !cached.isEmpty
        else {
            settleCurrentThreadWindowIfPossible()
            return []
        }

        let visibleIndexes = visibleThreadIDs.compactMap { threadIndexByID[$0] }
        guard let firstVisibleIndex = visibleIndexes.min(),
              let lastVisibleIndex = visibleIndexes.max()
        else { return [] }

        if firstVisibleIndex <= Self.threadPagePrefetchThreshold {
            requestAdjacentThreadPage(at: .newer)
        }
        // A sparse category can end well before the last unfiltered row.
        let atCategoryEnd = mailbox == .inbox && selectedUserLabelID == nil
            && !threadListProjection.tabs.isEmpty
            && presentedThreadIDs.last.map(visibleThreadIDs.contains) == true
        if cached.count - 1 - lastVisibleIndex <= Self.threadPagePrefetchThreshold
            || (atCategoryEnd && cached.count <= Self.threadWindowLimit) {
            requestAdjacentThreadPage(at: .older)
        }
        settleCurrentThreadWindowIfPossible()
        return Self.viewportPrefetchThreads(
            in: cached,
            visibleIndexes: visibleIndexes.sorted(),
            direction: threadListScrollDirection
        )
    }

    /// Prioritizes rows already onscreen, followed by their immediate
    /// neighbors. The bounded consumer limit prevents a fast scroll from
    /// turning historical metadata hydration back into an archive crawl.
    private static func viewportPrefetchThreads(
        in threads: [MailThread],
        visibleIndexes: [Int],
        direction: ThreadScrollDirection
    ) -> [MailThread] {
        guard let first = visibleIndexes.first, let last = visibleIndexes.last else { return [] }
        var indexes = visibleIndexes
        indexes.reserveCapacity(
            visibleIndexes.count + messagePrefetchLimit + reverseMessagePrefetchLimit
        )

        switch direction {
        case .older:
            for distance in 1...messagePrefetchLimit {
                let index = last + distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
            for distance in 1...reverseMessagePrefetchLimit {
                let index = first - distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
        case .newer:
            for distance in 1...messagePrefetchLimit {
                let index = first - distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
            for distance in 1...reverseMessagePrefetchLimit {
                let index = last + distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
        }
        var seen: Set<Int> = []
        return indexes.compactMap { index in
            guard threads.indices.contains(index), seen.insert(index).inserted else { return nil }
            return threads[index]
        }
    }

    /// Warms the exact visible neighborhood without publishing task state back
    /// into SwiftUI during trackpad momentum. Repeated visibility reports for
    /// the same rows collapse into one bounded task.
    @MainActor
    func prefetchThreadListViewport(_ candidates: [MailThread], darkMode: Bool, remoteImages: Bool = false) {
        guard ApplicationActivityState.shared.isVisible, !candidates.isEmpty else { return }
        let key = [
            visibleAccountID ?? "none",
            currentThreadCacheKey,
            darkMode ? "dark" : "light",
            remoteImages ? "remote" : "blocked",
            candidates.prefix(Self.documentPrefetchLimit).map(\.id).joined(separator: "|"),
        ].joined(separator: ":")
        guard key != viewportPrefetchKey else { return }
        viewportPrefetchKey = key
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prefetchMessages(for: candidates)
            guard !Task.isCancelled else { return }
            await self.prefetchRenderedDocuments(for: candidates, darkMode: darkMode, remoteImages: remoteImages)
        }
    }

    /// Records whether native scrolling is idle and settles deferred trimming.
    ///
    /// Fetching may overlap trackpad momentum; removing an offscreen page may
    /// not. Delaying that structural mutation prevents a visible content jump.
    ///
    /// - Parameters:
    ///   - isIdle: `true` only for SwiftUI's `.idle` scroll phase.
    ///   - velocityY: Native vertical scroll velocity. Positive values travel
    ///     toward older rows in the newest-first list.
    @MainActor
    func threadListScrollPhaseChanged(isIdle: Bool, velocityY: CGFloat? = nil) {
        threadListScrollIsIdle = isIdle
        if let velocityY, abs(velocityY) > 1 {
            threadListScrollDirection = velocityY > 0 ? .older : .newer
        }
        if isIdle {
            settleCurrentThreadWindowIfPossible()
        }
    }

    /// Requests another older page when a filtered Inbox category has no rows.
    ///
    /// Category filtering happens over the bounded Inbox window. This hook lets
    /// a sparse category advance one page at a time instead of incorrectly
    /// presenting an empty state while older cached Inbox rows remain.
    @MainActor
    func threadListNeedsRowsForEmptyProjection() {
        guard mailbox == .inbox, !threads.isEmpty else { return }
        requestAdjacentThreadPage(at: .older)
    }

    /// Starts one serialized adjacent-page task without blocking the scroll callback.
    ///
    /// - Parameter edge: Chronological edge that is nearing the viewport.
    @MainActor
    private func requestAdjacentThreadPage(at edge: ThreadWindowLoadEdge) {
        let key = currentThreadCacheKey
        guard var state = threadWindowStates[key],
              !state.loadingNewer,
              !state.loadingOlder
        else { return }
        switch edge {
        case .newer:
            guard state.hasNewer else { return }
            state.loadingNewer = true
        case .older:
            guard state.hasOlder else { return }
            state.loadingOlder = true
        }
        threadWindowStates[key] = state
        Task { @MainActor [weak self] in
            await self?.loadAdjacentThreadPage(at: edge, cacheKey: key)
        }
    }

    /// Loads and merges one keyset page surrounding the current bounded window.
    ///
    /// Results are rejected if account, list, generation, or cursor ownership
    /// changes while Core Data is reading. The merge is published before any
    /// optional offscreen trim so newly reached rows are immediately available.
    ///
    /// - Parameters:
    ///   - edge: Chronological edge to load.
    ///   - cacheKey: Cache identity captured when the request began.
    @MainActor
    private func loadAdjacentThreadPage(
        at edge: ThreadWindowLoadEdge,
        cacheKey: String
    ) async {
        let generation = cacheGeneration
        let accountID = visibleAccountID
        let mailboxToLoad = mailbox
        let labelIDToLoad = selectedUserLabelID
        guard cacheKey == currentThreadCacheKey,
              let cached = threadCache[cacheKey],
              let boundaryThread = edge == .newer ? cached.first : cached.last
        else {
            clearThreadPageLoadingFlag(at: edge, cacheKey: cacheKey)
            return
        }
        let boundaryID = boundaryThread.id
        let direction: MailThreadPageDirection = edge == .newer
            ? .newer(than: MailThreadCursor(thread: boundaryThread))
            : .older(than: MailThreadCursor(thread: boundaryThread))

        await waitForEngineAccount()
        do {
            let page: MailThreadPage
            if let labelIDToLoad, let accountID {
                page = try await engine.threadPage(
                    labelID: labelIDToLoad,
                    accountID: accountID,
                    direction: direction,
                    limit: Self.threadPageSize
                )
            } else if labelIDToLoad == nil {
                page = try await engine.threadPage(
                    in: mailboxToLoad,
                    direction: direction,
                    limit: Self.threadPageSize
                )
            } else {
                page = MailThreadPage(threads: [], hasMore: false)
            }

            guard cacheGeneration == generation,
                  visibleAccountID == accountID,
                  mailbox == mailboxToLoad,
                  selectedUserLabelID == labelIDToLoad,
                  currentThreadCacheKey == cacheKey,
                  threadCache[cacheKey]?.contains(where: { $0.id == boundaryID }) == true
            else {
                clearThreadPageLoadingFlag(at: edge, cacheKey: cacheKey)
                return
            }

            let pageThreads = labelIDToLoad == nil
                ? visibleThreads(page.threads, in: mailboxToLoad)
                : page.threads
            let merged = Self.mergingThreadPages(threadCache[cacheKey] ?? [], pageThreads)
            threadCache[cacheKey] = merged
            var state = threadWindowStates[cacheKey] ?? ThreadWindowState(
                hasNewer: false,
                hasOlder: false
            )
            switch edge {
            case .newer:
                state.loadingNewer = false
                state.hasNewer = page.hasMore
                if merged.count > Self.threadWindowLimit {
                    state.pendingTrimEdge = .older
                }
            case .older:
                state.loadingOlder = false
                state.hasOlder = page.hasMore
                if merged.count > Self.threadWindowLimit {
                    state.pendingTrimEdge = .newer
                }
            }
            threadWindowStates[cacheKey] = state
            applyThreads(merged)
            settleCurrentThreadWindowIfPossible()
            await prefetchMessages(for: pageThreads)
        } catch {
            clearThreadPageLoadingFlag(at: edge, cacheKey: cacheKey)
        }
    }

    /// Releases one in-flight marker after a rejected or failed page read.
    ///
    /// - Parameters:
    ///   - edge: Edge whose task completed without publishing.
    ///   - cacheKey: Cache identity owned by that task.
    @MainActor
    private func clearThreadPageLoadingFlag(
        at edge: ThreadWindowLoadEdge,
        cacheKey: String
    ) {
        guard var state = threadWindowStates[cacheKey] else { return }
        switch edge {
        case .newer: state.loadingNewer = false
        case .older: state.loadingOlder = false
        }
        threadWindowStates[cacheKey] = state
    }

    /// Removes one offscreen edge after an expanded window exceeds three pages.
    ///
    /// The visible and opened documents are protected. If the candidate edge is
    /// still visible, trimming remains pending until a later visibility update.
    @MainActor
    private func settleCurrentThreadWindowIfPossible() {
        let key = currentThreadCacheKey
        guard threadListScrollIsIdle,
              var state = threadWindowStates[key],
              let trimEdge = state.pendingTrimEdge,
              var cached = threadCache[key],
              cached.count > Self.threadWindowLimit
        else { return }
        let trimCount = cached.count - Self.threadWindowLimit
        let candidateRange: ArraySlice<MailThread>
        switch trimEdge {
        case .newer:
            candidateRange = cached.prefix(trimCount)
        case .older:
            candidateRange = cached.suffix(trimCount)
        }
        let candidates = Array(candidateRange)
        guard candidates.allSatisfy({ !visibleThreadListIDs.contains($0.id) }) else { return }

        if let openedThreadID,
           openedExternalThread == nil,
           let opened = candidates.first(where: { $0.id == openedThreadID }) {
            openedExternalThread = opened
        }
        switch trimEdge {
        case .newer:
            cached.removeFirst(trimCount)
            state.hasNewer = true
        case .older:
            cached.removeLast(trimCount)
            state.hasOlder = true
        }
        state.pendingTrimEdge = nil
        threadCache[key] = cached
        threadWindowStates[key] = state
        applyThreads(cached)
    }

    /// Merges pages by immutable thread ID and restores canonical mailbox order.
    ///
    /// - Parameters:
    ///   - first: Existing or freshly fetched page.
    ///   - second: Adjacent or retained page whose duplicate values take precedence.
    /// - Returns: Deduplicated newest-to-oldest rows.
    private static func mergingThreadPages(
        _ first: [MailThread],
        _ second: [MailThread]
    ) -> [MailThread] {
        var rowsByID = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0) })
        rowsByID.merge(second.map { ($0.id, $0) }) { _, newerValue in newerValue }
        return sortedMailboxThreads(Array(rowsByID.values))
    }

    /// Publishes an exact unread Inbox count only when its value changes.
    ///
    /// - Parameter count: Complete Inbox unread count, never a window subtotal.
    private func setUnreadInboxCount(_ count: Int) {
        unreadInboxCount = max(0, count)
        publishUnreadInboxCountIfChanged()
    }

    func checkMail() async {
        guard !isTutorialMode else { return }
        await engine.requestReconnectSync()
        await load(force: true)
    }

    /// Refreshes the exact Inbox badge independently from bounded thread rows.
    @MainActor
    func refreshUnreadInboxCount() async {
        await waitForEngineAccount()
        let generation = cacheGeneration
        let accountID = visibleAccountID
        guard let count = try? await engine.unreadThreadCount(in: .inbox),
              cacheGeneration == generation,
              visibleAccountID == accountID
        else { return }
        setUnreadInboxCount(count)
    }

    /// Warms message bodies for the rows closest to the viewport. Existing
    /// bodies are local reads; metadata-only historical rows may perform a
    /// bounded Gmail fetch. Speculation stops under low-power or thermal stress.
    @MainActor
    func prefetchMessages(for threads: [MailThread]) async {
        // Synthetic tutorial IDs must never reach Gmail.
        guard !isTutorialMode, ApplicationActivityState.shared.isVisible else { return }
        let processInfo = ProcessInfo.processInfo
        guard !processInfo.isLowPowerModeEnabled else { return }
        switch processInfo.thermalState {
        case .serious, .critical:
            return
        case .nominal, .fair:
            break
        @unknown default:
            return
        }
        let generation = cacheGeneration
        let accountID = visibleAccountID
        var seen: Set<MailThread.ID> = []
        let threadIDs = threads.prefix(Self.messagePrefetchLimit).map(\.id).filter {
            seen.insert($0).inserted
                && messageCache[$0] == nil
        }
        let allowsRemoteHydration = networkPath.isOnline
            && !networkPath.isExpensive
            && !networkPath.isConstrained
        let remoteThreadIDs = allowsRemoteHydration
            ? Array(threadIDs.prefix(Self.remoteMessagePrefetchLimit))
            : []
        let localLimit = max(0, Self.localMessagePrefetchLimit - remoteThreadIDs.count)
        let localThreadIDs = Array(
            threadIDs
                .dropFirst(remoteThreadIDs.count)
                .prefix(localLimit)
        )
        let jobs = remoteThreadIDs.map {
            MessagePrefetchJob(threadID: $0, source: .remote)
        } + localThreadIDs.map {
            MessagePrefetchJob(threadID: $0, source: .local)
        }
        guard !jobs.isEmpty else { return }

        await withTaskGroup(of: PrefetchedMessages?.self) { group in
            var iterator = jobs.makeIterator()
            for _ in 0..<min(Self.messagePrefetchConcurrency, jobs.count) {
                guard let job = iterator.next() else { break }
                group.addTask { @MainActor [weak self] in
                    await self?.prefetchedMessages(for: job)
                }
            }

            while let result = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                if let result,
                   cacheGeneration == generation,
                   visibleAccountID == accountID,
                   messageCache[result.threadID] == nil {
                    storeCachedMessages(
                        result.payload.snapshot.messages,
                        retainedCost: result.payload.retainedCost,
                        requiresRefresh: result.payload.snapshot.requiresContentRefresh,
                        for: result.threadID
                    )
                    for (messageID, attachments) in result.payload.snapshot.attachmentsByMessageID {
                        messageAttachmentCache[messageID] = attachments
                    }
                    if openedThreadID == result.threadID {
                        openedMessages = result.payload.snapshot.messages
                        openedAttachments = result.payload.snapshot.attachmentsByMessageID.filter {
                            !$0.value.isEmpty
                        }
                    }
                }
                if let job = iterator.next() {
                    group.addTask { @MainActor [weak self] in
                        await self?.prefetchedMessages(for: job)
                    }
                }
            }
        }
    }

    @MainActor
    private func prefetchedMessages(
        for job: MessagePrefetchJob
    ) async -> PrefetchedMessages? {
        let payload: ReadingPanePayload?
        switch job.source {
        case .local:
            payload = try? await locallyAvailableReadingPane(for: job.threadID)
        case .remote:
            payload = try? await readingPane(
                for: job.threadID,
                intent: .speculative
            )
        }
        guard let payload else { return nil }
        return PrefetchedMessages(threadID: job.threadID, payload: payload)
    }

    /// Builds the warm reading-pane documents for the first visible rows after
    /// their local messages are cached. Rendering stays bounded and off-main;
    /// selecting one of these rows becomes a cache lookup instead of HTML work.
    @MainActor
    /// Only HTML is prepared here. WebKit loads images when the document is displayed.
    func prefetchRenderedDocuments(for threads: [MailThread], darkMode: Bool, remoteImages: Bool) async {
        guard ApplicationActivityState.shared.isVisible else { return }
        let processInfo = ProcessInfo.processInfo
        guard !processInfo.isLowPowerModeEnabled else { return }
        switch processInfo.thermalState {
        case .serious, .critical:
            return
        case .nominal, .fair:
            break
        @unknown default:
            return
        }
        guard let accountID = visibleAccountID else { return }
        let currentUserEmail = activeAccountEmail
        let inputs = threads.prefix(Self.documentPrefetchLimit).compactMap { thread -> (EmailDocumentRenderInput, EmailDocumentAssetKey)? in
            guard let messages = messageCache[thread.id], !messages.isEmpty else { return nil }
            return Self.prefetchedDocumentRequest(
                accountID: accountID,
                threadID: thread.id,
                messages: messages,
                attachmentsByMessageID: Dictionary(uniqueKeysWithValues: messages.compactMap { message in
                    messageAttachmentCache[message.id].map { (message.id, $0) }
                }),
                darkMode: darkMode,
                remoteImages: remoteImages,
                currentUserEmail: currentUserEmail
            )
        }
        guard !inputs.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            var iterator = inputs.makeIterator()
            for _ in 0..<min(Self.documentPrefetchConcurrency, inputs.count) {
                guard let (input, key) = iterator.next() else { break }
                group.addTask {
                    _ = await EmailDocumentRenderCache.shared.document(
                        for: input,
                        assetKey: key,
                        priority: .utility
                    )
                }
            }
            while await group.next() != nil {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                guard let (input, key) = iterator.next() else { continue }
                group.addTask {
                    _ = await EmailDocumentRenderCache.shared.document(
                        for: input,
                        assetKey: key,
                        priority: .utility
                    )
                }
            }
        }
    }

    /// The render input and cache key a prefetch warms for one thread. They
    /// must equal what the reading pane asks for when that thread opens, or
    /// the warm document is never hit.
    nonisolated static func prefetchedDocumentRequest(
        accountID: Account.ID,
        threadID: MailThread.ID,
        messages: [MailMessage],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]],
        darkMode: Bool,
        remoteImages: Bool = false,
        currentUserEmail: String?
    ) -> (EmailDocumentRenderInput, EmailDocumentAssetKey)? {
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID,
            revision: 0,
            accountID: accountID,
            messages: messages,
            fallbackHTML: "",
            attachmentsByMessageID: attachmentsByMessageID
        )
        guard let key = metadata.documentAssetKey(remoteImages: remoteImages, darkMode: darkMode) else {
            return nil
        }
        let input = metadata.documentRenderInput(
            remoteImages: remoteImages,
            darkMode: darkMode,
            currentUserEmail: currentUserEmail
        )
        return (input, key)
    }

    private func cachedMessages(for threadID: MailThread.ID) -> [MailMessage]? {
        guard let messages = messageCache[threadID] else { return nil }
        touchMessageCache(threadID)
        return messages
    }

    private func storeCachedMessages(
        _ messages: [MailMessage],
        retainedCost: Int,
        requiresRefresh: Bool,
        for threadID: MailThread.ID
    ) {
        messageCacheTotalCost -= messageCacheCosts[threadID] ?? 0
        messageCache[threadID] = messages
        messageCacheCosts[threadID] = retainedCost
        messageCacheTotalCost += retainedCost
        if requiresRefresh {
            staleMessageCacheThreadIDs.insert(threadID)
        } else {
            staleMessageCacheThreadIDs.remove(threadID)
        }
        touchMessageCache(threadID)
        trimMessageCacheIfNeeded()
    }

    private func removeCachedMessages(for threadID: MailThread.ID) {
        let removed = messageCache.removeValue(forKey: threadID) ?? []
        messageCacheTotalCost -= messageCacheCosts.removeValue(forKey: threadID) ?? 0
        messageCacheAccessOrder.removeAll { $0 == threadID }
        staleMessageCacheThreadIDs.remove(threadID)
        for message in removed {
            messageAttachmentCache.removeValue(forKey: message.id)
        }
    }

    private func touchMessageCache(_ threadID: MailThread.ID) {
        messageCacheAccessOrder.removeAll { $0 == threadID }
        messageCacheAccessOrder.append(threadID)
    }

    private func trimMessageCacheIfNeeded(
        countLimit requestedCountLimit: Int? = nil,
        costLimit requestedCostLimit: Int? = nil
    ) {
        let countLimit = requestedCountLimit ?? Self.messageCacheLimit
        let costLimit = requestedCostLimit ?? Self.messageCacheCostLimit
        while messageCache.count > countLimit || messageCacheTotalCost > costLimit {
            guard let index = messageCacheAccessOrder.firstIndex(where: { candidateID in
                candidateID != openedThreadID
                    && !readingPaneReads.keys.contains(where: { $0.threadID == candidateID })
                    && !localReadingPaneReads.keys.contains(where: { $0.threadID == candidateID })
            }) else { return }
            removeCachedMessages(for: messageCacheAccessOrder[index])
        }
    }

    private func cancelSpeculativeReads() {
        for key in mailboxPageReads.compactMap({
            $0.value.intent == .speculative ? $0.key : nil
        }) {
            mailboxPageReads.removeValue(forKey: key)?.task.cancel()
        }
        for key in readingPaneReads.compactMap({
            $0.value.intent == .speculative ? $0.key : nil
        }) {
            readingPaneReads.removeValue(forKey: key)?.task.cancel()
        }
        for key in localReadingPaneReads.compactMap({
            $0.value.intent == .speculative ? $0.key : nil
        }) {
            localReadingPaneReads.removeValue(forKey: key)?.task.cancel()
        }
    }

    /// Releases speculative reading-pane state while retaining the document
    /// currently under the user's eyes. All discarded data is reconstructible
    /// from the local persistence layer.
    @MainActor
    func handleMemoryPressure(_ level: MemoryPressureLevel) {
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        cancelSpeculativeReads()
        parkedAccountCaches.removeAll()
        let activeKey = currentThreadCacheKey
        threadCache = threadCache.filter { $0.key == activeKey }
        threadWindowStates = threadWindowStates.filter { $0.key == activeKey }
        if level == .warning {
            trimMessageCacheIfNeeded(
                countLimit: Self.warningMessageCacheLimit,
                costLimit: Self.warningMessageCacheCostLimit
            )
            return
        }
        let limit = level == .critical ? 1 : 16
        var retained: [MailThread.ID] = []
        if let openedThreadID, messageCache[openedThreadID] != nil {
            retained.append(openedThreadID)
        }
        for threadID in messageCacheAccessOrder.reversed()
        where retained.count < limit && !retained.contains(threadID) {
            retained.append(threadID)
        }
        let retainedIDs = Set(retained)
        for threadID in Array(messageCache.keys) where !retainedIDs.contains(threadID) {
            removeCachedMessages(for: threadID)
        }
    }

    /// Stops look-ahead immediately when macOS reports that all app windows are
    /// occluded. Warm state stays intact for an instant return to the app.
    @MainActor
    func handleApplicationVisibility(_ isVisible: Bool) {
        guard !isVisible else { return }
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        cancelSpeculativeReads()
    }

#if DEBUG
    var debugCachedMessageThreadIDs: Set<MailThread.ID> { Set(messageCache.keys) }
    var debugCachedMessageCost: Int { messageCacheTotalCost }
    var debugHasViewportPrefetchTask: Bool { viewportPrefetchTask != nil }
#endif

    @MainActor
    func loadLabels(force: Bool = false) async {
        guard let accountID = visibleAccountID else {
            userLabels = []
            return
        }
        if !force, let cached = labelCache[accountID] {
            let visible = UserLabelVisibility.visibleLabels(cached)
            labelCache[accountID] = visible
            userLabels = visible
            scheduleLabelDetailHydration(for: visible, accountID: accountID)
            return
        }
        do {
            let listed = try await engine.labels(accountID: accountID)
            guard visibleAccountID == accountID else { return }
            let previous = Dictionary(
                (labelCache[accountID] ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { current, _ in current }
            )
            let merged = listed.map { label in
                guard let cached = previous[label.id] else { return label }
                return GmailLabel(
                    id: label.id,
                    name: label.name,
                    colorHex: label.colorHex ?? cached.colorHex,
                    unreadThreadCount: label.unreadThreadCount ?? cached.unreadThreadCount
                )
            }
            let loaded = orderedLabels(
                UserLabelVisibility.visibleLabels(merged),
                accountID: accountID
            )
            labelCache[accountID] = loaded
            userLabels = loaded
            scheduleLabelDetailHydration(for: loaded, accountID: accountID)
        } catch {
            guard visibleAccountID == accountID else { return }
            let visible = UserLabelVisibility.visibleLabels(labelCache[accountID] ?? [])
            labelCache[accountID] = visible
            userLabels = visible
            scheduleLabelDetailHydration(for: visible, accountID: accountID)
        }
    }

    /// Publishes label names immediately, then fills optional Gmail color and
    /// unread-count metadata without delaying the rest of the mailbox load.
    @MainActor
    private func scheduleLabelDetailHydration(
        for labels: [GmailLabel],
        accountID: Account.ID
    ) {
        let missing = labels.filter { $0.unreadThreadCount == nil }
        let isRefreshDue = labelDetailsRefreshedAt[accountID].map {
            Date().timeIntervalSince($0) >= Self.labelDetailRefreshInterval
        } ?? false
        let pending = missing.isEmpty && isRefreshDue ? labels : missing
        guard !pending.isEmpty, labelDetailsTask == nil else { return }
        let engine = self.engine
        labelDetailsTask = Task { @MainActor [weak self] in
            for label in pending {
                guard !Task.isCancelled else { return }
                guard let details = try? await engine.labelDetails(label, accountID: accountID)
                else { continue }
                guard let self, self.visibleAccountID == accountID else { return }
                self.applyLabelDetails(details, accountID: accountID)
            }
            guard let self, self.visibleAccountID == accountID else { return }
            self.labelDetailsRefreshedAt[accountID] = Date()
            self.labelDetailsTask = nil
        }
    }

    @MainActor
    private func applyLabelDetails(_ details: GmailLabel, accountID: Account.ID) {
        guard var cached = labelCache[accountID],
              let index = cached.firstIndex(where: { $0.id == details.id })
        else { return }
        cached[index] = details
        labelCache[accountID] = cached
        if visibleAccountID == accountID {
            userLabels = cached
        }
    }

    private func labelOrderKey(accountID: Account.ID) -> String {
        "zen.label-order.\(accountID)"
    }

    private func orderedLabels(_ labels: [GmailLabel], accountID: Account.ID) -> [GmailLabel] {
        let stored = preferences.stringArray(forKey: labelOrderKey(accountID: accountID)) ?? []
        let rank = Dictionary(uniqueKeysWithValues: stored.enumerated().map { ($1, $0) })
        return labels.enumerated().sorted { lhs, rhs in
            let lhsRank = rank[lhs.element.id] ?? (stored.count + lhs.offset)
            let rhsRank = rank[rhs.element.id] ?? (stored.count + rhs.offset)
            return lhsRank < rhsRank
        }.map(\.element)
    }

    private func persistLabelOrder(_ labels: [GmailLabel], accountID: Account.ID) {
        preferences.set(labels.map(\.id), forKey: labelOrderKey(accountID: accountID))
    }

    /// Publishes a bounded projection while preserving selection and document state.
    ///
    /// - Parameter loaded: Current newest-to-oldest thread window.
    private func applyThreads(_ loaded: [MailThread]) {
        let previous = selectedThreadID
        threads = loaded
        if openedThreadID != nil, openedMessages.isEmpty {
            // Until message bodies arrive, the reading document uses the row's
            // fallback HTML. Refresh its cache identity with that projection.
            openedDocumentRevision &+= 1
        }
        // Preserve the current selection across reloads (e.g. background sync);
        // fall back to the first thread when it's gone or there was none.
        if let previous, loaded.contains(where: { $0.id == previous }) {
            selectedThreadID = previous
        } else {
            selectedThreadID = loaded.first?.id
        }
        // A notification/search hit can initially live outside the cached list.
        // Promote it once the authoritative mailbox refresh includes it; only
        // genuinely external documents are exempt from missing-row closure.
        if let openedThreadID {
            if loaded.contains(where: { $0.id == openedThreadID }) {
                openedExternalThread = nil
            } else if openedExternalThread == nil {
                // A sync can remove the document currently being read (for
                // example after the same Gmail action completes elsewhere).
                closeThread()
            }
        }
    }

    /// Notifies the app badge only when the exact Inbox unread total changed.
    private func publishUnreadInboxCountIfChanged() {
        let currentCount = unreadInboxCount
        guard currentCount != lastPublishedUnreadInboxCount else { return }
        lastPublishedUnreadInboxCount = currentCount
        onUnreadInboxCountChanged?(currentCount)
    }

    /// Reapplies optimistic removals and insertions to a freshly fetched page.
    ///
    /// - Parameters:
    ///   - rawThreads: Authoritative local-engine page.
    ///   - mailbox: System mailbox represented by that page.
    /// - Returns: Page adjusted for operations that have not settled yet.
    private func visibleThreads(_ rawThreads: [MailThread], in mailbox: Mailbox) -> [MailThread] {
        let key = mailbox.id
        var visible = rawThreads
        if let pending = pendingRemovedThreadIDs[key], !pending.isEmpty {
            let rawIDs = Set(rawThreads.map(\.id))
            let stillPending = pending.intersection(rawIDs)
            pendingRemovedThreadIDs[key] = stillPending.isEmpty ? nil : stillPending
            if !stillPending.isEmpty {
                visible.removeAll { stillPending.contains($0.id) }
            }
        }
        if let inserted = pendingInsertedThreads[key], !inserted.isEmpty {
            var rowsByID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
            rowsByID.merge(inserted) { _, optimistic in optimistic }
            visible = Self.sortedMailboxThreads(Array(rowsByID.values))
        }
        return visible
    }

    /// Sorts rows by descending timestamp and ascending immutable ID.
    ///
    /// - Parameter threads: Rows from one or more mailbox pages.
    /// - Returns: Canonically ordered rows for stable keyset boundaries.
    private static func sortedMailboxThreads(_ threads: [MailThread]) -> [MailThread] {
        threads.sorted { lhs, rhs in
            let lhsDate = lhs.date ?? .distantPast
            let rhsDate = rhs.date ?? .distantPast
            return lhsDate == rhsDate ? lhs.id < rhs.id : lhsDate > rhsDate
        }
    }

    /// Reload only for events that change visible mail data, so the UI
    /// doesn't churn on every sync tick.
    func shouldReload(for event: EngineEvent) -> Bool {
        switch event.kind {
        case .syncCompleted: (event.newCount ?? 0) > 0
        case .emailUpdated, .emailUnsnoozed: true
        case .actionRejected: true
        case .syncStart, .syncProgress, .syncError, .newMail, .reauthRequired,
             .draftDurabilityDegraded, .draftDurabilityRecovered: false
        }
    }

    private func dropOptimisticOverlay(for threadID: MailThread.ID) {
        for key in Array(pendingRemovedThreadIDs.keys) {
            pendingRemovedThreadIDs[key]?.remove(threadID)
        }
        for key in Array(pendingInsertedThreads.keys) {
            pendingInsertedThreads[key]?[threadID] = nil
        }
        pendingRemovedThreadIDs = pendingRemovedThreadIDs.filter { !$0.value.isEmpty }
        pendingInsertedThreads = pendingInsertedThreads.filter { !$0.value.isEmpty }
    }

    private func showActionRejectionNotice(for kind: NativeActionKind?) {
        showNotice(Self.rejectionNotice(for: kind))
    }

    private func showNotice(_ text: String) {
        mailboxActionRejectionNotice = text
        actionRejectionNoticeTask?.cancel()
        let duration = actionRejectionNoticeDuration
        actionRejectionNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, duration) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.mailboxActionRejectionNotice = nil
        }
    }

    /// Names the refused action so the user knows which change did not stick.
    static func rejectionNotice(for kind: NativeActionKind?) -> String {
        switch kind {
        case .archive: "Archive not saved"
        case .snooze, .unsnooze: "Snooze not saved"
        case .markRead, .markUnread: "Read state not saved"
        case .trash, .untrash: "Trash not saved"
        case .markSpam, .unmarkSpam: "Spam change not saved"
        case .star, .unstar: "Star not saved"
        case .applyLabel, .removeLabel: "Label not saved"
        case .send: "Send unconfirmed. Check Sent and Drafts."
        case nil: "Change not saved"
        }
    }

    @MainActor
    func handleEngineEvent(_ event: EngineEvent) {
        if let accountID = event.accountID {
            switch event.kind {
            case .draftDurabilityDegraded:
                draftDurabilityDegradedAccountIDs.insert(accountID)
            case .draftDurabilityRecovered:
                draftDurabilityDegradedAccountIDs.remove(accountID)
            default:
                break
            }
            draftDurabilityDegraded = visibleAccountID.map {
                draftDurabilityDegradedAccountIDs.contains($0)
            } ?? false
        }
        guard !isTutorialMode else { return }
        if event.kind == .actionRejected {
            if event.rejectedActionKind == .send, let actionID = event.sourceActionID {
                pendingSends.removeAll { $0.accountID == event.accountID && $0.actionID == actionID }
            }
            // A refused change in any account deserves a reason, not only the visible one.
            showActionRejectionNotice(for: event.rejectedActionKind)
        }
        if event.kind == .emailUpdated,
           let sourceActionID = event.sourceActionID,
           let pendingIndex = pendingSends.firstIndex(where: {
               $0.actionID == sourceActionID
                   && (event.accountID == nil || $0.accountID == event.accountID)
           }) {
            let pending = pendingSends[pendingIndex]
            if pending.accountID == visibleAccountID,
               pending.email.threadID == openedThreadID {
                var awaitingConfirmation = pending
                awaitingConfirmation.phase = .awaitingConfirmation
                pendingSends[pendingIndex] = awaitingConfirmation
            } else {
                pendingSends.remove(at: pendingIndex)
            }
        }
        // The engine observer fans events from every signed-in account into a
        // single store. Only the visible account may alter this projection.
        if let visibleAccountID,
           let eventAccountID = event.accountID,
           eventAccountID != visibleAccountID {
            return
        }
        if event.kind == .emailUpdated, event.isFullSync, event.threadID == nil {
            guard mailbox == .inbox, selectedUserLabelID == nil, threads.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.visibleAccountID == event.accountID,
                      self.mailbox == .inbox, self.selectedUserLabelID == nil,
                      self.threads.isEmpty else { return }
                await self.load(force: true, localOnly: true)
            }
            return
        }
        switch event.kind {
        case .syncStart:
            if online {
                syncStatus = .syncing
                syncProgressText = nil
            }
        case .syncProgress:
            guard let completed = event.completedCount,
                  let total = event.totalCount,
                  completed >= 0,
                  total > 0,
                  completed <= total
            else { break }
            if online {
                syncStatus = .syncing
                syncProgressText = "Syncing \(completed)/\(total)"
            }
        case .syncCompleted:
            if online { syncStatus = .idle }
            syncProgressText = nil
        case .actionRejected:
            // The persisted row is already rolled back; drop the in-memory overlay so the
            // reconcile below can show it.
            if event.rejectedActionKind != .send, let threadID = event.threadID {
                dropOptimisticOverlay(for: threadID)
            }
        case .syncError:
            if online { syncStatus = .syncError("Sync failed") }
            syncProgressText = nil
        case .newMail, .emailUpdated, .emailUnsnoozed, .reauthRequired,
             .draftDurabilityDegraded, .draftDurabilityRecovered:
            break
        }
        let reloadsMailbox = shouldReload(for: event)
        guard reloadsMailbox else { return }
        let canReconcileDirtyThreads: Bool
        switch event.kind {
        case .emailUpdated, .actionRejected:
            if let threadID = event.threadID {
                pendingEventThreadIDs.insert(threadID)
                canReconcileDirtyThreads = true
            } else {
                canReconcileDirtyThreads = false
            }
        case .syncCompleted:
            canReconcileDirtyThreads = !pendingEventThreadIDs.isEmpty
        case .emailUnsnoozed:
            // Snoozed membership is persisted separately from Gmail labels and
            // isn't represented in MailThread, so this transition needs the
            // authoritative mailbox predicates.
            canReconcileDirtyThreads = false
        case .syncStart, .syncProgress, .syncError, .newMail, .reauthRequired,
             .draftDurabilityDegraded, .draftDurabilityRecovered:
            canReconcileDirtyThreads = false
        }
        if event.kind == .emailUpdated,
           let threadID = event.threadID {
            if threadID == openedThreadID {
                // A forced refresh bypasses this cache, but keeps it as the
                // last known document if the local/remote read is transiently
                // unavailable.
                loadMessages(for: threadID, force: true)
            } else {
                removeCachedMessages(for: threadID)
            }
        }
        scheduleDebouncedReload(requiresFullPage: !canReconcileDirtyThreads)
    }

    /// Cancel-and-reschedule: an event arriving while a reload is pending
    /// just pushes the trigger back, so a burst of events collapses into one
    /// `load(force:)` after `reloadDebounce` of quiet.
    @MainActor
    private func scheduleDebouncedReload(requiresFullPage: Bool = true) {
        eventReloadRequiresFullPage = eventReloadRequiresFullPage || requiresFullPage
        reloadTask?.cancel()
        let debounce = reloadDebounce
        reloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, debounce) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            let dirtyThreadIDs = self.pendingEventThreadIDs
            let requiresFullPage = self.eventReloadRequiresFullPage
                || dirtyThreadIDs.isEmpty
                || dirtyThreadIDs.count > Self.threadPageSize * 2
            self.pendingEventThreadIDs.removeAll()
            self.eventReloadRequiresFullPage = false

            if !requiresFullPage,
               await self.reconcileDirtyThreads(dirtyThreadIDs) {
                await self.refreshUnreadInboxCount()
                return
            }
            if self.mailbox != .inbox || self.selectedUserLabelID != nil {
                await self.refreshUnreadInboxCount()
            }
            await self.load(force: true)
        }
    }

    /// Applies one account-scoped projection delta to every warm bounded window.
    /// Returns false when the engine cannot provide a trustworthy batch so the
    /// caller can fall back to the existing full-page refresh.
    @MainActor
    private func reconcileDirtyThreads(_ threadIDs: Set<MailThread.ID>) async -> Bool {
        guard let accountID = visibleAccountID else { return false }
        let generation = cacheGeneration
        let rows: [MailThread]
        do {
            rows = try await engine.threads(ids: threadIDs.sorted(), accountID: accountID)
        } catch {
            return false
        }
        guard visibleAccountID == accountID, cacheGeneration == generation else { return true }

        let rowsByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        for threadID in threadIDs {
            applyDirtyThreadProjection(rowsByID[threadID], threadID: threadID)
        }
        if let current = threadCache[currentThreadCacheKey] {
            applyThreads(current)
        }
        return true
    }

    /// Replaces, inserts, or removes one thread without publishing unchanged rows.
    @MainActor
    private func applyDirtyThreadProjection(
        _ projection: MailThread?,
        threadID: MailThread.ID
    ) {
        for key in Array(threadCache.keys) {
            guard var cached = threadCache[key] else { continue }
            let previousIndex = cached.firstIndex(where: { $0.id == threadID })
            let pendingInsertion = pendingInsertedThreads[key]?[threadID]
            let candidate = pendingInsertion ?? projection
            let isPendingRemoval = pendingRemovedThreadIDs[key]?.contains(threadID) == true
            let belongs = candidate.map {
                !isPendingRemoval && thread($0, belongsInCacheKey: key, wasPresent: previousIndex != nil)
            } ?? false

            if let previousIndex {
                if belongs, let candidate {
                    guard cached[previousIndex] != candidate else { continue }
                    cached[previousIndex] = candidate
                    cached = Self.sortedMailboxThreads(cached)
                } else {
                    cached.remove(at: previousIndex)
                }
            } else if belongs,
                      let candidate,
                      threadWindowStates[key]?.hasNewer != true {
                let previousCount = cached.count
                cached.append(candidate)
                cached = Self.sortedMailboxThreads(cached)
                if threadWindowStates[key]?.hasOlder == true,
                   cached.count > previousCount {
                    cached.removeLast(cached.count - previousCount)
                } else if cached.count > Self.threadWindowLimit {
                    cached.removeLast(cached.count - Self.threadWindowLimit)
                }
            } else {
                continue
            }
            threadCache[key] = cached
        }
    }

    /// Determines membership using projection fields. Snooze state lives in a
    /// separate entity, so a dirty row can only stay in an already-warm Snoozed
    /// window; explicit unsnooze events take the full-refresh path above.
    private func thread(_ thread: MailThread, belongsInCacheKey key: String, wasPresent: Bool) -> Bool {
        if key.hasPrefix("label:") {
            return thread.labelIDs.contains(String(key.dropFirst("label:".count)))
        }
        guard let mailbox = Mailbox(rawValue: key) else { return wasPresent }
        let labels = Set(thread.labelIDs)
        // Preview/test engines may omit raw Gmail labels from an otherwise
        // valid existing projection. They can update a warm row but cannot
        // prove membership for a newly inserted one.
        if labels.isEmpty { return wasPresent }
        return switch mailbox {
        case .inbox:
            labels.contains("INBOX") && !labels.contains("SPAM") && !labels.contains("TRASH")
        case .snoozed:
            wasPresent
        case .sent:
            labels.contains("SENT")
        case .starred:
            thread.isStarred || labels.contains("STARRED")
        case .allMail:
            !labels.contains("SPAM")
                && !labels.contains("TRASH")
        case .drafts:
            labels.contains("DRAFT")
        case .spam:
            labels.contains("SPAM")
        case .trash:
            labels.contains("TRASH")
        }
    }

    @MainActor
    func handleNetworkPath(_ path: NetworkPathState) {
        networkPath = path
        handleReachability(isOnline: path.isOnline)
    }

    @MainActor
    func handleReachability(isOnline: Bool) {
        networkPath = NetworkPathState(
            isOnline: isOnline,
            isExpensive: networkPath.isExpensive,
            isConstrained: networkPath.isConstrained
        )
        guard online != isOnline else { return }
        online = isOnline
        syncStatus = isOnline ? .idle : .offline
        Task { [engine] in await engine.updateMailConnectivity(online: isOnline, sleeping: nil) }
        if isOnline {
            queuedActionCount = 0
        } else {
            Task { @MainActor in await refreshQueuedActionCount() }
        }
    }

    @MainActor
    func refreshQueuedActionCount() async {
        guard syncStatus == .offline, let accountID = visibleAccountID else {
            queuedActionCount = 0
            return
        }
        do {
            let count = try await engine.pendingActionCount(accountID: accountID)
            guard syncStatus == .offline, visibleAccountID == accountID else { return }
            queuedActionCount = max(0, count)
        } catch {
            ZenLog.sync.error(
                "offline queue count failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }

    func select(_ thread: MailThread) {
        navigationRevision &+= 1
        selectedThreadID = thread.id
        hideReplyCard()
    }

    @MainActor
    func open(_ thread: MailThread) {
        ZenSignposts.openDocument()
        navigationRevision &+= 1
        presentOpenedThread(thread, updateSelection: true)
        if !isTutorialMode, let accountID = visibleAccountID, projectedThread(id: thread.id)?.isUnread == true {
            pendingRead = ThreadMutationKey(accountID: accountID, threadID: thread.id)
        }
    }

    /// A selection, a loading placeholder and a navigation timeout do not
    /// prove that the user saw mail. Consume at most once per explicit open.
    @MainActor
    func presentedMessage(accountID: String?, threadID: String, revision: UInt64) {
        guard let accountID, visibleAccountID == accountID, openedThreadID == threadID,
              revision == openedDocumentRevision,
              pendingRead == ThreadMutationKey(accountID: accountID, threadID: threadID),
              openedMessages.contains(where: {
                  !$0.isDraft && (!$0.bodyHTML.isEmpty || $0.bodyText?.isEmpty == false)
              }),
              projectedThread(id: threadID)?.isUnread == true else { return }
        pendingRead = nil
        markThreadRead(id: threadID)
    }

    func retryOpenedMessage() {
        guard let id = openedThreadID, openedLoadFailed else { return }
        openedLoadFailed = false
        loadMessages(for: id, force: true)
    }

    /// Keep every opened-thread transition on one path. The reading pane renders
    /// `openedMessages`, not the row projection, so changing only an id can pair
    /// the next subject with the previous thread's body and attachments.
    private func presentOpenedThread(_ thread: MailThread, updateSelection: Bool) {
        if updateSelection {
            selectedThreadID = thread.id
        }
        openedThreadID = thread.id
        // Threads outside the loaded list (remote search hits) are retained so
        // the reading pane can still resolve them by id.
        openedExternalThread = threads.contains { $0.id == thread.id } ? nil : thread
        hideReplyCard()
        if isTutorialMode {
            openedThreadLoadToken &+= 1
            openedMessages = tutorialMessages[thread.id] ?? []
            openedAttachments = [:]
            return
        }
        if let cached = cachedMessages(for: thread.id) {
            openedMessages = cached
            openedAttachments = Dictionary(uniqueKeysWithValues: cached.compactMap { message in
                // Match the sparse map produced by the asynchronous loader.
                // An empty entry would invalidate a freshly reopened document.
                guard let items = messageAttachmentCache[message.id], !items.isEmpty else { return nil }
                return (message.id, items)
            })
        } else {
            openedMessages = []
            openedAttachments = [:]
        }
        loadMessages(for: thread.id)
    }

    /// Resolves a notification target through the explicit account-scoped
    /// engine read before presenting it. Stale/cross-account callbacks cannot
    /// synthesize a thread from untrusted notification payload fields.
    @MainActor
    func openNotificationThread(accountID: Account.ID, threadID: MailThread.ID) async -> Bool {
        // A system notification must not replace the isolated tutorial
        // mailbox or close its active editor/overlay mid-step.
        guard !isTutorialMode else { return false }
        notificationOpenToken &+= 1
        let requestToken = notificationOpenToken
        let startingNavigationRevision = navigationRevision
        guard visibleAccountID == accountID else { return false }
        guard let thread = try? await engine.thread(id: threadID, accountID: accountID) else {
            return false
        }
        guard notificationOpenToken == requestToken,
              navigationRevision == startingNavigationRevision,
              visibleAccountID == accountID else { return false }
        draftOpenToken &+= 1
        selectedUserLabelID = nil
        mailbox = .inbox
        if let cachedInbox = threadCache[Mailbox.inbox.id] {
            applyThreads(cachedInbox)
        } else {
            threads = []
            selectedThreadID = nil
        }
        open(thread)
        Task { @MainActor in
            // Cached inbox projections often predate the notification. Force
            // the authoritative refresh so the external target is promoted
            // into normal list navigation as soon as persistence catches up.
            await self.load(force: true)
            await self.prefetchMessages(for: self.threads)
        }
        return true
    }

    /// Attachments of the opened thread's messages, keyed by message id.
    private var openedAttachments: [String: [MessageAttachment]] = [:] {
        didSet {
            guard openedAttachments != oldValue else { return }
            openedDocumentRevision &+= 1
        }
    }

    /// Safe resource handles for CID images in the opened thread. WebKit asks
    /// for their bytes only if the corresponding message frame is expanded.
    var openedInlineImageResources: [String: [String: EmailInlineImageResource]] {
        guard let accountID = visibleAccountID else { return [:] }
        return inlineImageResources(for: openedMessages, accountID: accountID)
    }

    func attachments(forMessage messageID: String) -> [MessageAttachment] {
        openedAttachments[messageID] ?? []
    }

    /// Downloadable attachments in message order. Inline MIME parts are
    /// already rendered inside their message body and must not be duplicated
    /// as cards below a long conversation.
    var openedThreadAttachments: [MessageAttachment] {
        openedMessages
            .flatMap { openedAttachments[$0.id] ?? [] }
            .filter { !$0.inline }
    }

    /// Download to the local cache and return the path (caller opens it).
    func openAttachment(_ attachment: MessageAttachment) async throws -> String {
        guard let accountID = visibleAccountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        let path = try await engine.downloadAttachment(
            messageID: attachment.messageID,
            attachmentID: attachment.id,
            filename: attachment.filename,
            accountID: accountID
        )
        await refreshOpenedAttachmentMetadata(
            messageID: attachment.messageID,
            accountID: accountID
        )
        return path
    }

    /// Copy the attachment into ~/Downloads and return the destination path.
    func saveAttachmentToDownloads(_ attachment: MessageAttachment) async throws -> String {
        guard let accountID = visibleAccountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        let path = try await engine.saveAttachmentToDownloads(
            messageID: attachment.messageID,
            attachmentID: attachment.id,
            filename: attachment.filename,
            accountID: accountID
        )
        await refreshOpenedAttachmentMetadata(
            messageID: attachment.messageID,
            accountID: accountID
        )
        return path
    }

    /// Attachment repair can replace a stale Gmail attachment ID while the
    /// reading pane still holds the old immutable value. Refresh that one
    /// message after a successful open/save so the next click uses the repaired
    /// ID immediately instead of waiting for a mailbox sync or thread reopen.
    private func refreshOpenedAttachmentMetadata(messageID: String, accountID: String) async {
        guard visibleAccountID == accountID,
              openedMessages.contains(where: { $0.id == messageID }) else { return }
        guard let refreshed = try? await engine.attachments(
            messageID: messageID,
            accountID: accountID
        ) else { return }
        guard visibleAccountID == accountID,
              openedMessages.contains(where: { $0.id == messageID }) else { return }
        messageAttachmentCache[messageID] = refreshed
        openedAttachments[messageID] = refreshed
    }

    /// Fetch the opened thread's real message bodies from the backend, then
    /// each message's attachments for the reading pane's attachment bar.
    private func loadMessages(for threadID: String, force: Bool = false) {
        openedThreadLoadToken &+= 1
        let account = visibleAccountID
        let loadToken = openedThreadLoadToken
        let cached = force ? nil : cachedMessages(for: threadID)
        let pendingConfirmationIDs: Set<UUID> = Set(pendingSends.compactMap { pending in
            guard pending.phase == .awaitingConfirmation,
                  pending.accountID == visibleAccountID,
                  pending.email.threadID == threadID
            else { return nil }
            return pending.id
        })
        Task { @MainActor in
            await self.waitForEngineAccount()
            guard visibleAccountID == account, openedThreadLoadToken == loadToken,
                  openedThreadID == threadID else { return }
            let payload: ReadingPanePayload
            if let cached,
               cached.allSatisfy({ messageAttachmentCache[$0.id] != nil }) {
                payload = ReadingPanePayload(
                    snapshot: ReadingPaneSnapshot(
                        messages: cached,
                        attachmentsByMessageID: Dictionary(uniqueKeysWithValues: cached.map {
                            ($0.id, messageAttachmentCache[$0.id] ?? [])
                        }),
                        requiresContentRefresh: staleMessageCacheThreadIDs.contains(threadID)
                    ),
                    retainedCost: messageCacheCosts[threadID] ?? 0
                )
            } else {
                do {
                    ZenSignposts.openPersistenceStarted()
                    if force {
                        let snapshot = try await engine.readingPane(threadID: threadID)
                        payload = await Task.detached(priority: .utility) {
                            ReadingPanePayload(
                                snapshot: snapshot,
                                retainedCost: RetainedByteCost.readingPane(snapshot)
                            )
                        }.value
                    } else {
                        payload = try await readingPane(for: threadID, intent: .demand)
                    }
                    ZenSignposts.openPersistenceCompleted()
                } catch {
                    ZenSignposts.openPersistenceCompleted()
                    // Keep both the cached document and the currently rendered
                    // frames. An error is not an authoritative empty thread.
                    if visibleAccountID == account, openedThreadID == threadID, openedThreadLoadToken == loadToken {
                        openedLoadFailed = true
                    }
                    return
                }
            }
            let snapshot = payload.snapshot
            let fetched = snapshot.messages
            // Drop the result if the user has since opened a different thread.
            guard visibleAccountID == account, openedThreadID == threadID,
                  openedThreadLoadToken == loadToken else { return }
            openedLoadFailed = fetched.isEmpty && !snapshot.requiresContentRefresh
            storeCachedMessages(
                fetched,
                retainedCost: payload.retainedCost,
                requiresRefresh: snapshot.requiresContentRefresh,
                for: threadID
            )
            if openedMessages != fetched {
                openedMessages = fetched
            }
            if let accountID = visibleAccountID {
                rehydrateCollapsedReplyDraft(
                    threadID: threadID,
                    accountID: accountID,
                    messages: fetched,
                    loadToken: loadToken
                )
            }
            var attachmentsByMessageID: [String: [MessageAttachment]] = [:]
            for message in fetched {
                let items = snapshot.attachmentsByMessageID[message.id] ?? []
                guard openedThreadID == threadID,
                      openedThreadLoadToken == loadToken else { return }
                messageAttachmentCache[message.id] = items
                if !items.isEmpty {
                    attachmentsByMessageID[message.id] = items
                }
            }
            guard openedThreadID == threadID,
                  openedThreadLoadToken == loadToken else { return }
            openedAttachments = attachmentsByMessageID
            if !pendingConfirmationIDs.isEmpty {
                pendingSends.removeAll { pendingConfirmationIDs.contains($0.id) }
            }
            if snapshot.requiresContentRefresh, !force {
                loadMessages(for: threadID, force: true)
            }
        }
    }

    /// The reading pane never waits on draft lookup. Once the cached message
    /// document is visible, this one existing engine query restores the newest
    /// durable continuation without an N-per-message scan.
    private func rehydrateCollapsedReplyDraft(
        threadID: MailThread.ID,
        accountID: Account.ID,
        messages: [MailMessage],
        loadToken: UInt64
    ) {
        guard collapsedReplyDrafts(threadID: threadID).isEmpty else { return }
        Task { @MainActor in
            guard let draft = try? await engine.draft(
                threadID: threadID,
                accountID: accountID
            ),
                  openedThreadID == threadID,
                  openedThreadLoadToken == loadToken,
                  visibleAccountID == accountID,
                  collapsedReplyDrafts(threadID: threadID).isEmpty
            else { return }
            retainPersistedCollapsedReplyDraft(
                draft,
                accountID: accountID,
                messages: messages
            )
        }
    }

    private func inlineImageResources(
        for messages: [MailMessage],
        accountID: Account.ID
    ) -> [String: [String: EmailInlineImageResource]] {
        Dictionary(uniqueKeysWithValues: messages.compactMap { message in
            var resources: [String: EmailInlineImageResource] = [:]
            for attachment in messageAttachmentCache[message.id] ?? [] {
                guard let contentID = attachment.contentID,
                      let resource = EmailInlineImageResource(
                          accountID: accountID,
                          attachment: attachment
                      )
                else { continue }
                resources[contentID] = resource
            }
            return resources.isEmpty ? nil : (message.id, resources)
        })
    }

    @MainActor
    func openSelectedThread() {
        guard let selectedThread else { return }
        open(selectedThread)
    }

    func closeThread() {
        navigationRevision &+= 1
        clearOpenedThread()
    }

    private func clearOpenedThread() {
        openedThreadLoadToken &+= 1
        openedThreadID = nil
        openedExternalThread = nil
        openedMessages = []
        openedAttachments = [:]
        hideReplyCard()
    }

    /// Reading-pane navigation must advance the opened document as well as the
    /// hidden list selection. Otherwise J/K changes the row id while WebKit keeps
    /// showing the previous email indefinitely.
    @MainActor
    func openNextThread(in candidates: [MailThread]? = nil) {
        guard let thread = adjacentThread(offset: 1, in: candidates) else { return }
        open(thread)
        selectionScrollTargetID = thread.id
    }

    @MainActor
    func openPreviousThread(in candidates: [MailThread]? = nil) {
        guard let thread = adjacentThread(offset: -1, in: candidates) else { return }
        open(thread)
        selectionScrollTargetID = thread.id
    }

    private func adjacentThread(offset: Int, in candidates: [MailThread]?) -> MailThread? {
        let projection = candidates ?? threads
        guard !projection.isEmpty else { return nil }
        guard let anchorID = openedThreadID ?? selectedThreadID,
              let index = projection.firstIndex(where: { $0.id == anchorID })
        else {
            // Search and notification results can be opened without belonging
            // to the active inbox category. The first J/K press should return
            // to that visible projection instead of becoming a dead key.
            return offset > 0 ? projection.first : projection.last
        }
        guard projection.indices.contains(index + offset) else { return nil }
        return projection[index + offset]
    }

    func selectNext(in candidates: [MailThread]? = nil) {
        let projection = candidates ?? threads
        guard let selectedThreadID,
              let index = projection.firstIndex(where: { $0.id == selectedThreadID }),
              projection.indices.contains(index + 1)
        else { return }
        navigationRevision &+= 1
        self.selectedThreadID = projection[index + 1].id
        selectionScrollTargetID = self.selectedThreadID
    }

    func selectPrevious(in candidates: [MailThread]? = nil) {
        let projection = candidates ?? threads
        guard let selectedThreadID,
              let index = projection.firstIndex(where: { $0.id == selectedThreadID }),
              index > 0
        else { return }
        navigationRevision &+= 1
        self.selectedThreadID = projection[index - 1].id
        selectionScrollTargetID = self.selectedThreadID
    }

    /// Keeps keyboard focus inside the exact list projection the user can see
    /// (not a hidden inbox category behind it).
    func reconcileSelection(among candidates: [MailThread]) {
        guard selectedThreadID.map({ id in candidates.contains { $0.id == id } }) != true else { return }
        navigationRevision &+= 1
        selectedThreadID = candidates.first?.id
    }

    @discardableResult
    @MainActor
    func archiveSelected() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            tutorialRemoveSelected(moveToSnoozed: false)
            if currentTutorialStep.id == .archive { advanceTutorialStep() }
            return Task { .localFailure(.unexpectedOutput) }
        }
        guard allowsInboxTriage else { return Task { .localFailure(.unexpectedOutput) } }
        guard let selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return archiveThread(id: selectedThreadID)
    }

    @discardableResult
    @MainActor
    func archiveThread(
        id threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            selectedThreadID = threadID
            return archiveSelected()
        }
        guard allowsInboxTriage else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let requestID = uuid()
        guard let removal = optimisticRemoval(of: threadID) else {
            return Task { .localFailure(.emptyResource) }
        }
        // The row leaves synchronously. A real executor rejection restores the
        // tombstone so future reloads cannot hide valid mail for the session.
        return Task { @MainActor in
            let envelope = await self.execute(
                id: "archiveThread",
                input: ThreadOperationInput(schemaVersion: 1, threadID: threadID),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            if case .success = result { return result }
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    func selectBulkRange(
        through threadID: MailThread.ID,
        orderedThreadIDs: [MailThread.ID]
    ) {
        guard allowsInboxTriage,
              let destinationIndex = orderedThreadIDs.firstIndex(of: threadID),
              threads.contains(where: { $0.id == threadID })
        else { return }
        guard let anchorID = bulkSelectionAnchorID,
              let anchorIndex = orderedThreadIDs.firstIndex(of: anchorID)
        else {
            bulkSelectionAnchorID = threadID
            bulkSelectedThreadIDs = [threadID]
            return
        }
        let bounds = min(anchorIndex, destinationIndex)...max(anchorIndex, destinationIndex)
        bulkSelectedThreadIDs = Set(orderedThreadIDs[bounds])
    }

    func setBulkSelection(_ ids: Set<MailThread.ID>, anchor: MailThread.ID?) {
        guard allowsInboxTriage else { return }
        bulkSelectedThreadIDs = ids
        bulkSelectionAnchorID = anchor
    }

    func clearBulkSelection() {
        bulkSelectedThreadIDs.removeAll()
        bulkSelectionAnchorID = nil
    }

    func reconcileBulkSelection(among threadIDs: [MailThread.ID]) {
        bulkSelectedThreadIDs.formIntersection(threadIDs)
        if let bulkSelectionAnchorID,
           !threadIDs.contains(bulkSelectionAnchorID) {
            self.bulkSelectionAnchorID = bulkSelectedThreadIDs.first
        }
    }

    @MainActor
    func archiveBulkSelection() {
        guard allowsInboxTriage,
              visibleAccountID != nil
        else { return }
        let orderedIDs = threads.map(\.id).filter(bulkSelectedThreadIDs.contains)
        guard !orderedIDs.isEmpty else {
            clearBulkSelection()
            return
        }
        clearBulkSelection()
        for threadID in orderedIDs {
            _ = archiveThread(id: threadID)
        }
    }

    @discardableResult
    @MainActor
    func trashSelected() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard mailbox != .trash else { return Task { .localFailure(.unexpectedOutput) } }
        guard let threadID = selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return trashThread(id: threadID)
    }

    @discardableResult
    @MainActor
    func trashThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "trashThread", threadID: id)
    }

    @discardableResult
    @MainActor
    func untrashThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "untrashThread", threadID: id)
    }

    @discardableResult
    @MainActor
    func markSpamSelected() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard mailbox != .spam, mailbox != .trash else {
            return Task { .localFailure(.unexpectedOutput) }
        }
        guard let threadID = selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return markSpamThread(id: threadID)
    }

    @discardableResult
    @MainActor
    func markSpamThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "markSpam", threadID: id)
    }

    @discardableResult
    @MainActor
    func unmarkSpamThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "unmarkSpam", threadID: id)
    }

    @MainActor
    private func performMailboxRemoval(
        operationID: String,
        threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty,
              let removal = optimisticRemoval(of: threadID)
        else { return Task { .localFailure(.emptyResource) } }
        let relocation = beginOptimisticRelocation(
            operationID: operationID,
            thread: removal.thread
        )
        let requestID = uuid()
        return Task { @MainActor in
            let envelope = await self.execute(
                id: operationID,
                input: ThreadOperationInput(schemaVersion: 1, threadID: threadID),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            if case .success = result {
                await self.settleOptimisticRelocation(
                    relocation,
                    accountID: accountID,
                    succeeded: true
                )
                return result
            }
            await self.settleOptimisticRelocation(
                relocation,
                accountID: accountID,
                succeeded: false
            )
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    @MainActor
    private func beginOptimisticRelocation(
        operationID: String,
        thread: MailThread
    ) -> OptimisticThreadRelocation? {
        var relocated = thread
        var labels = Set(thread.labelIDs)
        let destination: Mailbox
        switch operationID {
        case "trashThread":
            labels.remove("INBOX")
            labels.remove("SPAM")
            labels.insert("TRASH")
            destination = .trash
        case "untrashThread":
            labels.remove("TRASH")
            labels.remove("SPAM")
            labels.insert("INBOX")
            destination = .inbox
        case "markSpam":
            labels.remove("INBOX")
            labels.remove("TRASH")
            labels.insert("SPAM")
            destination = .spam
        case "unmarkSpam":
            labels.remove("SPAM")
            labels.remove("TRASH")
            labels.insert("INBOX")
            destination = .inbox
        case "snoozeThread":
            destination = .snoozed
        default:
            return nil
        }
        relocated.labelIDs = labels.sorted()
        pendingInsertedThreads[destination.id, default: [:]][relocated.id] = relocated
        if destination == .inbox, relocated.isUnread {
            setUnreadInboxCount(unreadInboxCount + 1)
        }
        if let cached = threadCache[destination.id] {
            threadCache[destination.id] = visibleThreads(cached, in: destination)
        }
        return OptimisticThreadRelocation(destination: destination, thread: relocated)
    }

    @MainActor
    private func settleOptimisticRelocation(
        _ relocation: OptimisticThreadRelocation?,
        accountID: Account.ID,
        succeeded: Bool
    ) async {
        guard let relocation, visibleAccountID == accountID else { return }
        if !succeeded, relocation.destination == .inbox, relocation.thread.isUnread {
            setUnreadInboxCount(unreadInboxCount - 1)
        }
        pendingInsertedThreads[relocation.destination.id]?.removeValue(forKey: relocation.thread.id)
        if pendingInsertedThreads[relocation.destination.id]?.isEmpty == true {
            pendingInsertedThreads[relocation.destination.id] = nil
        }
        // The engine has either committed the optimistic labels locally or
        // rolled them back. Drop the destination snapshot so its next read is
        // authoritative rather than preserving a pre-action warmed cache.
        threadCache[relocation.destination.id] = nil
        threadWindowStates[relocation.destination.id] = nil
        guard selectedUserLabelID == nil, mailbox == relocation.destination else { return }
        await load(force: true)
    }

    @MainActor
    private func optimisticRemoval(of threadID: MailThread.ID) -> OptimisticThreadRemoval? {
        guard let index = threads.firstIndex(where: { $0.id == threadID }) else { return nil }
        let removedThread = threads[index]
        let preRemovalSelection = selectedThreadID
        let preRemovalOpenedThread = openedThreadID
        let preRemovalReplyMode = replyMode
        let preRemovalReplyTargetMessageID = replyTargetMessageID
        let replyWasVisible = isReplyCardVisible
        guard removeThread(threadID) != nil else { return nil }
        return OptimisticThreadRemoval(
            thread: removedThread,
            index: index,
            mailboxID: currentThreadCacheKey,
            selectedThreadID: preRemovalSelection,
            openedThreadID: preRemovalOpenedThread,
            replyMode: preRemovalReplyMode,
            replyTargetMessageID: preRemovalReplyTargetMessageID,
            replyWasVisible: replyWasVisible,
            postRemovalSelectedThreadID: selectedThreadID,
            postRemovalOpenedThreadID: openedThreadID,
            postRemovalNavigationRevision: navigationRevision
        )
    }

    /// Restores a synchronously removed row after an executor rejection.
    ///
    /// - Parameters:
    ///   - removal: Exact row, focus, and document snapshot captured pre-action.
    ///   - accountID: Account that owned the failed operation.
    @MainActor
    private func restoreOptimisticRemoval(
        _ removal: OptimisticThreadRemoval,
        accountID: Account.ID
    ) {
        guard visibleAccountID == accountID else { return }
        pendingRemovedThreadIDs[removal.mailboxID]?.remove(removal.thread.id)
        if pendingRemovedThreadIDs[removal.mailboxID]?.isEmpty == true {
            pendingRemovedThreadIDs[removal.mailboxID] = nil
        }

        // The user may have switched mailboxes while the executor was pending.
        // Repair the owning cache regardless, but never disturb the visible
        // projection or focus unless that exact mailbox is still on screen.
        guard currentThreadCacheKey == removal.mailboxID else {
            guard var cached = threadCache[removal.mailboxID],
                  !cached.contains(where: { $0.id == removal.thread.id }) else { return }
            cached.insert(removal.thread, at: min(removal.index, cached.count))
            threadCache[removal.mailboxID] = cached
            if removal.mailboxID == Mailbox.inbox.id, removal.thread.isUnread {
                setUnreadInboxCount(unreadInboxCount + 1)
            }
            return
        }
        guard !threads.contains(where: { $0.id == removal.thread.id }) else { return }
        threads.insert(removal.thread, at: min(removal.index, threads.count))
        threadCache[removal.mailboxID] = threads
        let navigationIsUnchanged = navigationRevision == removal.postRemovalNavigationRevision
        if navigationIsUnchanged,
           selectedThreadID == removal.postRemovalSelectedThreadID {
            selectedThreadID = removal.selectedThreadID
        }
        if navigationIsUnchanged,
           openedThreadID == removal.postRemovalOpenedThreadID {
            if removal.openedThreadID == removal.thread.id {
                presentOpenedThread(removal.thread, updateSelection: false)
            } else if let openedThreadID = removal.openedThreadID,
                      let thread = threads.first(where: { $0.id == openedThreadID }) {
                presentOpenedThread(thread, updateSelection: false)
            } else {
                closeThread()
            }
            if removal.replyWasVisible, !isReplyCardVisible, replyMode == nil {
                replyMode = removal.replyMode
                replyTargetMessageID = removal.replyTargetMessageID
                isReplyCardVisible = removal.replyMode != nil
            }
        }
        justHitInboxZero = false
        if removal.mailboxID == Mailbox.inbox.id, removal.thread.isUnread {
            setUnreadInboxCount(unreadInboxCount + 1)
        }
    }

    /// Snooze the selected thread until the given wake-up time (epoch seconds).
    /// Same optimistic removal as archive, but the backend call is a snooze —
    /// the thread moves to the Snoozed view and returns when the time expires.
    @discardableResult
    @MainActor
    func snoozeSelected(
        until timestamp: Int64
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            tutorialRemoveSelected(moveToSnoozed: true)
            if currentTutorialStep.id == .snooze { advanceTutorialStep() }
            return Task { .localFailure(.unexpectedOutput) }
        }
        guard let targetID = selectedThreadID else {
            return Task { .localFailure(.emptyResource) }
        }
        return snoozeThread(id: targetID, until: timestamp)
    }

    /// Target the document/row that requested the picker. This avoids applying
    /// a delayed picker result to a newer keyboard selection.
    @discardableResult
    @MainActor
    func snoozeThread(
        id targetID: MailThread.ID,
        until timestamp: Int64
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            selectedThreadID = targetID
            return snoozeSelected(until: timestamp)
        }
        guard let accountID = visibleAccountID, !targetID.isEmpty else {
            return Task { .localFailure(visibleAccountID == nil ? .missingAccount : .emptyResource) }
        }
        let requestID = uuid()
        guard let removal = optimisticRemoval(of: targetID) else {
            return Task { .localFailure(.emptyResource) }
        }
        let relocation = beginOptimisticRelocation(
            operationID: "snoozeThread",
            thread: removal.thread
        )
        return Task { @MainActor in
            let envelope = await self.execute(
                id: "snoozeThread",
                input: SnoozeThreadInput(schemaVersion: 1, threadID: targetID, until: timestamp),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: targetID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            if case .success = result {
                await self.settleOptimisticRelocation(
                    relocation,
                    accountID: accountID,
                    succeeded: true
                )
                return result
            }
            await self.settleOptimisticRelocation(
                relocation,
                accountID: accountID,
                succeeded: false
            )
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    /// Schedule or cancel a no-reply reminder without delaying the current
    /// surface. The projected due date changes synchronously and only the
    /// latest transition may roll itself back.
    @discardableResult
    @MainActor
    func setFollowUpReminder(
        threadID: MailThread.ID,
        dueAt: Int64?
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let previous = projectedFollowUpDueAt(threadID: threadID)
        guard previous.found else { return Task { .localFailure(.emptyResource) } }
        let previousDueAt = previous.dueAt
        let previousIsFollowUp = previous.isFollowUp
        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: threadID)
        let projectedDueAt = dueAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let desired = FollowUpProjection(dueAt: projectedDueAt, isFollowUp: false)
        let appended = Self.appendingMutation(
            to: followUpMutationStates[key],
            currentValue: FollowUpProjection(dueAt: previousDueAt, isFollowUp: previousIsFollowUp),
            desiredValue: desired
        )
        followUpMutationStates[key] = appended.state
        replaceFollowUpState(threadID: threadID, dueAt: projectedDueAt, isFollowUp: false)

        return enqueueSerializedMutation(key: .followUp(key)) { @MainActor in
            let envelope = await self.execute(
                id: "setFollowUpReminder",
                input: SetFollowUpReminderInput(
                    schemaVersion: 1,
                    threadID: threadID,
                    dueAt: dueAt
                ),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            guard self.visibleAccountID == accountID,
                  let resolved = Self.resolvingMutation(
                      self.followUpMutationStates[key],
                      token: appended.token,
                      succeeded: succeeded
                  ) else { return result }
            self.followUpMutationStates[key] = resolved.remaining
            self.replaceFollowUpState(
                threadID: threadID,
                dueAt: resolved.effectiveValue.dueAt,
                isFollowUp: resolved.effectiveValue.isFollowUp
            )
            return result
        }
    }

    @MainActor
    private func projectedFollowUpDueAt(
        threadID: MailThread.ID
    ) -> (found: Bool, dueAt: Date?, isFollowUp: Bool) {
        if let thread = threads.first(where: { $0.id == threadID }) {
            return (true, thread.followUpDueAt, thread.isFollowUp)
        }
        if let thread = openedExternalThread, thread.id == threadID {
            return (true, thread.followUpDueAt, thread.isFollowUp)
        }
        return (false, nil, false)
    }

    @MainActor
    private func replaceFollowUpState(
        threadID: MailThread.ID,
        dueAt: Date?,
        isFollowUp: Bool
    ) {
        for mailboxID in Array(threadCache.keys) {
            guard let index = threadCache[mailboxID]?.firstIndex(where: { $0.id == threadID }) else {
                continue
            }
            threadCache[mailboxID]?[index].followUpDueAt = dueAt
            threadCache[mailboxID]?[index].isFollowUp = isFollowUp
        }
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].followUpDueAt = dueAt
            threads[index].isFollowUp = isFollowUp
            threadCache[currentThreadCacheKey] = threads
        }
        if openedExternalThread?.id == threadID {
            openedExternalThread?.followUpDueAt = dueAt
            openedExternalThread?.isFollowUp = isFollowUp
        }
        if let index = remoteSearchResults?.firstIndex(where: { $0.id == threadID }) {
            remoteSearchResults?[index].followUpDueAt = dueAt
            remoteSearchResults?[index].isFollowUp = isFollowUp
        }
    }

    /// True while an email send is in flight; guards against double dispatch
    /// (⌘↩ mashing, or click + shortcut racing).
    private(set) var isSending = false

    /// Send an email through the backend. Throws on failure so the compose UI
    /// can keep the draft on screen instead of losing it. A send issued while
    /// another is in flight is ignored.
    @discardableResult
    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        if isTutorialMode {
            return await tutorialSend(email)
        }
        guard !isSending else {
            return SentMessageResult(
                gmailMessageID: "",
                threadID: email.threadID ?? "",
                date: Date(),
                senderEmail: "",
                bodyHTML: email.bodyHTML,
                subject: email.subject,
                rfcMessageID: ""
            )
        }
        isSending = true
        defer { isSending = false }
        let result: SentMessageResult
        if let accountID = visibleAccountID {
            result = try await engine.send(email, accountID: accountID)
        } else {
            result = try await engine.send(email)
        }
        if email.draftID != nil {
            removeSentDraftThread(result.threadID)
        }
        return result
    }

    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        if isTutorialMode { return await tutorialSend(email) }
        guard !isSending else { throw OutgoingAttachmentError.unavailable }
        isSending = true
        defer { isSending = false }
        let result = try await engine.send(email, accountID: accountID)
        if email.draftID != nil {
            removeSentDraftThread(result.threadID)
        }
        return result
    }

    /// Persists a send through the shared operation executor. A non-zero undo
    /// window closes compose immediately while the durable queue waits to
    /// dispatch; zero seconds preserves immediate-send behavior.
    @discardableResult
    func sendWithUndo(
        _ email: OutgoingEmail,
        accountID: String,
        delaySeconds: Int
    ) async throws -> PendingSendPresentation? {
        if isTutorialMode {
            _ = await tutorialSend(email)
            return nil
        }
        guard !isSending else { throw OutgoingAttachmentError.unavailable }
        guard email.draftID?.isEmpty == false else { throw SendOperationError.missingDraft }

        let requestID = uuid()
        let createdAt = Date()
        let presentationID = requestID
        pendingSends.append(PendingSendPresentation(
            id: presentationID,
            actionID: nil,
            accountID: accountID,
            createdAt: createdAt,
            executeAfter: createdAt.addingTimeInterval(TimeInterval(max(0, delaySeconds))),
            email: email,
            phase: delaySeconds > 0 ? .scheduling : .dispatching
        ))
        isSending = true
        defer { isSending = false }
        let envelope = await operations.executeDirectUserSend(
            SendMailInput(schemaVersion: 1, email: email, delaySeconds: delaySeconds),
            accountID: accountID,
            requestID: requestID
        )
        guard case .success(_, let output) = envelope.outcome,
              case .send(let actionID, let executeAfterMilliseconds, let isPending) = output
        else {
            pendingSends.removeAll { $0.id == presentationID }
            throw SendOperationError.failed
        }

        let presentation = PendingSendPresentation(
            id: presentationID,
            actionID: actionID,
            accountID: accountID,
            createdAt: createdAt,
            executeAfter: Date(
                timeIntervalSince1970: TimeInterval(executeAfterMilliseconds) / 1_000
            ),
            email: email,
            phase: isPending
                ? (executeAfterMilliseconds > Int64(Date().timeIntervalSince1970 * 1_000) ? .undoable : .dispatching)
                : .awaitingConfirmation
        )
        if let index = pendingSends.firstIndex(where: { $0.id == presentationID }) {
            pendingSends[index] = presentation
        }

        if presentation.phase == .dispatching {
            // A due action can still be running or retrying. It has no undo
            // window and Gmail has not yet acknowledged delivery.
            showNotice("Delivery pending. Check Message → Outbox.")
            return presentation
        }
        guard isPending else {
            guard let threadID = email.threadID, !threadID.isEmpty else {
                pendingSends.removeAll { $0.id == presentationID }
                return nil
            }
            if threadID == openedThreadID, accountID == visibleAccountID {
                loadMessages(for: threadID, force: true)
            } else {
                pendingSends.removeAll { $0.id == presentationID }
            }
            return nil
        }
        return presentation
    }

    @MainActor
    func calendarResponse(for message: MailMessage) -> ICSRSVPResponse? {
        if let response = calendarResponses[message.id] { return response }
        guard let accountEmail = activeAccountEmail,
              let status = message.calendarInvite?.attendees.first(where: {
                  $0.email.caseInsensitiveCompare(accountEmail) == .orderedSame
              })?.participationStatus else { return nil }
        switch status {
        case .accepted: return .accepted
        case .tentative: return .tentative
        case .declined: return .declined
        case .needsAction, .delegated: return nil
        }
    }

    /// Applies the response optimistically, then sends through the exact
    /// account/thread-scoped privileged operation. A failed operation rolls
    /// back only the response started by this call so a later action wins.
    @MainActor
    @discardableResult
    func respondToInvite(
        _ message: MailMessage,
        response: ICSRSVPResponse
    ) -> Task<Bool, Never> {
        guard let accountID = visibleAccountID,
              let messageID = message.gmailMessageID,
              !messageID.isEmpty,
              message.calendarInvite?.method == .request,
              message.calendarInvite?.organizer != nil,
              calendarResponse(for: message) == nil else {
            return Task { false }
        }
        calendarResponses[message.id] = response
        let requestID = uuid()
        return Task { @MainActor [operations] in
            let envelope = await operations.executeDirectUserInviteResponse(
                RespondToInviteInput(
                    schemaVersion: 1,
                    threadID: message.threadID,
                    messageID: messageID,
                    response: response
                ),
                accountID: accountID,
                requestID: requestID
            )
            guard case .success(_, .send) = envelope.outcome else {
                if self.calendarResponses[message.id] == response {
                    self.calendarResponses[message.id] = nil
                }
                return false
            }
            return true
        }
    }

    func outbox(accountID: String) async throws -> [OutboxEntry] {
        try await engine.outbox(accountID: accountID)
    }

    @MainActor
    func editQueued(_ entry: OutboxEntry, accountID: String) async throws {
        guard visibleAccountID == accountID else { throw ZenMailExplicitOperationError.accountNotFound }
        let email: OutgoingEmail?
        if entry.status == .failedPermanent {
            email = try await engine.recoverUnconfirmedSend(actionID: entry.id, accountID: accountID)
        } else {
            email = try await engine.cancelScheduledSend(actionID: entry.id, accountID: accountID)
        }
        guard let email, visibleAccountID == accountID else { throw ZenMailExplicitOperationError.reconciliationRequired }
        pendingSends.removeAll { $0.actionID == entry.id && $0.accountID == accountID }
        composePrefill = composePrefill(for: email, accountID: accountID)
    }

    /// Only a successful compare-and-cancel reopens compose.
    func undoPendingSend(presentationID: UUID) async -> UndoPendingSendResult {
        guard let captured = pendingSends.first(where: {
            $0.id == presentationID
        }) else { return .nothingPending }
        guard captured.phase == .undoable,
              let actionID = captured.actionID else { return .failed }
        guard pendingSendUndoActionID == nil else { return .failed }
        pendingSendUndoActionID = actionID
        defer {
            if pendingSendUndoActionID == actionID {
                pendingSendUndoActionID = nil
            }
        }
        let input: Data
        do {
            input = try JSONEncoder().encode(UndoSendInput(
                schemaVersion: 1,
                actionID: actionID
            ))
        } catch {
            return .failed
        }
        let requestID = uuid()
        let envelope = await operations.execute(
            id: "undoSend",
            input: input,
            context: MailOperationContext(
                accountID: captured.accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: captured.accountID, draftIDs: [])
            )
        )
        guard let pendingIndex = pendingSends.firstIndex(where: {
            $0.id == captured.id
        }) else { return .failed }
        guard case .success(_, let output) = envelope.outcome,
              case .undoSend(let disposition, let email) = output
        else {
            showNotice("Couldn’t undo. Check Message → Outbox.")
            return .failed
        }

        switch disposition {
        case .alreadySent, .notCancelled:
            showNotice("Couldn’t undo. Check delivery in Message → Outbox.")
            if captured.email.threadID?.isEmpty == false {
                var dispatching = captured
                dispatching.phase = .dispatching
                pendingSends[pendingIndex] = dispatching
            } else {
                pendingSends.remove(at: pendingIndex)
            }
            return disposition == .alreadySent ? .alreadySent : .failed
        case .cancelled:
            guard let email else { return .failed }
            pendingSends.remove(at: pendingIndex)
            let prefill = composePrefill(for: email, accountID: captured.accountID)
            composePrefill = prefill
            return .cancelled(prefill)
        }
    }

    func dismissPendingSend(presentationID: UUID) {
        guard let pendingIndex = pendingSends.firstIndex(where: {
            $0.id == presentationID
        }) else { return }
        var pending = pendingSends[pendingIndex]
        guard pending.phase == .scheduling || pending.phase == .undoable else { return }
        guard pendingSendUndoActionID != pending.actionID else { return }
        guard pending.email.threadID?.isEmpty == false else {
            pendingSends.remove(at: pendingIndex)
            return
        }
        pending.phase = .dispatching
        pendingSends[pendingIndex] = pending
    }

    private func composePrefill(for email: OutgoingEmail, accountID: String) -> ComposePrefill {
        let draftID = email.draftID ?? "compose:new"
        let draft = DraftRecord(
            draftID: draftID,
            mode: email.threadID == nil ? .compose : .reply,
            threadID: email.threadID,
            replyToRFCMessageID: email.replyToRFCMessageID,
            gmailDraftID: nil,
            to: email.to,
            cc: email.cc,
            bcc: email.bcc,
            subject: email.subject,
            bodyHTML: email.bodyHTML,
            syncState: .dirty,
            updatedAt: Date(),
            attachments: email.attachments
        )
        return ComposePrefill(
            subject: email.subject,
            bodyHTML: email.bodyHTML,
            accountID: accountID,
            draftID: draftID,
            draft: draft,
            fromIdentity: email.fromIdentity
        )
    }

    private func removeSentDraftThread(_ threadID: MailThread.ID) {
        guard !threadID.isEmpty else { return }
        if mailbox == .drafts {
            _ = removeThread(threadID)
        } else {
            threadCache[Mailbox.drafts.id]?.removeAll { $0.id == threadID }
        }
    }

    var composeAccountID: String? { visibleAccountID }

    func stageOutgoingFiles(
        _ urls: [URL],
        existing: [OutgoingAttachment] = [],
        accountID: String,
        draftID: String
    ) async throws -> [OutgoingAttachment] {
        var staged: [OutgoingAttachment] = []
        do {
            for url in urls {
                let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let attachment = try await engine.stageOutgoingAttachment(
                    fileURL: url,
                    filename: url.lastPathComponent,
                    mimeType: mimeType,
                    accountID: accountID,
                    draftID: draftID
                )
                staged.append(attachment)
                try OutgoingAttachmentPolicy.validateSourceBytes(existing + staged)
            }
            return staged
        } catch {
            for attachment in staged {
                try? await engine.discardStagedOutgoingAttachment(
                    attachment,
                    accountID: accountID,
                    draftID: draftID
                )
            }
            throw error
        }
    }

    func consumePreparedAttachments(accountID: String, draftID: String) async throws -> [OutgoingAttachment] {
        try await consumePreparedForward(accountID: accountID, draftID: draftID).attachments
    }

    func consumePreparedForward(accountID: String, draftID: String) async throws -> PreparedForwardContent {
        let key = DraftOperationKey(accountID: accountID, draftID: draftID)
        guard var preparation = attachmentPreparationTasks[key], !preparation.consumed else {
            return PreparedForwardContent(quotedHTML: "", plainTextPreview: "", attachments: [])
        }
        preparation.consumed = true
        attachmentPreparationTasks[key] = preparation
        do {
            let result = try await preparation.task.value
            if attachmentPreparationTasks[key]?.token == preparation.token {
                attachmentPreparationTasks.removeValue(forKey: key)
            }
            return result
        } catch {
            if attachmentPreparationTasks[key]?.token == preparation.token {
                attachmentPreparationTasks.removeValue(forKey: key)
            }
            throw error
        }
    }

    func beginComposeSend(_ context: ComposeAttachmentCompletionContext) -> Bool {
        // A locally disabled editor prevents duplicate dispatch for the same
        // presentation. A later generation must not be trapped behind an old
        // Gmail request that outlived the window which started it.
        guard composeSendOwner != context else { return false }
        composeSendOwner = context
        return true
    }

    func finishComposeSend(_ context: ComposeAttachmentCompletionContext) {
        guard composeSendOwner == context else { return }
        composeSendOwner = nil
    }

    func cancelAttachmentPreparation(accountID: String, draftID: String) async {
        let key = DraftOperationKey(accountID: accountID, draftID: draftID)
        guard let preparation = attachmentPreparationTasks.removeValue(forKey: key) else { return }
        preparation.task.cancel()
        // Once a consumer has claimed a successful result it owns the staged
        // files. Otherwise cancellation owns any result that crossed the finish
        // line before cancellation was observed and must release those bytes.
        do {
            let prepared = try await preparation.task.value
            guard !preparation.consumed else { return }
            await discardOutgoingAttachments(
                prepared.attachments,
                accountID: accountID,
                draftID: draftID
            )
        } catch {
            // The preparation task owns rollback of any partial result. Awaiting
            // it here makes that cleanup part of cancellation's completion.
        }
    }

    func discardOutgoingAttachment(
        _ attachment: OutgoingAttachment,
        accountID: String,
        draftID: String
    ) async {
        try? await engine.discardStagedOutgoingAttachment(
            attachment,
            accountID: accountID,
            draftID: draftID
        )
    }

    func discardOutgoingAttachments(
        _ attachments: [OutgoingAttachment],
        accountID: String,
        draftID: String
    ) async {
        for attachment in attachments {
            await discardOutgoingAttachment(attachment, accountID: accountID, draftID: draftID)
        }
    }

    func discardOutgoingDraftStaging(accountID: String, draftID: String) async {
        await cancelAttachmentPreparation(accountID: accountID, draftID: draftID)
        try? await engine.discardStagedOutgoingDraft(accountID: accountID, draftID: draftID)
    }

    /// Forward a natural-language snooze phrase to the backend parser.
    func parseSnoozeDate(_ input: String) async -> SnoozeOption? {
        (try? await engine.parseSnoozeDate(input)) ?? nil
    }

    /// Removes one row synchronously and records a tombstone for page refreshes.
    ///
    /// - Parameter threadID: Immutable thread ID leaving the current projection.
    /// - Returns: The removed ID, or `nil` when the row was absent.
    private func removeThread(_ threadID: MailThread.ID) -> MailThread.ID? {
        guard let index = threads.firstIndex(where: { $0.id == threadID })
        else { return nil }
        let removedThreadID = threadID
        let removedThread = threads[index]
        let cacheKey = currentThreadCacheKey
        if selectedUserLabelID == nil {
            pendingRemovedThreadIDs[cacheKey, default: []].insert(removedThreadID)
        }
        let oldPosition = selectedThreadID == removedThreadID
            ? presentedThreadIDs.firstIndex(of: removedThreadID) : nil
        threads.remove(at: index)
        threadCache[cacheKey] = threads
        if selectedThreadID == removedThreadID {
            let remaining = presentedThreadIDs
            selectedThreadID = remaining[safe: min(oldPosition ?? index, remaining.count - 1)]
        }
        if openedThreadID == removedThreadID {
            if let nextThread = selectedThread {
                presentOpenedThread(nextThread, updateSelection: false)
            } else {
                clearOpenedThread()
            }
        }
        hideReplyCard()
        if mailbox == .inbox && threads.isEmpty {
            justHitInboxZero = true
        }
        if cacheKey == Mailbox.inbox.id, removedThread.isUnread {
            setUnreadInboxCount(unreadInboxCount - 1)
        }
        return removedThreadID
    }

    func showReplyCard(mode: ReplyMode, targetMessageID: MailMessage.ID? = nil) {
        guard openedThread != nil else { return }
        if let targetMessageID,
           !openedMessages.contains(where: { $0.id == targetMessageID && !$0.isDraft }) {
            return
        }
        replyMode = mode
        replyTargetMessageID = targetMessageID
        isReplyCardVisible = true
    }

    func hideReplyCard() {
        replyMode = nil
        replyTargetMessageID = nil
        isReplyCardVisible = false
    }

    func retainCollapsedReplyDraft(_ draft: CollapsedReplyDraft) {
        // One target owns one visible continuation. Switching Reply/Reply All
        // replaces that target's marker instead of stacking ambiguous drafts.
        collapsedReplyDrafts = collapsedReplyDrafts.filter { _, existing in
            existing.accountID != draft.accountID
                || existing.threadID != draft.threadID
                || existing.targetMessageID != draft.targetMessageID
        }
        collapsedReplyDrafts[draft.slot] = draft
    }

    /// Rebuilds the small UI marker from an engine-owned draft after the
    /// conversation is reopened. The persisted reply header is the authority
    /// for which immutable message owns the continuation.
    @discardableResult
    func retainPersistedCollapsedReplyDraft(
        _ draft: DraftRecord,
        accountID: Account.ID,
        messages: [MailMessage]
    ) -> Bool {
        guard draft.mode != .compose,
              let threadID = draft.threadID,
              let replyToRFCMessageID = draft.replyToRFCMessageID,
              let target = messages.last(where: { message in
                  !message.isDraft && (
                      message.rfcMessageID == replyToRFCMessageID
                          || message.gmailMessageID == replyToRFCMessageID
                          || message.id == replyToRFCMessageID
                  )
              })
        else { return false }
        let recipient = draft.to.first ?? draft.cc.first ?? ""
        let preview = MailPlainTextAlternative.make(from: draft.bodyHTML)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let slot = DraftEditorSlot.reply(
            threadID: threadID,
            mode: draft.mode,
            targetMessageID: target.id
        )
        retainCollapsedReplyDraft(CollapsedReplyDraft(
            accountID: accountID,
            draftID: draft.draftID,
            slot: slot,
            threadID: threadID,
            targetMessageID: target.id,
            mode: draft.mode,
            recipientSummary: recipient,
            preview: String(preview.prefix(120))
        ))
        return true
    }

    func removeCollapsedReplyDraft(slot: DraftEditorSlot) {
        collapsedReplyDrafts.removeValue(forKey: slot)
    }

    func collapsedReplyDrafts(threadID: MailThread.ID) -> [CollapsedReplyDraft] {
        collapsedReplyDrafts.values
            .filter {
                $0.accountID == visibleAccountID
                    && $0.threadID == threadID
            }
            .sorted {
                if $0.targetMessageID != $1.targetMessageID {
                    return $0.targetMessageID < $1.targetMessageID
                }
                return $0.draftID < $1.draftID
            }
    }

    func collapsedReplyDraft(
        threadID: MailThread.ID,
        targetMessageID: MailMessage.ID
    ) -> CollapsedReplyDraft? {
        collapsedReplyDrafts(threadID: threadID).first {
            $0.targetMessageID == targetMessageID
        }
    }

    /// Live reply context for the visible card — recomputes as the opened
    /// thread's messages finish loading, so recipients are always current.
    var replyContext: ReplyContext? {
        replyContext(ownEmails: activeAccountEmail.map { [$0] } ?? [])
    }

    func replyContext(ownEmails: [String]) -> ReplyContext? {
        guard let replyMode, let openedThread else { return nil }
        let targetMessage: MailMessage?
        if let replyTargetMessageID {
            guard let resolved = openedMessages.first(where: { $0.id == replyTargetMessageID })
            else { return nil }
            targetMessage = resolved
        } else {
            targetMessage = nil
        }
        let allOwnEmails = ownEmails + (activeAccountEmail.map { [$0] } ?? [])
        return ReplyBuilder.make(
            mode: replyMode,
            thread: openedThread,
            messages: openedMessages,
            targetMessage: targetMessage,
            ownEmails: allOwnEmails
        )
    }

    /// Stage a forward: stash a compose prefill (Fwd: subject + quoted body)
    /// for the compose overlay to pick up. Returns false with nothing to forward.
    @discardableResult
    func beginForward(messageID: MailMessage.ID? = nil) -> Bool {
        guard let thread = openedThread ?? selectedThread,
              let accountID = visibleAccountID else { return false }
        let messages = openedThreadID == thread.id ? openedMessages : []
        let targetMessage: MailMessage?
        if let messageID {
            guard let resolved = messages.first(where: { $0.id == messageID }) else {
                return false
            }
            targetMessage = resolved
        } else {
            targetMessage = nil
        }
        let context = ReplyBuilder.makeUnpreparedForward(
            thread: thread,
            messages: messages,
            targetMessage: targetMessage,
            ownEmails: activeAccountEmail.map { [$0] } ?? []
        )
        let draftID = "forward:\(uuid().uuidString.lowercased())"
        composePrefill = ComposePrefill(
            subject: context.subject,
            bodyHTML: context.quotedHTML,
            bodyPreview: thread.bodyPreview,
            accountID: accountID,
            draftID: draftID
        )
        let key = DraftOperationKey(accountID: accountID, draftID: draftID)
        let ownEmail = activeAccountEmail
        let capturedTargetMessage = targetMessage
        let forwardHTMLPreparer = forwardHTMLPreparer
        let task = Task<PreparedForwardContent, Error> { [engine] in
            // Compose opens from the lightweight prefill above. The canonical
            // message body and its attachments resolve together in parallel.
            let sourceMessage: MailMessage?
            if let capturedTargetMessage {
                sourceMessage = capturedTargetMessage
            } else {
                sourceMessage = try await engine.latestMessage(
                    threadID: thread.id,
                    accountID: accountID
                )
            }
            let rawContext = ReplyBuilder.makeUnpreparedForward(
                thread: thread,
                messages: sourceMessage.map { [$0] } ?? [],
                targetMessage: sourceMessage,
                ownEmails: ownEmail.map { [$0] } ?? []
            )
            async let preparedHTML = forwardHTMLPreparer(rawContext.quotedHTML)
            let plainTextPreview = sourceMessage?.bodyText ?? thread.bodyPreview
            guard let sourceMessage else {
                return await PreparedForwardContent(
                    quotedHTML: preparedHTML,
                    plainTextPreview: plainTextPreview,
                    attachments: []
                )
            }
            let sourceMessageID = sourceMessage.gmailMessageID ?? sourceMessage.id
            guard !sourceMessageID.isEmpty else {
                return await PreparedForwardContent(
                    quotedHTML: preparedHTML,
                    plainTextPreview: plainTextPreview,
                    attachments: []
                )
            }

            let metadata = try await engine.attachments(
                messageID: sourceMessageID,
                accountID: accountID
            )
            let candidates = metadata.compactMap { attachment -> (MessageAttachment, String)? in
                let filename = attachment.filename.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !filename.isEmpty, !attachment.inline else { return nil }
                return (attachment, filename)
            }

            // Gmail exposes each decoded part size in metadata. Reject the
            // complete selection before the first attachment byte request so
            // a known-oversized forward does no network or staging work.
            try OutgoingAttachmentPolicy.validateSourceBytes(candidates.map { attachment, filename in
                OutgoingAttachment(
                    id: attachment.id,
                    filename: filename,
                    mimeType: attachment.mimeType,
                    byteCount: attachment.sizeBytes
                )
            })
            try Task.checkCancellation()

            var staged: [OutgoingAttachment] = []
            do {
                for (attachment, filename) in candidates {
                    try Task.checkCancellation()
                    staged.append(try await engine.stageForwardedAttachment(
                        attachment,
                        filename: filename,
                        accountID: accountID,
                        draftID: draftID
                    ))
                    try Task.checkCancellation()
                    // Metadata is a preflight, not trust. Staged manifests use
                    // actual byte counts and receive the same aggregate guard.
                    try OutgoingAttachmentPolicy.validateSourceBytes(staged)
                }
                return await PreparedForwardContent(
                    quotedHTML: preparedHTML,
                    plainTextPreview: plainTextPreview,
                    attachments: staged
                )
            } catch {
                for attachment in staged {
                    try? await engine.discardStagedOutgoingAttachment(
                        attachment,
                        accountID: accountID,
                        draftID: draftID
                    )
                }
                throw error
            }
        }
        attachmentPreparationTasks[key] = AttachmentPreparation(
            token: UUID(),
            task: task,
            consumed: false
        )
        return true
    }

    @discardableResult
    @MainActor
    func markSelectedUnread() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard let id = selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return markThreadUnread(id: id)
    }

    @discardableResult
    @MainActor
    func markThreadUnread(
        id: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if openedThreadID == id { pendingRead = nil }
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !id.isEmpty,
              let currentUnread = projectedThread(id: id)?.isUnread
        else { return Task { .localFailure(.emptyResource) } }
        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: id)
        let token = beginUnreadMutation(
            key: key,
            currentUnread: currentUnread,
            desiredUnread: true
        )
        return enqueueSerializedMutation(key: .unread(key)) { @MainActor in
            let envelope = await self.execute(
                id: "markUnread",
                input: ThreadOperationInput(schemaVersion: 1, threadID: id),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: id)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            self.completeUnreadMutation(
                key: key,
                token: token,
                succeeded: succeeded
            )
            return result
        }
    }

    @discardableResult
    @MainActor
    func markThreadRead(
        id: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !id.isEmpty,
              let currentUnread = projectedThread(id: id)?.isUnread
        else { return Task { .localFailure(.emptyResource) } }
        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: id)
        let token = beginUnreadMutation(
            key: key,
            currentUnread: currentUnread,
            desiredUnread: false
        )
        return enqueueSerializedMutation(key: .unread(key)) { @MainActor in
            let envelope = await self.execute(
                id: "markRead",
                input: ThreadOperationInput(schemaVersion: 1, threadID: id),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: id)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            self.completeUnreadMutation(
                key: key,
                token: token,
                succeeded: succeeded
            )
            return result
        }
    }

    @MainActor
    private func enqueueSerializedMutation<Result: Sendable>(
        key: SerializedMutationKey,
        operation: @escaping @MainActor () async -> Result
    ) -> Task<Result, Never> {
        let predecessor = serializedMutationTails[key]?.completion
        nextSerializedMutationToken &+= 1
        let tailToken = nextSerializedMutationToken
        let operationTask = Task { @MainActor in
            await predecessor?.value
            return await operation()
        }
        let completion = Task { @MainActor [weak self] in
            _ = await operationTask.value
            guard let self,
                  self.serializedMutationTails[key]?.token == tailToken else { return }
            self.serializedMutationTails[key] = nil
        }
        serializedMutationTails[key] = SerializedMutationTail(
            token: tailToken,
            completion: completion
        )
        return operationTask
    }

    private static func appendingMutation<Value: Equatable>(
        to existing: ReversibleMutationState<Value>?,
        currentValue: Value,
        desiredValue: Value
    ) -> (token: UUID, state: ReversibleMutationState<Value>) {
        let token = UUID()
        var state = existing ?? ReversibleMutationState(
            baselineValue: currentValue,
            mutations: []
        )
        state.mutations.append(ReversibleMutation(token: token, desiredValue: desiredValue))
        return (token, state)
    }

    private static func resolvingMutation<Value: Equatable>(
        _ existing: ReversibleMutationState<Value>?,
        token: UUID,
        succeeded: Bool
    ) -> (remaining: ReversibleMutationState<Value>?, effectiveValue: Value)? {
        guard var state = existing,
              let index = state.mutations.firstIndex(where: { $0.token == token }) else { return nil }
        state.mutations[index].outcome = succeeded ? .succeeded : .failed
        if state.mutations.contains(where: { $0.outcome == .pending }) {
            let effective = state.mutations.last(where: { $0.outcome != .failed })?.desiredValue
                ?? state.baselineValue
            return (state, effective)
        }
        let settled = state.mutations.last(where: { $0.outcome == .succeeded })?.desiredValue
            ?? state.baselineValue
        return (nil, settled)
    }

    @MainActor
    private func beginUnreadMutation(
        key: ThreadMutationKey,
        currentUnread: Bool,
        desiredUnread: Bool
    ) -> UUID {
        let appended = Self.appendingMutation(
            to: unreadMutationStates[key],
            currentValue: currentUnread,
            desiredValue: desiredUnread
        )
        unreadMutationStates[key] = appended.state
        replaceUnreadState(threadID: key.threadID, isUnread: desiredUnread)
        return appended.token
    }

    @MainActor
    private func completeUnreadMutation(
        key: ThreadMutationKey,
        token: UUID,
        succeeded: Bool
    ) {
        guard visibleAccountID == key.accountID,
              let resolved = Self.resolvingMutation(
                  unreadMutationStates[key],
                  token: token,
                  succeeded: succeeded
              ) else { return }
        unreadMutationStates[key] = resolved.remaining
        replaceUnreadState(threadID: key.threadID, isUnread: resolved.effectiveValue)
    }

    @MainActor
    private func mailboxResult(
        _ envelope: MailOperationEnvelope,
        accountID: Account.ID
    ) -> MailOperationAdapterResult<MailOperationMailboxDisposition> {
        guard visibleAccountID == accountID else { return .localFailure(.staleAccount) }
        if case .success(_, .mailboxMutation(let disposition)) = envelope.outcome {
            return .success(value: disposition, envelope: envelope)
        }
        if case .failure = envelope.outcome { return .executorFailure(envelope) }
        return .localFailure(.unexpectedOutput)
    }

    @MainActor
    private func projectedThread(id: MailThread.ID) -> MailThread? {
        threads.first(where: { $0.id == id })
            ?? openedExternalThread.flatMap { $0.id == id ? $0 : nil }
    }

    @MainActor
    private func replacingUnreadState(in thread: MailThread, isUnread: Bool) -> MailThread {
        MailThread(
            id: thread.id,
            sender: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            snippet: thread.snippet,
            dateLabel: thread.dateLabel,
            categories: thread.categories,
            smartCategory: thread.smartCategory,
            avatarText: thread.avatarText,
            isUnread: isUnread,
            isStarred: thread.isStarred,
            bodyPreview: thread.bodyPreview,
            bodyHTML: thread.bodyHTML,
            date: thread.date,
            messageCount: thread.messageCount,
            participantNames: thread.participantNames,
            attachmentNames: thread.attachmentNames,
            labelIDs: thread.labelIDs,
            isFollowUp: thread.isFollowUp,
            followUpDueAt: thread.followUpDueAt
        )
    }

    /// Replaces unread state in every warm window and maintains the exact badge.
    ///
    /// - Parameters:
    ///   - threadID: Immutable thread ID being updated optimistically.
    ///   - isUnread: Desired projected unread state.
    @MainActor
    private func replaceUnreadState(threadID: MailThread.ID, isUnread: Bool) {
        let cachedInboxThread = threadCache[Mailbox.inbox.id]?.first(where: { $0.id == threadID })
        let previousThread = cachedInboxThread
            ?? projectedThread(id: threadID)
        let changesInboxCount = (cachedInboxThread != nil
            || previousThread?.labelIDs.contains("INBOX") == true)
            && previousThread?.isUnread != isUnread
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index] = replacingUnreadState(in: threads[index], isUnread: isUnread)
        }
        if let external = openedExternalThread, external.id == threadID {
            openedExternalThread = replacingUnreadState(in: external, isUnread: isUnread)
        }
        for key in Array(threadCache.keys) {
            guard let cachedThreads = threadCache[key] else { continue }
            guard let cachedIndex = cachedThreads.firstIndex(where: { $0.id == threadID }) else { continue }
            var updatedCache = cachedThreads
            updatedCache[cachedIndex] = replacingUnreadState(
                in: cachedThreads[cachedIndex],
                isUnread: isUnread
            )
            threadCache[key] = updatedCache
        }
        if changesInboxCount, let wasUnread = previousThread?.isUnread {
            setUnreadInboxCount(unreadInboxCount + (wasUnread ? -1 : 1))
        }
    }

    func hasPendingStarChange(for threadID: MailThread.ID) -> Bool {
        guard let accountID = visibleAccountID else { return false }
        return starMutationStates[ThreadMutationKey(accountID: accountID, threadID: threadID)] != nil
    }

    @discardableResult
    @MainActor
    func toggleStarred(
        threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty,
              let thread = projectedThread(id: threadID)
        else { return Task { .localFailure(.emptyResource) } }

        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: threadID)
        let targetState = !thread.isStarred
        let appended = Self.appendingMutation(
            to: starMutationStates[key],
            currentValue: thread.isStarred,
            desiredValue: targetState
        )
        starMutationStates[key] = appended.state
        let removal = mailbox == .starred && !targetState
            ? optimisticRemoval(of: threadID)
            : nil
        replaceStarredState(threadID: threadID, isStarred: targetState)

        return enqueueSerializedMutation(key: .starred(key)) { @MainActor in
            let envelope = await self.execute(
                id: targetState ? "starThread" : "unstarThread",
                input: ThreadOperationInput(schemaVersion: 1, threadID: threadID),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            guard self.visibleAccountID == accountID,
                  let resolved = Self.resolvingMutation(
                      self.starMutationStates[key],
                      token: appended.token,
                      succeeded: succeeded
                  ) else { return result }
            self.starMutationStates[key] = resolved.remaining
            self.replaceStarredState(threadID: threadID, isStarred: resolved.effectiveValue)
            if let removal, resolved.effectiveValue {
                self.restoreOptimisticRemoval(removal, accountID: accountID)
            }
            return result
        }
    }

    @MainActor
    private func replaceStarredState(threadID: MailThread.ID, isStarred: Bool) {
        var sourceThread = threads.first(where: { $0.id == threadID })
            ?? openedExternalThread.flatMap { $0.id == threadID ? $0 : nil }
        sourceThread?.isStarred = isStarred
        for mailboxID in Array(threadCache.keys) {
            guard let index = threadCache[mailboxID]?.firstIndex(where: { $0.id == threadID }) else {
                continue
            }
            threadCache[mailboxID]?[index].isStarred = isStarred
        }
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].isStarred = isStarred
            threadCache[currentThreadCacheKey] = threads
        }
        if openedExternalThread?.id == threadID {
            openedExternalThread?.isStarred = isStarred
        }

        guard var starredThreads = threadCache[Mailbox.starred.id] else { return }
        if isStarred, let sourceThread,
           !starredThreads.contains(where: { $0.id == threadID })
        {
            starredThreads.append(sourceThread)
            starredThreads.sort {
                let lhsDate = $0.date ?? .distantPast
                let rhsDate = $1.date ?? .distantPast
                return lhsDate == rhsDate ? $0.id < $1.id : lhsDate > rhsDate
            }
        } else if !isStarred {
            starredThreads.removeAll { $0.id == threadID }
        }
        threadCache[Mailbox.starred.id] = starredThreads
    }

    @MainActor
    @discardableResult
    func setLabel(
        _ label: GmailLabel,
        applied: Bool,
        threadID: MailThread.ID
    ) -> Task<Bool, Never> {
        guard !isTutorialMode,
              let accountID = visibleAccountID,
              !threadID.isEmpty,
              !label.id.isEmpty else { return Task { false } }
        let current = labelIDs(for: threadID).contains(label.id)
        guard current != applied else { return Task { true } }

        let key = LabelMutationKey(accountID: accountID, threadID: threadID, labelID: label.id)
        let appended = Self.appendingMutation(
            to: labelMutationStates[key],
            currentValue: current,
            desiredValue: applied
        )
        labelMutationStates[key] = appended.state
        let removal = selectedUserLabelID == label.id && !applied
            ? optimisticRemoval(of: threadID)
            : nil
        replaceLabelState(threadID: threadID, labelID: label.id, applied: applied)
        let requestID = uuid()
        return enqueueSerializedMutation(key: .label(key)) { @MainActor in
            let envelope = await self.execute(
                id: applied ? "applyLabel" : "removeLabel",
                input: LabelThreadInput(
                    schemaVersion: 1,
                    threadID: threadID,
                    labelID: label.id
                ),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let succeeded: Bool
            if case .success(_, .mailboxMutation) = envelope.outcome,
               self.visibleAccountID == accountID {
                succeeded = true
            } else {
                succeeded = false
            }
            guard self.visibleAccountID == accountID,
                  let resolved = Self.resolvingMutation(
                      self.labelMutationStates[key],
                      token: appended.token,
                      succeeded: succeeded
                  ) else { return succeeded }
            self.labelMutationStates[key] = resolved.remaining
            self.replaceLabelState(
                threadID: threadID,
                labelID: label.id,
                applied: resolved.effectiveValue
            )
            if let removal, resolved.effectiveValue {
                self.restoreOptimisticRemoval(removal, accountID: accountID)
            }
            return succeeded
        }
    }

    @MainActor
    func createLabel(name: String, pastel: LabelPastel) -> Task<GmailLabel?, Never> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 4_096,
              UserLabelVisibility.isVisibleName(trimmed),
              !userLabels.contains(where: {
                  $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
              }),
              !isTutorialMode,
              let accountID = visibleAccountID
        else { return Task { nil } }

        let pendingID = "zen-pending-label-\(uuid().uuidString)"
        let pending = GmailLabel(
            id: pendingID,
            name: trimmed,
            colorHex: pastel.backgroundHex,
            unreadThreadCount: 0
        )
        pendingLabelIDs.insert(pendingID)
        userLabels.append(pending)
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)

        return Task { @MainActor in
            do {
                let created = try await engine.createLabel(
                    name: trimmed,
                    backgroundColor: pastel.backgroundHex,
                    textColor: pastel.textHex,
                    accountID: accountID
                )
                pendingLabelIDs.remove(pendingID)
                replaceUserLabel(id: pendingID, with: created, accountID: accountID)
                persistLabelOrder(labelCache[accountID] ?? [], accountID: accountID)
                return created
            } catch {
                pendingLabelIDs.remove(pendingID)
                var cached = labelCache[accountID] ?? []
                cached.removeAll { $0.id == pendingID }
                labelCache[accountID] = cached
                if visibleAccountID == accountID {
                    userLabels = cached
                }
                persistLabelOrder(cached, accountID: accountID)
                return nil
            }
        }
    }

    @MainActor
    func setLabelColor(
        _ label: GmailLabel,
        pastel: LabelPastel
    ) -> Task<Bool, Never> {
        guard !pendingLabelIDs.contains(label.id),
              !isTutorialMode,
              let accountID = visibleAccountID,
              label.colorHex?.caseInsensitiveCompare(pastel.backgroundHex) != .orderedSame
        else { return Task { false } }

        let optimistic = GmailLabel(
            id: label.id,
            name: label.name,
            colorHex: pastel.backgroundHex,
            unreadThreadCount: label.unreadThreadCount
        )
        replaceUserLabel(id: label.id, with: optimistic, accountID: accountID)
        return Task { @MainActor in
            do {
                let updated = try await engine.updateLabelColor(
                    label,
                    backgroundColor: pastel.backgroundHex,
                    textColor: pastel.textHex,
                    accountID: accountID
                )
                replaceUserLabel(id: label.id, with: updated, accountID: accountID)
                return true
            } catch {
                replaceUserLabel(id: label.id, with: label, accountID: accountID)
                return false
            }
        }
    }

    @MainActor
    func deleteLabel(_ label: GmailLabel) -> Task<Bool, Never> {
        guard !pendingLabelIDs.contains(label.id),
              !isTutorialMode,
              let accountID = visibleAccountID,
              let index = userLabels.firstIndex(where: { $0.id == label.id })
        else { return Task { false } }

        pendingLabelIDs.insert(label.id)
        userLabels.remove(at: index)
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)
        threadCache.removeValue(forKey: Self.labelThreadCacheKey(label.id))
        if selectedUserLabelID == label.id {
            selectMailbox(.inbox)
        }

        return Task { @MainActor in
            do {
                try await engine.deleteLabel(label, accountID: accountID)
                pendingLabelIDs.remove(label.id)
                return true
            } catch {
                pendingLabelIDs.remove(label.id)
                guard visibleAccountID == accountID,
                      !userLabels.contains(where: { $0.id == label.id })
                else { return false }
                userLabels.insert(label, at: min(index, userLabels.count))
                labelCache[accountID] = userLabels
                persistLabelOrder(userLabels, accountID: accountID)
                return false
            }
        }
    }

    @MainActor
    func moveLabel(_ label: GmailLabel, by offset: Int) {
        guard let accountID = visibleAccountID,
              let source = userLabels.firstIndex(where: { $0.id == label.id })
        else { return }
        let destination = min(max(0, source + offset), userLabels.count - 1)
        guard source != destination else { return }
        let moved = userLabels.remove(at: source)
        userLabels.insert(moved, at: destination)
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)
    }

    @MainActor
    func moveLabel(id: GmailLabel.ID, to targetID: GmailLabel.ID) {
        guard let accountID = visibleAccountID,
              let source = userLabels.firstIndex(where: { $0.id == id }),
              let target = userLabels.firstIndex(where: { $0.id == targetID }),
              source != target
        else { return }
        let moved = userLabels.remove(at: source)
        userLabels.insert(moved, at: min(target, userLabels.count))
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)
    }

    @MainActor
    private func replaceUserLabel(
        id: GmailLabel.ID,
        with replacement: GmailLabel,
        accountID: Account.ID
    ) {
        var cached = labelCache[accountID]
            ?? (visibleAccountID == accountID ? userLabels : [])
        guard let index = cached.firstIndex(where: { $0.id == id }) else { return }
        cached[index] = replacement
        labelCache[accountID] = cached
        if visibleAccountID == accountID {
            userLabels = cached
        }
    }

    @MainActor
    private func labelIDs(for threadID: MailThread.ID) -> [String] {
        threads.first(where: { $0.id == threadID })?.labelIDs
            ?? openedExternalThread.flatMap { $0.id == threadID ? $0.labelIDs : nil }
            ?? []
    }

    @MainActor
    func isLabelApplied(_ label: GmailLabel, to threadID: MailThread.ID) -> Bool {
        labelIDs(for: threadID).contains(label.id)
    }

    @MainActor
    func appliedUserLabels(to threadID: MailThread.ID) -> [GmailLabel] {
        let applied = Set(labelIDs(for: threadID))
        return userLabels.filter { applied.contains($0.id) }
    }

    @MainActor
    private func replaceLabelState(
        threadID: MailThread.ID,
        labelID: String,
        applied: Bool
    ) {
        func updated(_ values: [String]) -> [String] {
            var set = Set(values)
            if applied { set.insert(labelID) } else { set.remove(labelID) }
            return set.sorted()
        }
        var sourceThread = threads.first(where: { $0.id == threadID })
            ?? openedExternalThread.flatMap { $0.id == threadID ? $0 : nil }
            ?? remoteSearchResults?.first(where: { $0.id == threadID })
        if var source = sourceThread {
            source.labelIDs = updated(source.labelIDs)
            sourceThread = source
        }
        for mailboxID in Array(threadCache.keys) {
            guard var cached = threadCache[mailboxID],
                  let index = cached.firstIndex(where: { $0.id == threadID }) else {
                continue
            }
            cached[index].labelIDs = updated(cached[index].labelIDs)
            threadCache[mailboxID] = cached
        }
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].labelIDs = updated(threads[index].labelIDs)
            threadCache[currentThreadCacheKey] = threads
        }
        if openedExternalThread?.id == threadID {
            openedExternalThread?.labelIDs = updated(openedExternalThread?.labelIDs ?? [])
        }
        if let index = remoteSearchResults?.firstIndex(where: { $0.id == threadID }) {
            remoteSearchResults?[index].labelIDs = updated(remoteSearchResults?[index].labelIDs ?? [])
        }

        let smartViewKey = Self.labelThreadCacheKey(labelID)
        guard var smartThreads = threadCache[smartViewKey] else { return }
        if applied, let sourceThread,
           !smartThreads.contains(where: { $0.id == threadID }) {
            smartThreads.append(sourceThread)
            smartThreads.sort {
                let lhsDate = $0.date ?? .distantPast
                let rhsDate = $1.date ?? .distantPast
                return lhsDate == rhsDate ? $0.id < $1.id : lhsDate > rhsDate
            }
        } else if !applied {
            smartThreads.removeAll { $0.id == threadID }
        }
        threadCache[smartViewKey] = smartThreads
    }

    @MainActor
    func beginDraftAutosave(
        accountID explicitAccountID: Account.ID? = nil,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool = false
    ) async -> DraftAutosaveBeginResult {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID,
              !draftID.isEmpty else { return .unavailable }
        return await engine.beginDraftAutosave(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        )
    }

    @MainActor
    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        guard !isTutorialMode else { return false }
        return await engine.stageDraftAutosave(snapshot, in: session)
    }

    @MainActor
    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus> {
        await engine.observeDraftAutosaveStatus(for: session)
    }

    @MainActor
    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult {
        await engine.flushDraftAutosave(session)
    }

    @MainActor
    func fenceVisibleAccountDraftAutosaves() -> Task<Void, Never> {
        guard let accountID = visibleAccountID else { return Task {} }
        return Task {
            await engine.fenceDraftAutosaves(accountID: accountID)
        }
    }

    @MainActor
    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        guard !isTutorialMode else { return false }
        return await engine.prepareDraftAutosaveForSend(snapshot, in: session)
    }

    @MainActor
    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool {
        await engine.retireDraftAutosave(session, reason: reason)
    }

    @discardableResult
    @MainActor
    func saveDraft(
        _ draft: DraftSaveRequest,
        accountID explicitAccountID: Account.ID? = nil
    ) -> Task<MailOperationAdapterResult<MailOperationDraftResult>, Never> {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID
        else { return Task { .localFailure(.missingAccount) } }
        guard !draft.draftID.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let capturedDraft = draft
        let requestID = uuid()
        let key = DraftOperationKey(accountID: accountID, draftID: capturedDraft.draftID)
        return enqueueDraftOperation(key: key) { [weak self] in
            guard let self else { return .localFailure(.staleAccount) }
            if !self.knownDraftKeys.contains(key) {
                do {
                    if let persisted = try await self.engine.draft(
                        id: capturedDraft.draftID,
                        accountID: accountID
                    ), !persisted.requiresRemoteCreate {
                        self.knownDraftKeys.insert(key)
                    } else {
                        self.knownDraftKeys.remove(key)
                    }
                } catch {
                    return .localFailure(.unexpectedOutput)
                }
            }
            let operationID = self.knownDraftKeys.contains(key)
                ? "updateDraft"
                : "createDraft"
            let envelope = await self.execute(
                id: operationID,
                input: DraftOperationInput(
                    schemaVersion: 1,
                    draftID: capturedDraft.draftID,
                    mode: capturedDraft.mode,
                    threadID: capturedDraft.threadID,
                    replyToRFCMessageID: capturedDraft.replyToRFCMessageID,
                    to: capturedDraft.to,
                    cc: capturedDraft.cc,
                    bcc: capturedDraft.bcc,
                    subject: capturedDraft.subject,
                    bodyHTML: capturedDraft.bodyHTML,
                    attachments: capturedDraft.attachments
                ),
                accountID: accountID,
                requestID: requestID,
                scope: .draftWrite(accountID: accountID, draftIDs: [capturedDraft.draftID])
            )
            if case .success(_, .draft(let disposition, let syncState)) = envelope.outcome {
                self.knownDraftKeys.insert(key)
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .success(
                    value: MailOperationDraftResult(
                        disposition: disposition,
                        syncState: syncState
                    ),
                    envelope: envelope
                )
            }
            guard self.visibleAccountID == accountID else {
                return .localFailure(.staleAccount)
            }
            if case .failure = envelope.outcome { return .executorFailure(envelope) }
            return .localFailure(.unexpectedOutput)
        }
    }

    @MainActor
    func restoreDraft(id: String, accountID explicitAccountID: Account.ID? = nil) async -> MailDraftRestoreResult {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID
        else { return .localFailure(.missingAccount) }
        guard !id.isEmpty else { return .localFailure(.emptyResource) }
        let key = DraftOperationKey(accountID: accountID, draftID: id)
        return await enqueueDraftOperation(key: key) { [weak self] in
            guard let self else { return .localFailure(.staleAccount) }
            do {
                let draft = try await self.engine.draft(id: id, accountID: accountID)
                if draft == nil || draft?.requiresRemoteCreate == true {
                    self.knownDraftKeys.remove(key)
                } else {
                    self.knownDraftKeys.insert(key)
                }
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .success(draft)
            } catch {
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .localFailure(.unexpectedOutput)
            }
        }.value
    }

    @MainActor
    func beginDraft(threadID: MailThread.ID) async -> Bool {
        guard !isTutorialMode,
              let accountID = visibleAccountID,
              !threadID.isEmpty
        else { return false }
        draftOpenToken &+= 1
        let openToken = draftOpenToken
        do {
            guard let draft = try await engine.draft(threadID: threadID, accountID: accountID),
                  draftOpenToken == openToken,
                  visibleAccountID == accountID
            else { return false }
            composePrefill = ComposePrefill(
                subject: draft.subject,
                bodyHTML: draft.bodyHTML,
                accountID: accountID,
                draftID: draft.draftID,
                draft: draft
            )
            knownDraftKeys.insert(DraftOperationKey(accountID: accountID, draftID: draft.draftID))
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    @MainActor
    func deleteDraftThread(
        threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationDeleteDraftDisposition>, Never> {
        guard !isTutorialMode,
              mailbox == .drafts,
              let accountID = visibleAccountID,
              !threadID.isEmpty,
              let removal = optimisticRemoval(of: threadID)
        else { return Task { .localFailure(.emptyResource) } }

        return Task { @MainActor in
            let draft: DraftRecord
            do {
                guard let resolved = try await self.engine.draft(
                    threadID: threadID,
                    accountID: accountID
                ) else {
                    self.restoreOptimisticRemoval(removal, accountID: accountID)
                    return .localFailure(.emptyResource)
                }
                draft = resolved
            } catch {
                self.restoreOptimisticRemoval(removal, accountID: accountID)
                return .localFailure(.unexpectedOutput)
            }
            let result = await self.deleteDraft(id: draft.draftID, accountID: accountID).value
            if case .success = result {
                return result
            }
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    @discardableResult
    @MainActor
    func deleteDraft(
        id: String,
        accountID explicitAccountID: Account.ID? = nil
    ) -> Task<MailOperationAdapterResult<MailOperationDeleteDraftDisposition>, Never> {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID
        else { return Task { .localFailure(.missingAccount) } }
        guard !id.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let capturedID = id
        let requestID = uuid()
        let key = DraftOperationKey(accountID: accountID, draftID: capturedID)
        return enqueueDraftOperation(key: key) { [weak self] in
            guard let self else { return .localFailure(.staleAccount) }
            let envelope = await self.operations.executeDirectUserDelete(
                draftID: capturedID,
                accountID: accountID,
                requestID: requestID
            )
            if case .success(_, .deleteDraft(let disposition)) = envelope.outcome {
                self.knownDraftKeys.remove(key)
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .success(value: disposition, envelope: envelope)
            }
            guard self.visibleAccountID == accountID else {
                return .localFailure(.staleAccount)
            }
            if case .failure = envelope.outcome { return .executorFailure(envelope) }
            return .localFailure(.unexpectedOutput)
        }
    }

    @MainActor
    private func enqueueDraftOperation<Result: Sendable>(
        key: DraftOperationKey,
        operation: @escaping @MainActor () async -> Result
    ) -> Task<Result, Never> {
        let predecessor = draftOperationTails[key]?.completion
        nextDraftOperationToken &+= 1
        let token = nextDraftOperationToken
        let task = Task { @MainActor [weak self] in
            _ = await predecessor?.value
            let result = await operation()
            if self?.draftOperationTails[key]?.token == token {
                self?.draftOperationTails.removeValue(forKey: key)
            }
            return result
        }
        let completion = Task { @MainActor in
            _ = await task.value
        }
        draftOperationTails[key] = DraftOperationTail(token: token, completion: completion)
        return task
    }

    @MainActor
    private func execute<Input: Encodable & Sendable>(
        id: String,
        input: Input,
        accountID: String,
        requestID: UUID,
        scope: MailOperationScope
    ) async -> MailOperationEnvelope {
        let context = MailOperationContext(
            accountID: accountID,
            requestID: requestID,
            actor: .user,
            grantedScope: scope
        )
        do {
            let envelope = await operations.execute(
                id: id,
                input: try JSONEncoder().encode(input),
                context: context
            )
            if syncStatus == .offline, Self.queuedMailboxOperationIDs.contains(id) {
                await refreshQueuedActionCount()
            }
            return envelope
        } catch {
            return MailOperationEnvelope(
                operationID: id,
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "encodingFailed",
                    field: "input"
                ))
            )
        }
    }

    private static let queuedMailboxOperationIDs: Set<String> = [
        "archiveThread",
        "snoozeThread",
        "markRead",
        "markUnread",
        "trashThread",
        "untrashThread",
        "markSpam",
        "unmarkSpam",
        "starThread",
        "unstarThread",
        "applyLabel",
        "removeLabel",
    ]

    private static func mailThread(from value: MailOperationThread) -> MailThread {
        let date = value.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return MailThread(
            id: value.id,
            sender: value.sender,
            senderEmail: value.senderEmail,
            subject: value.subject,
            snippet: value.snippet,
            dateLabel: "",
            categories: [],
            avatarText: String(value.sender.prefix(1)).uppercased(),
            isUnread: value.isUnread,
            isStarred: value.isStarred,
            bodyPreview: value.snippet,
            bodyHTML: "",
            date: date,
            messageCount: value.messageCount,
            participantNames: value.participantNames,
            attachmentNames: value.attachmentNames,
            labelIDs: value.labelIDs
        )
    }

    // MARK: Zen mode

    /// True only when every thread was actioned this session (not when the
    /// inbox was empty from the start).
    var isZenCelebrating: Bool { threads.isEmpty && zenActioned > 0 }
    var isZenEmpty: Bool { zenTotal == 0 && zenActioned == 0 }

    @discardableResult
    func startZenSession() -> Bool {
        if isTutorialMode {
            zenTotal = threads.count
            zenActioned = 0
            zenStartedAt = Date()
            zenMessages = []
            if selectedThreadID == nil { selectedThreadID = threads.first?.id }
            return true
        }
        guard allowsInboxTriage else { return false }
        zenTotal = threads.count
        zenActioned = 0
        zenStartedAt = Date()
        zenMessages = []
        if selectedThreadID == nil { selectedThreadID = threads.first?.id }
        return true
    }

    @MainActor
    func zenArchive() {
        guard allowsInboxTriage, selectedThread != nil else { return }
        zenActioned += 1
        archiveSelected()
    }

    @discardableResult
    @MainActor
    func zenSnooze(
        until timestamp: Int64
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard selectedThread != nil else { return Task { .localFailure(.emptyResource) } }
        zenActioned += 1
        return snoozeSelected(until: timestamp)
    }

    @MainActor
    func zenMarkUnreadAndSkip() {
        markSelectedUnread()
        // The thread stays in the list (only archive/snooze shrink the queue),
        // so this counts as a skip, not an action — else "remaining" and
        // "actioned" could disagree forever.
        zenSkipNext()
    }

    /// Skip forward, wrapping around the queue (unlike list navigation).
    func zenSkipNext() { moveZenSelection(1) }
    func zenGoBack() { moveZenSelection(-1) }

    private func moveZenSelection(_ direction: Int) {
        guard !threads.isEmpty else { return }
        guard let selectedThreadID,
              let index = threads.firstIndex(where: { $0.id == selectedThreadID })
        else {
            selectedThreadID = threads.first?.id
            return
        }
        self.selectedThreadID = threads[(index + direction + threads.count) % threads.count].id
    }

    // A fast skip can change selection before the next load starts.
    var zenMessage: MailMessage? {
        guard let message = zenMessages.last, message.threadID == selectedThreadID else { return nil }
        return message
    }

    var zenBodyHTML: String {
        if let message = zenMessage, !message.bodyHTML.isEmpty { return message.bodyHTML }
        return selectedThread?.bodyHTML ?? ""
    }

    @MainActor
    func loadZenMessages() async {
        zenMessageLoadToken &+= 1
        let loadToken = zenMessageLoadToken
        let generation = cacheGeneration
        let accountID = visibleAccountID
        zenMessages = []
        guard let id = selectedThreadID else { return }
        if isTutorialMode {
            zenMessages = tutorialMessages[id] ?? []
            return
        }
        await waitForEngineAccount()
        guard !Task.isCancelled, selectedThreadID == id, visibleAccountID == accountID else { return }
        let latest: MailMessage?
        if let accountID, let message = try? await engine.latestMessage(threadID: id, accountID: accountID),
           !message.isDraft, !message.bodyHTML.isEmpty {
            latest = message
        } else {
            // The cache may contain only headers. Use the existing hydration path.
            guard !Task.isCancelled, selectedThreadID == id, visibleAccountID == accountID else { return }
            latest = try? await engine.messages(threadID: id).last { !$0.isDraft }
        }
        guard !Task.isCancelled,
              zenMessageLoadToken == loadToken,
              cacheGeneration == generation,
              visibleAccountID == accountID,
              selectedThreadID == id else { return }
        zenMessages = latest.map { [$0] } ?? []
    }

    func selectMailbox(_ m: Mailbox) {
        draftOpenToken &+= 1
        clearBulkSelection()
        if isTutorialMode {
            guard m == .inbox || m == .snoozed || m == .sent else { return }
            mailbox = m
            closeThread()
            syncTutorialThreads()
            return
        }
        selectedUserLabelID = nil
        mailbox = m
        resetThreadListViewport()
        closeThread()
        justHitInboxZero = false
        if let cached = threadCache[m.id] {
            applyThreads(cached)
        } else if let pending = pendingInsertedThreads[m.id], !pending.isEmpty {
            applyThreads(Self.sortedMailboxThreads(Array(pending.values)))
        } else {
            threads = []
            selectedThreadID = nil
        }
        // Load the new mailbox's threads from the backend.
        Task { @MainActor in
            await self.load()
            await self.prefetchMessages(for: self.threads)
        }
    }

    /// Selects a cached account-scoped Gmail label as a local smart view.
    /// The sidebar swaps to any warm projection synchronously before refresh.
    @MainActor
    func selectUserLabel(_ label: GmailLabel) async {
        guard visibleAccountID != nil,
              userLabels.contains(where: { $0.id == label.id }) else { return }
        draftOpenToken &+= 1
        clearBulkSelection()
        // A label view is not a system mailbox. Keep mailbox-specific commands
        // (Drafts compose, Trash restore) on neutral semantics.
        mailbox = .allMail
        selectedUserLabelID = label.id
        resetThreadListViewport()
        closeThread()
        justHitInboxZero = false
        let hadCachedProjection: Bool
        if let cached = threadCache[currentThreadCacheKey] {
            hadCachedProjection = true
            applyThreads(cached)
        } else {
            hadCachedProjection = false
            threads = []
            selectedThreadID = nil
        }
        await load(force: !hadCachedProjection)
    }

    /// Invalidates all account-scoped projections and transient paging metadata.
    ///
    /// - Parameter resetsUnreadCount: False when the caller publishes the next
    ///   account's count itself, so the Dock badge never flashes 0.
    func clearCaches(resetsUnreadCount: Bool = true) {
        cacheGeneration &+= 1
        threadCache.removeAll()
        threadWindowStates.removeAll()
        resetThreadListViewport()
        selectionScrollTargetID = nil
        messageCache.removeAll()
        messageCacheAccessOrder.removeAll()
        messageCacheCosts.removeAll()
        staleMessageCacheThreadIDs.removeAll()
        messageCacheTotalCost = 0
        messageAttachmentCache.removeAll()
        labelDetailsTask?.cancel()
        labelDetailsTask = nil
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        reloadTask?.cancel()
        reloadTask = nil
        pendingEventThreadIDs.removeAll()
        eventReloadRequiresFullPage = false
        loadingMailboxes.removeAll()
        mailboxPageReads.values.forEach { $0.task.cancel() }
        mailboxPageReads.removeAll()
        readingPaneReads.values.forEach { $0.task.cancel() }
        readingPaneReads.removeAll()
        localReadingPaneReads.values.forEach { $0.task.cancel() }
        localReadingPaneReads.removeAll()
        mailboxLoadTokens.removeAll()
        pendingRemovedThreadIDs.removeAll()
        pendingInsertedThreads.removeAll()
        starMutationStates.removeAll()
        unreadMutationStates.removeAll()
        followUpMutationStates.removeAll()
        labelMutationStates.removeAll()
        notificationOpenToken &+= 1
        zenMessageLoadToken &+= 1
        threads = []
        selectedThreadID = nil
        remoteSearchQuery = nil
        remoteSearchResults = nil
        remoteSearchNextPageToken = nil
        searchPageLoadID = nil
        activeSearchQuery = ""
        if resetsUnreadCount { setUnreadInboxCount(0) }
    }

    /// Clears visibility inherited from a previous mailbox or label selection.
    private func resetThreadListViewport() {
        visibleThreadListIDs.removeAll()
        threadListScrollIsIdle = true
        threadListScrollDirection = .older
    }

    /// Drops draft-existence knowledge only after AuthState publishes its
    /// committed account list. Ordinary account switches retain this state so
    /// captured background saves can finish; confirmed removal does not leak
    /// stale existence into a later re-add of the same Google account ID.
    @MainActor
    func reconcileKnownAccounts(_ accountIDs: Set<Account.ID>) {
        knownDraftKeys = knownDraftKeys.filter { accountIDs.contains($0.accountID) }
        labelCache = labelCache.filter { accountIDs.contains($0.key) }
        labelDetailsRefreshedAt = labelDetailsRefreshedAt.filter { accountIDs.contains($0.key) }
        parkedAccountCaches = parkedAccountCaches.filter { accountIDs.contains($0.key) }
    }

    /// Owns the visible account handoff. Clearing is synchronous so stale
    /// rows disappear immediately. The leaving account's warm lists are parked
    /// and the arriving account's parked lists repaint in the same turn, so a
    /// switch back never shows an empty list or a 0 badge.
    ///
    /// - Parameter engineReady: False while the engine is still switching to
    ///   `id` (see `AuthState.switchAccount`). Engine reads scoped to its
    ///   active account then wait for `engineAccountDidActivate(_:)`; true
    ///   reconciles right away. The forced refresh shares the event debounce
    ///   slot, so the engine's mandatory account-removal event cannot
    ///   duplicate it.
    @MainActor
    func handleActiveAccountChange(id: Account.ID?, email: String?, engineReady: Bool = true) {
        guard id != visibleAccountID || email != activeAccountEmail else {
            if engineReady { engineAccountDidActivate(id) }
            return
        }
        let parked = id.flatMap { parkedAccountCaches.removeValue(forKey: $0) }
        let previousAccountID = visibleAccountID
        if let previousAccountID, previousAccountID != id {
            parkAccountCache(previousAccountID)
        }
        draftOpenToken &+= 1
        clearBulkSelection()
        visibleAccountID = id
        draftDurabilityDegraded = id.map {
            draftDurabilityDegradedAccountIDs.contains($0)
        } ?? false
        searchGeneration &+= 1
        activeAccountEmail = email
        userLabels = UserLabelVisibility.visibleLabels(
            id.flatMap { labelCache[$0] } ?? []
        )
        selectedUserLabelID = nil
        calendarResponses = [:]
        clearCaches(resetsUnreadCount: parked == nil)
        closeThread()
        if let parked {
            threadCache = parked.threadCache
            threadWindowStates = parked.threadWindowStates
            // Seeding the projector with the parked rows makes the repaint
            // reuse them instead of rebuilding every row.
            threadListProjection = parked.projection
            applyThreads(threadCache[currentThreadCacheKey] ?? [])
            setUnreadInboxCount(parked.unreadInboxCount)
        }
        if syncStatus == .offline {
            Task { @MainActor in await refreshQueuedActionCount() }
        }
        awaitsEngineAccount = true
        if engineReady {
            engineAccountDidActivate(id)
        }
    }

    /// Seeds the first launch frame from `LaunchSnapshot`. This is the
    /// launch's first account, not a switch: nothing is cleared and no reload
    /// is scheduled, and the later `handleActiveAccountChange` for the same
    /// account is a no-op. A store that already shows an account ignores it.
    ///
    /// - Parameters:
    ///   - page: Newest local Inbox page of `accountID`.
    ///   - unreadInboxCount: Dock badge value read with the page.
    @MainActor
    func seedLaunchInbox(
        accountID: Account.ID,
        email: String,
        page: MailThreadPage,
        unreadInboxCount: Int
    ) {
        guard visibleAccountID == nil, threadCache.isEmpty, !isTutorialMode else { return }
        visibleAccountID = accountID
        activeAccountEmail = email
        let inbox = visibleThreads(page.threads, in: .inbox)
        threadCache[Mailbox.inbox.id] = inbox
        threadWindowStates[Mailbox.inbox.id] = ThreadWindowState(hasNewer: false, hasOlder: page.hasMore)
        if currentThreadCacheKey == Mailbox.inbox.id {
            applyThreads(inbox)
        }
        setUnreadInboxCount(unreadInboxCount)
    }

    /// Called once the engine's active account is `id`. Releases reads held
    /// during the switch, reconciles the painted cache with the local
    /// projection immediately, and schedules the usual forced refresh.
    @MainActor
    func engineAccountDidActivate(_ id: Account.ID?) {
        guard awaitsEngineAccount, id == visibleAccountID else { return }
        awaitsEngineAccount = false
        let waiters = engineAccountWaiters
        engineAccountWaiters = []
        waiters.forEach { $0.resume() }
        let generation = cacheGeneration
        Task { @MainActor [weak self] in
            guard let self, self.cacheGeneration == generation else { return }
            // A load already in flight for this list is the reconciliation;
            // superseding its token would only discard its result.
            if !self.loadingMailboxes.contains(self.currentThreadCacheKey) {
                await self.load(force: true, localOnly: true)
            }
            guard self.cacheGeneration == generation else { return }
            self.scheduleDebouncedReload()
        }
    }

    /// Suspends until the engine has switched to the visible account.
    @MainActor
    private func waitForEngineAccount() async {
        guard awaitsEngineAccount else { return }
        await withCheckedContinuation { engineAccountWaiters.append($0) }
    }

    /// Keeps the leaving account's warm lists for an instant switch back.
    private func parkAccountCache(_ accountID: Account.ID) {
        guard !threadCache.isEmpty else { return }
        // Keep just the previous account's inbox and its matching page cursors.
        let inboxID = Mailbox.inbox.id
        parkedAccountCaches.removeAll()
        guard let inbox = threadCache[inboxID] else { return }
        parkedAccountCaches[accountID] = ParkedAccountCache(
            threadCache: [inboxID: inbox],
            threadWindowStates: threadWindowStates.filter {
                $0.key == inboxID && !$0.value.loadingNewer && !$0.value.loadingOlder
            },
            unreadInboxCount: unreadInboxCount,
            projection: mailbox == .inbox && selectedUserLabelID == nil ? threadListProjection : .empty
        )
    }

    func cycleMailbox(_ direction: Int) {
        let all = Mailbox.allCases
        guard let i = all.firstIndex(of: mailbox) else { return }
        selectMailbox(all[(i + direction + all.count) % all.count])
    }
}
