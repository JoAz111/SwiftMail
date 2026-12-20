// SPDX-License-Identifier: MIT
//
// This file defines the sole app-facing mail-engine contract, compatibility defaults for focused
// test engines, and explicit preview data. It contains no production Gmail or persistence logic.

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
enum ZenMailEngineReconnectError: Error, Equatable, Sendable {
    case accountMismatch
    case unavailable
}

struct AccountRemovalResult: Equatable, Sendable {
    let accounts: [Account]
    let activeAccountID: Account.ID?
    let removed: Bool
}

enum ZenMailEngineAccountLifecycleError: Error, Equatable, Sendable {
    case unsupported
}

enum ZenMailExplicitOperationError: Error, Equatable, Sendable {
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

/// Defines the only backend contract consumed by SwiftUI stores and feature views.
///
/// Production implementations own account scoping, Core Data, Gmail, Keychain, synchronization,
/// and remote side effects. Preview and test implementations may be local, but they must preserve
/// the same user-visible semantics; construction failures must never silently select preview data.
/// Implementations may emit events off the main actor, so subscribers are responsible for hopping
/// UI work to the appropriate actor.
protocol ZenMailEngine: ScheduleProvider {
    func start() async throws
    func threads(in mailbox: Mailbox) async throws -> [MailThread]
    func threads(labelID: String, accountID: String) async throws -> [MailThread]
    func labelDetails(_ label: GmailLabel, accountID: String) async throws -> GmailLabel
    /// Returns one bounded chronological page for a system mailbox.
    ///
    /// - Parameters:
    ///   - mailbox: The system mailbox to query for the active account.
    ///   - direction: The newest edge or an adjacent keyset cursor boundary.
    ///   - limit: Maximum number of summaries to return. Callers use 50.
    /// - Returns: A newest-to-oldest page and whether more rows exist in the
    ///   requested direction.
    /// - Throws: The underlying persistence or engine read error.
    func threadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage
    /// Returns only the locally persisted page and never initiates Gmail work.
    /// Speculative navigation uses this boundary to avoid background radio use.
    func localThreadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage
    /// Returns one bounded chronological page for an account-scoped Gmail label.
    ///
    /// - Parameters:
    ///   - labelID: Gmail's immutable label identifier within `accountID`.
    ///   - accountID: The account that owns the label and its cached threads.
    ///   - direction: The newest edge or an adjacent keyset cursor boundary.
    ///   - limit: Maximum number of summaries to return. Callers use 50.
    /// - Returns: A newest-to-oldest page and whether more rows exist in the
    ///   requested direction.
    /// - Throws: The underlying persistence or explicit-account validation error.
    func threadPage(
        labelID: String,
        accountID: String,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage
    /// Counts unread rows without materializing an entire mailbox projection.
    ///
    /// The Dock badge needs the complete Inbox count even though the visible
    /// list keeps only a bounded window in memory.
    ///
    /// - Parameter mailbox: The system mailbox to count for the active account.
    /// - Returns: The number of matching unread threads.
    /// - Throws: The underlying persistence or engine read error.
    func localUnreadInboxCount(accountID: String) async throws -> Int?
    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int
    var unreadThreadCountIsAuthoritative: Bool { get }
    func messages(threadID: String) async throws -> [MailMessage]
    func archive(threadID: String) async throws
    func markRead(threadID: String) async throws
    func markUnread(threadID: String) async throws
    func startOAuth() async throws -> OAuthRequest
    func startOAuth(access: GoogleMailboxAccess) async throws -> OAuthRequest
    func googleAccess(accountID: Account.ID) async throws -> GoogleMailboxAccess
    func finishOAuth(callbackURL: String) async throws -> Account
    /// Completes OAuth for an existing account. Implementations must validate
    /// identity before persisting credentials or account data.
    func finishReconnectOAuth(callbackURL: String, expectedAccountID: Account.ID) async throws -> Account
    func accounts() async throws -> [Account]
    /// Repoint the backend's active account; thread and draft queries scope to
    /// it from then on.
    func switchAccount(id: String) async throws
    /// The backend's active account id, or nil before any account exists.
    func activeAccountID() async throws -> String?
    /// Resume a paused account after an in-place OAuth reconnect and request
    /// an immediate sync for that account only.
    func resumeSync(accountID: Account.ID) async throws
    func removeAccount(id: Account.ID) async throws -> AccountRemovalResult
    /// Register a callback invoked (off the main actor) for every backend
    /// runtime event. Subscribers filter by kind (the store reloads on mail
    /// changes; the notifier posts on new mail). No-op without a live backend.
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void)
    func acknowledgeNotice(_ event: EngineEvent) async

    // MARK: Send surface (additive — see UI_DATA_CONTRACT.md)
    @discardableResult
    func send(_ email: OutgoingEmail) async throws -> SentMessageResult
    func saveDraft(_ draft: DraftSaveRequest) async throws -> DraftRecord
    func draft(id: String) async throws -> DraftRecord?
    func deleteDraft(id: String) async throws

    // MARK: Draft autosave surface
    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool
    ) async -> DraftAutosaveBeginResult
    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool
    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus>
    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult
    func fenceDraftAutosaves(accountID: String) async
    /// Starts best-effort local persistence for every active draft and returns
    /// without waiting for Core Data or Gmail.
    func requestDraftLifecycleFlush() async
    /// Schedules bounded recovery work after the app becomes active and
    /// returns before any remote request completes.
    func requestDraftWakeRecovery() async
    func requestReconnectSync() async
    func updateMailConnectivity(online: Bool?, sleeping: Bool?) async
    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool
    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool

    // MARK: Avatar surface (additive — see UI_DATA_CONTRACT.md)
    /// Favicon data-URI for a company sender, or "" for the letter fallback.
    /// Person/company heuristics, root-domain rollup, and caching are backend
    /// concerns — the UI never fetches favicons itself.
    func domainAvatar(email: String, senderName: String?) async throws -> String

    // MARK: Search surface (additive — see UI_DATA_CONTRACT.md)
    /// Full-mailbox Gmail search (same syntax as the Gmail search bar).
    func searchThreads(query: String, pageToken: String?) async throws -> SearchPage
    func cachedSearch(query: String, accountID: String) async throws -> [MailThread]
    /// Recent senders matching a typed fragment, for recipient autocomplete.
    func searchContacts(query: String) async throws -> [Contact]

    // MARK: Attachments surface (additive — see UI_DATA_CONTRACT.md)
    func readingPane(threadID: String) async throws -> ReadingPaneSnapshot
    /// Returns a complete local reading snapshot, or nil when message bodies
    /// would require remote hydration.
    func locallyAvailableReadingPane(
        threadID: String
    ) async throws -> ReadingPaneSnapshot?
    func attachments(messageID: String) async throws -> [MessageAttachment]
    func attachmentData(messageID: String, attachmentID: String) async throws -> Data
    /// Download into the local cache; returns the absolute file path to open.
    func downloadAttachment(messageID: String, attachmentID: String, filename: String) async throws -> String
    /// Download and copy into ~/Downloads; returns the destination path.
    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String) async throws -> String

    // MARK: Snooze surface (additive — see UI_DATA_CONTRACT.md)
    func snooze(threadID: String, until: Int64) async throws
    /// Parse a natural-language snooze phrase ("tomorrow", "in 2 hours") into a
    /// concrete wake-up time, or nil when the input doesn't parse.
    func parseSnoozeDate(_ input: String) async throws -> SnoozeOption?

    // MARK: Settings
    func completeTutorial(choices: [String: String]) async throws
    func aiSettings() async throws -> AISettings
    func setAISetting(key: String, value: String) async throws
    func mailIntelligenceAvailability() -> MailIntelligenceAvailability
    func summarizeMessage(
        messageID: String,
        threadID: String,
        accountID: String
    ) -> AsyncThrowingStream<String, Error>
    func identities() async throws -> [SendAsIdentity]
    func updateSignature(email: String, signatureHTML: String) async throws
    func updateSignature(email: String, signatureHTML: String, accountID: Account.ID) async throws
    func vacationSettings() async throws -> VacationSettings
    func updateVacationSettings(_ settings: VacationSettings) async throws
    func updateVacationSettings(_ settings: VacationSettings, accountID: Account.ID) async throws
    func metaValue(key: String) async throws -> String?
    func setMetaValue(key: String, value: String) async throws

    func searchThreads(query: String, pageToken: String?, limit: Int, accountID: String) async throws -> SearchPage
    func labels(accountID: String) async throws -> [GmailLabel]
    func thread(id: String, accountID: String) async throws -> MailThread?
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel
    func updateLabelColor(
        _ label: GmailLabel,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel
    func deleteLabel(_ label: GmailLabel, accountID: String) async throws
    func threads(ids: [String], accountID: String) async throws -> [MailThread]
    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage]
    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage?
    func archive(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func markRead(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func markUnread(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func snooze(threadID: String, until: Int64, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func setFollowUpReminder(threadID: String, dueAt: Int64?, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func trash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func untrash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func markSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func unmarkSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func star(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func unstar(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func applyLabel(threadID: String, labelID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func removeLabel(threadID: String, labelID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult
    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult
    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt
    func outbox(accountID: String) async throws -> [OutboxEntry]
    func recoverUnconfirmedSend(actionID: String, accountID: String) async throws -> OutgoingEmail
    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail?
    func stageOutgoingAttachment(data: Data, filename: String, mimeType: String, accountID: String, draftID: String) async throws -> OutgoingAttachment
    func stageOutgoingAttachment(fileURL: URL, filename: String, mimeType: String, accountID: String, draftID: String) async throws -> OutgoingAttachment
    /// Stages a message attachment for forwarding. Native engines may reuse a
    /// verified account-scoped cache entry without materializing it as `Data`.
    func stageForwardedAttachment(_ attachment: MessageAttachment, filename: String, accountID: String, draftID: String) async throws -> OutgoingAttachment
    func attachmentData(messageID: String, attachmentID: String, accountID: String) async throws -> Data
    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment]
    func downloadAttachment(messageID: String, attachmentID: String, filename: String, accountID: String) async throws -> String
    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String, accountID: String) async throws -> String
    func discardStagedOutgoingAttachment(_ attachment: OutgoingAttachment, accountID: String, draftID: String) async throws
    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws
    func createDraft(_ draft: DraftSaveRequest, accountID: String, requestID: UUID) async throws -> DraftRecord
    func updateDraft(_ draft: DraftSaveRequest, accountID: String, requestID: UUID) async throws -> DraftRecord
    func draft(id: String, accountID: String) async throws -> DraftRecord?
    func draft(threadID: String, accountID: String) async throws -> DraftRecord?
    func deleteDraft(id: String, accountID: String, requestID: UUID) async throws -> NativeDraftDeletionResult
    func pendingActionCount(accountID: String) async throws -> Int
    func performBackgroundMaintenance() async
}

/// Deterministic array-backed keyset pagination used outside the native engine.
///
/// This helper mirrors the production sort contract exactly, which makes test
/// engines realistic while keeping Core Data concerns out of previews and unit
/// fixtures.
private enum MailThreadPagination {
    /// Slices the page adjacent to `direction` while preserving canonical order.
    ///
    /// - Parameters:
    ///   - threads: Unordered or newest-to-oldest thread summaries.
    ///   - direction: The requested edge or cursor-relative page.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: At most `limit` rows in newest-to-oldest order. `hasMore` is
    ///   true only when another row exists beyond this page in the requested
    ///   direction.
    static func page(
        _ threads: [MailThread],
        direction: MailThreadPageDirection,
        limit: Int
    ) -> MailThreadPage {
        let cappedLimit = min(100, max(1, limit))
        let sorted = threads.sorted(by: isBefore)
        let candidates: [MailThread]
        let selected: ArraySlice<MailThread>
        switch direction {
        case .newest:
            candidates = sorted
            selected = candidates.prefix(cappedLimit)
        case .older(let cursor):
            candidates = sorted.filter { isBefore(cursor, $0) }
            selected = candidates.prefix(cappedLimit)
        case .newer(let cursor):
            candidates = sorted.filter { isBefore($0, cursor) }
            selected = candidates.suffix(cappedLimit)
        }
        return MailThreadPage(
            threads: Array(selected),
            hasMore: candidates.count > cappedLimit
        )
    }

    /// Orders two thread summaries by descending date and ascending ID.
    ///
    /// - Parameters:
    ///   - lhs: Candidate that may appear earlier in the mailbox.
    ///   - rhs: Candidate that may appear later in the mailbox.
    /// - Returns: `true` when `lhs` belongs before `rhs`.
    private static func isBefore(_ lhs: MailThread, _ rhs: MailThread) -> Bool {
        isBefore(lhs, MailThreadCursor(thread: rhs))
    }

    /// Compares a thread with an immutable cursor using canonical mailbox order.
    ///
    /// - Parameters:
    ///   - thread: The projected thread being classified around the cursor.
    ///   - cursor: The stable date-and-ID boundary.
    /// - Returns: `true` when the thread is newer than, or tie-sorts before, the cursor.
    private static func isBefore(_ thread: MailThread, _ cursor: MailThreadCursor) -> Bool {
        let date = thread.date ?? .distantPast
        return date == cursor.date ? thread.id < cursor.threadID : date > cursor.date
    }

    /// Compares an immutable cursor with a thread using canonical mailbox order.
    ///
    /// - Parameters:
    ///   - cursor: The stable date-and-ID boundary.
    ///   - thread: The projected thread being classified around the cursor.
    /// - Returns: `true` when the cursor belongs before the thread.
    private static func isBefore(_ cursor: MailThreadCursor, _ thread: MailThread) -> Bool {
        let date = thread.date ?? .distantPast
        return cursor.date == date ? cursor.threadID < thread.id : cursor.date > date
    }
}

extension ZenMailEngine {
    func calendarSources(accountID: String) async throws -> [ScheduleSource] { throw ScheduleError.disconnected }
    func events(in source: ScheduleSource, during interval: DateInterval) async throws -> [ScheduleEvent] {
        throw ScheduleError.disconnected
    }
    func changeEvent(_ change: ScheduleChange) async throws { throw ScheduleError.disconnected }
    func acknowledgeNotice(_ event: EngineEvent) async {}
    func startOAuth(access: GoogleMailboxAccess) async throws -> OAuthRequest { try await startOAuth() }
    func googleAccess(accountID: Account.ID) async throws -> GoogleMailboxAccess {
        GoogleMailboxAccess(clientID: NativeOAuthClient.Configuration.live().clientID ?? "")
    }

    var unreadThreadCountIsAuthoritative: Bool { false }
    func localUnreadInboxCount(accountID: String) async throws -> Int? { nil }

    /// Provides bounded paging for preview and test engines backed by arrays.
    ///
    /// Native production engines override this method with a keyset Core Data
    /// query. The default prevents pagination from forcing unrelated fakes to
    /// duplicate deterministic slicing logic.
    ///
    /// - Parameters:
    ///   - mailbox: The system mailbox whose full test projection is available.
    ///   - direction: The page boundary to apply to the sorted projection.
    ///   - limit: Maximum number of rows to return; values are clamped to 1...100.
    /// - Returns: The requested page and directional continuation flag.
    /// - Throws: Any error raised by `threads(in:)`.
    func threadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        MailThreadPagination.page(
            try await threads(in: mailbox),
            direction: direction,
            limit: limit
        )
    }

    /// Array-backed preview/test engines are already local. The native engine
    /// overrides this method to bypass demand-driven Gmail page filling.
    func localThreadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        try await threadPage(in: mailbox, direction: direction, limit: limit)
    }

    /// Provides account-label paging for preview and test engines backed by arrays.
    ///
    /// - Parameters:
    ///   - labelID: The label whose full test projection is available.
    ///   - accountID: The explicit account passed through to the backing read.
    ///   - direction: The page boundary to apply to the sorted projection.
    ///   - limit: Maximum number of rows to return; values are clamped to 1...100.
    /// - Returns: The requested page and directional continuation flag.
    /// - Throws: Any error raised by `threads(labelID:accountID:)`.
    func threadPage(
        labelID: String,
        accountID: String,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        MailThreadPagination.page(
            try await threads(labelID: labelID, accountID: accountID),
            direction: direction,
            limit: limit
        )
    }

    /// Counts unread rows for array-backed preview and test engines.
    ///
    /// Production overrides this with a Core Data count request so the Dock
    /// badge remains exact without loading every Inbox summary.
    ///
    /// - Parameter mailbox: The mailbox whose array projection should be counted.
    /// - Returns: The number of unread rows in that projection.
    /// - Throws: Any error raised by `threads(in:)`.
    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        try await threads(in: mailbox).lazy.filter(\.isUnread).count
    }

    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot
    ) async -> DraftAutosaveBeginResult {
        await beginDraftAutosave(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: false
        )
    }
    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool = false
    ) async -> DraftAutosaveBeginResult { .unavailable }
    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool { false }
    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus> {
        AsyncStream { $0.finish() }
    }
    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult { .inactive }
    func fenceDraftAutosaves(accountID: String) async {}
    func requestDraftLifecycleFlush() async {}
    func requestDraftWakeRecovery() async {}
    func requestReconnectSync() async {}
    func updateMailConnectivity(online: Bool?, sleeping: Bool?) async {
        if online == true || sleeping == false { await requestReconnectSync() }
    }
    func cachedSearch(query: String, accountID: String) async throws -> [MailThread] { [] }
    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool { false }
    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool { false }
    func performBackgroundMaintenance() async {}
    func searchThreads(query: String, pageToken: String?, limit: Int, accountID: String) async throws -> SearchPage { throw ZenMailExplicitOperationError.unsupported }
    func threads(labelID: String, accountID: String) async throws -> [MailThread] { throw ZenMailExplicitOperationError.unsupported }
    func labels(accountID: String) async throws -> [GmailLabel] { throw ZenMailExplicitOperationError.unsupported }
    func labelDetails(_ label: GmailLabel, accountID: String) async throws -> GmailLabel {
        throw ZenMailExplicitOperationError.unsupported
    }
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        throw ZenMailExplicitOperationError.unsupported
    }
    func updateLabelColor(
        _ label: GmailLabel,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        throw ZenMailExplicitOperationError.unsupported
    }
    func deleteLabel(_ label: GmailLabel, accountID: String) async throws {
        throw ZenMailExplicitOperationError.unsupported
    }
    func thread(id: String, accountID: String) async throws -> MailThread? { throw ZenMailExplicitOperationError.unsupported }
    func threads(ids: [String], accountID: String) async throws -> [MailThread] {
        var rows: [MailThread] = []
        rows.reserveCapacity(ids.count)
        for id in ids {
            if let row = try await thread(id: id, accountID: accountID) {
                rows.append(row)
            }
        }
        return rows
    }
    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage] { throw ZenMailExplicitOperationError.unsupported }
    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage? { throw ZenMailExplicitOperationError.unsupported }
    func archive(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func markRead(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func markUnread(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func snooze(threadID: String, until: Int64, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func setFollowUpReminder(threadID: String, dueAt: Int64?, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func trash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func untrash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func markSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func unmarkSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func star(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func unstar(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func applyLabel(threadID: String, labelID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func removeLabel(threadID: String, labelID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw ZenMailExplicitOperationError.unsupported }
    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult { throw ZenMailExplicitOperationError.unsupported }
    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt { throw ZenMailExplicitOperationError.unsupported }
    func outbox(accountID: String) async throws -> [OutboxEntry] { [] }
    func recoverUnconfirmedSend(actionID: String, accountID: String) async throws -> OutgoingEmail {
        throw ZenMailExplicitOperationError.unsupported
    }
    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail? {
        throw ZenMailExplicitOperationError.unsupported
    }
    func stageOutgoingAttachment(data: Data, filename: String, mimeType: String, accountID: String, draftID: String) async throws -> OutgoingAttachment { throw ZenMailExplicitOperationError.unsupported }
    func stageOutgoingAttachment(fileURL: URL, filename: String, mimeType: String, accountID: String, draftID: String) async throws -> OutgoingAttachment { throw ZenMailExplicitOperationError.unsupported }
    func stageForwardedAttachment(
        _ attachment: MessageAttachment,
        filename: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let data = try await attachmentData(
            messageID: attachment.messageID,
            attachmentID: attachment.id,
            accountID: accountID
        )
        return try await stageOutgoingAttachment(
            data: data,
            filename: filename,
            mimeType: attachment.mimeType,
            accountID: accountID,
            draftID: draftID
        )
    }
    func attachmentData(messageID: String, attachmentID: String, accountID: String) async throws -> Data { throw ZenMailExplicitOperationError.unsupported }
    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] { throw ZenMailExplicitOperationError.unsupported }
    func downloadAttachment(messageID: String, attachmentID: String, filename: String, accountID: String) async throws -> String { throw ZenMailExplicitOperationError.unsupported }
    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String, accountID: String) async throws -> String { throw ZenMailExplicitOperationError.unsupported }
    func discardStagedOutgoingAttachment(_ attachment: OutgoingAttachment, accountID: String, draftID: String) async throws { throw ZenMailExplicitOperationError.unsupported }
    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws { throw ZenMailExplicitOperationError.unsupported }
    func createDraft(_ draft: DraftSaveRequest, accountID: String, requestID: UUID) async throws -> DraftRecord { throw ZenMailExplicitOperationError.unsupported }
    func updateDraft(_ draft: DraftSaveRequest, accountID: String, requestID: UUID) async throws -> DraftRecord { throw ZenMailExplicitOperationError.unsupported }
    func draft(id: String, accountID: String) async throws -> DraftRecord? { throw ZenMailExplicitOperationError.unsupported }
    func draft(threadID: String, accountID: String) async throws -> DraftRecord? { throw ZenMailExplicitOperationError.unsupported }
    func deleteDraft(id: String, accountID: String, requestID: UUID) async throws -> NativeDraftDeletionResult { throw ZenMailExplicitOperationError.unsupported }
    func pendingActionCount(accountID: String) async throws -> Int { 0 }
    func finishReconnectOAuth(callbackURL: String, expectedAccountID: Account.ID) async throws -> Account {
        throw ZenMailEngineReconnectError.unavailable
    }
    func domainAvatar(email: String, senderName: String?) async throws -> String { "" }
    func readingPane(threadID: String) async throws -> ReadingPaneSnapshot {
        let messages = try await messages(threadID: threadID)
        var attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:]
        for message in messages {
            attachmentsByMessageID[message.id] = try await attachments(messageID: message.id)
        }
        return ReadingPaneSnapshot(
            messages: messages,
            attachmentsByMessageID: attachmentsByMessageID
        )
    }
    func locallyAvailableReadingPane(
        threadID: String
    ) async throws -> ReadingPaneSnapshot? {
        try await readingPane(threadID: threadID)
    }
    func attachments(messageID: String) async throws -> [MessageAttachment] { [] }
    func attachmentData(messageID: String, attachmentID: String) async throws -> Data {
        throw AttachmentUnavailable()
    }
    func downloadAttachment(messageID: String, attachmentID: String, filename: String) async throws -> String {
        throw AttachmentUnavailable()
    }
    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String) async throws -> String {
        throw AttachmentUnavailable()
    }
    func searchThreads(query: String, pageToken: String?) async throws -> SearchPage {
        SearchPage(threads: [], nextPageToken: nil)
    }
    func searchContacts(query: String) async throws -> [Contact] { [] }
    func switchAccount(id: String) async throws {}
    func activeAccountID() async throws -> String? { nil }
    func resumeSync(accountID: Account.ID) async throws {}
    func removeAccount(id: Account.ID) async throws -> AccountRemovalResult {
        throw ZenMailEngineAccountLifecycleError.unsupported
    }
    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        SentMessageResult(
            gmailMessageID: "",
            threadID: email.threadID ?? "",
            date: Date(),
            senderEmail: "",
            bodyHTML: email.bodyHTML,
            subject: email.subject,
            rfcMessageID: ""
        )
    }
    func saveDraft(_ draft: DraftSaveRequest) async throws -> DraftRecord {
        throw NativeZenMailEngineError.notImplemented
    }
    func draft(id: String) async throws -> DraftRecord? { nil }
    func deleteDraft(id: String) async throws {}
    func snooze(threadID: String, until: Int64) async throws {}
    func parseSnoozeDate(_ input: String) async throws -> SnoozeOption? { nil }

    func completeTutorial(choices: [String: String]) async throws {
        for (key, value) in choices.sorted(by: { $0.key < $1.key }) {
            try await setMetaValue(key: key, value: value)
        }
        try await setMetaValue(key: "onboarding_completed", value: "1")
    }
    func aiSettings() async throws -> AISettings {
        AISettings(classificationEnabled: false, summariesEnabled: false)
    }
    func setAISetting(key: String, value: String) async throws {}
    func mailIntelligenceAvailability() -> MailIntelligenceAvailability { .unavailable }
    func summarizeMessage(
        messageID: String,
        threadID: String,
        accountID: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: MailIntelligenceError.unavailable(.unavailable))
        }
    }
    func identities() async throws -> [SendAsIdentity] { [] }
    func updateSignature(email: String, signatureHTML: String) async throws {}
    func updateSignature(email: String, signatureHTML: String, accountID: Account.ID) async throws {
        try await updateSignature(email: email, signatureHTML: signatureHTML)
    }
    func vacationSettings() async throws -> VacationSettings { VacationSettings() }
    func updateVacationSettings(_ settings: VacationSettings) async throws {}
    func updateVacationSettings(_ settings: VacationSettings, accountID: Account.ID) async throws {
        try await updateVacationSettings(settings)
    }
    func metaValue(key: String) async throws -> String? { nil }
    func setMetaValue(key: String, value: String) async throws {}
}

#if DEBUG
/// Sample-data engine used in explicit debug previews. Production construction
/// failures surface to the user and never fall back to embedded sample mail.
struct PreviewZenMailEngine: ZenMailEngine {
    private let onboardingCompleted: Bool
    private let state: PreviewMailState

    init(
        onboardingCompleted: Bool = true,
        state: PreviewMailState = PreviewMailState()
    ) {
        self.onboardingCompleted = onboardingCompleted
        self.state = state
    }

    func start() async throws {}

    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        await state.threads(in: mailbox)
    }

    func messages(threadID: String) async throws -> [MailMessage] {
        await state.messages(threadID: threadID)
    }

    func domainAvatar(email: String, senderName: String?) async throws -> String {
        // A sample sender must never cause a real domain lookup.
        return PreviewAvatarFactory.dataURI(email: email) ?? PreviewAvatarFactory.iconURI(email: email) ?? ""
    }

    func metaValue(key: String) async throws -> String? {
        key == "onboarding_completed" && onboardingCompleted ? "1" : nil
    }

    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage? {
        guard accountID == PreviewMailState.accountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        return try await messages(threadID: threadID).last
    }

    func labels(accountID: String) async throws -> [GmailLabel] {
        try await state.labels(accountID: accountID)
    }

    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        try await state.createLabel(
            name: name,
            backgroundColor: backgroundColor,
            accountID: accountID
        )
    }

    func updateLabelColor(
        _ label: GmailLabel,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        try await state.updateLabelColor(
            id: label.id,
            backgroundColor: backgroundColor,
            accountID: accountID
        )
    }

    func deleteLabel(_ label: GmailLabel, accountID: String) async throws {
        try await state.deleteLabel(id: label.id, accountID: accountID)
    }

    func threads(labelID: String, accountID: String) async throws -> [MailThread] {
        guard accountID == PreviewMailState.accountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        return PreviewData.threads.compactMap { thread in
            guard thread.labelIDs.contains(labelID) else { return nil }
            var labeledThread = thread
            labeledThread.labelIDs = [labelID]
            return labeledThread
        }
    }

    func applyLabel(
        threadID: String,
        labelID: String,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await state.setLabel(
            labelID,
            applied: true,
            threadID: threadID,
            accountID: accountID
        )
        return .completed
    }

    func removeLabel(
        threadID: String,
        labelID: String,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await state.setLabel(
            labelID,
            applied: false,
            threadID: threadID,
            accountID: accountID
        )
        return .completed
    }

    func thread(id: String, accountID: String) async throws -> MailThread? {
        guard accountID == PreviewMailState.accountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        return await state.thread(id: id)
    }

    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage] {
        guard accountID == PreviewMailState.accountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        return Array(await state.messages(threadID: threadID).suffix(max(0, limit)))
    }

    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        try await state.send(email, accountID: PreviewMailState.accountID)
    }

    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        try await state.send(email, accountID: accountID)
    }

    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt {
        try await state.scheduleSend(
            email,
            executeAfter: executeAfter,
            accountID: accountID
        )
    }

    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail? {
        try await state.cancelScheduledSend(actionID: actionID, accountID: accountID)
    }

    func stageOutgoingAttachment(
        data: Data,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        try await state.stageAttachment(
            data: data,
            filename: filename,
            mimeType: mimeType,
            accountID: accountID,
            draftID: draftID
        )
    }

    func stageOutgoingAttachment(
        fileURL: URL,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        try await state.stagedAttachment(
            fileURL: fileURL,
            filename: filename,
            mimeType: mimeType,
            accountID: accountID,
            draftID: draftID
        )
    }

    func discardStagedOutgoingAttachment(
        _ attachment: OutgoingAttachment,
        accountID: String,
        draftID: String
    ) async throws {
        try await state.discardAttachment(
            attachment,
            accountID: accountID,
            draftID: draftID
        )
    }

    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws {
        try await state.discardDraft(accountID: accountID, draftID: draftID)
    }

    func attachments(messageID: String) async throws -> [MessageAttachment] {
        try await state.attachments(
            messageID: messageID,
            accountID: PreviewMailState.accountID
        )
    }

    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] {
        try await state.attachments(messageID: messageID, accountID: accountID)
    }

    func attachmentData(messageID: String, attachmentID: String) async throws -> Data {
        try await state.attachmentData(
            messageID: messageID,
            attachmentID: attachmentID,
            accountID: PreviewMailState.accountID
        )
    }

    func attachmentData(
        messageID: String,
        attachmentID: String,
        accountID: String
    ) async throws -> Data {
        try await state.attachmentData(
            messageID: messageID,
            attachmentID: attachmentID,
            accountID: accountID
        )
    }

    func downloadAttachment(
        messageID: String,
        attachmentID: String,
        filename: String
    ) async throws -> String {
        try await state.materializeAttachment(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: PreviewMailState.accountID
        )
    }

    func downloadAttachment(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        try await state.materializeAttachment(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: accountID
        )
    }

    func saveAttachmentToDownloads(
        messageID: String,
        attachmentID: String,
        filename: String
    ) async throws -> String {
        try await downloadAttachment(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename
        )
    }

    func saveAttachmentToDownloads(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        try await downloadAttachment(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: accountID
        )
    }

    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}

    /// Preview drafts are created on first save; there is no durable preview
    /// store to restore from before that operation.
    func draft(id: String, accountID: String) async throws -> DraftRecord? { nil }

    func startOAuth() async throws -> OAuthRequest {
        throw PreviewUnsupported.notAvailable
    }

    func finishOAuth(callbackURL: String) async throws -> Account {
        throw PreviewUnsupported.notAvailable
    }

    func accounts() async throws -> [Account] {
        [
            Account(
                id: PreviewMailState.accountID,
                email: PreviewMailState.accountEmail,
                displayName: "Demo User",
                avatarColor: "#505058"
            )
        ]
    }

    func switchAccount(id: String) async throws {
        guard id == PreviewMailState.accountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
    }

    func activeAccountID() async throws -> String? {
        PreviewMailState.accountID
    }

    func identities() async throws -> [SendAsIdentity] {
        [
            SendAsIdentity(
                email: PreviewMailState.accountEmail,
                displayName: "Demo User",
                signatureHTML: """
                <div style="margin-top:16px;color:#5f6670">
                  <strong>Demo User</strong><br>
                  SwiftMail preview · Sent from the native test host
                </div>
                """,
                isPrimary: true
            )
        ]
    }

    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {
        state.observeEvents(onEvent)
    }
}

private enum PreviewUnsupported: Error {
    case notAvailable
}
#endif

/// Thrown by engines without a live backend when an attachment is requested.
struct AttachmentUnavailable: Error {}
