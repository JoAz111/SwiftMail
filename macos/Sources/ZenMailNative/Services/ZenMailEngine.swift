// SPDX-License-Identifier: MIT
//
// This file defines the sole app-facing mail-engine contract, compatibility defaults for focused
// test engines, and explicit preview data. It contains no production Gmail or persistence logic.

import Foundation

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

/// Thrown by engines without a live backend when an attachment is requested.
struct AttachmentUnavailable: Error {}
