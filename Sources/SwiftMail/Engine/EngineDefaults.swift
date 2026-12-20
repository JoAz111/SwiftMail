// SPDX-License-Identifier: MIT

import Foundation

extension SwiftMailEngine {
    func scheduleSnapshot(accounts: [String], during interval: DateInterval) async throws -> ScheduleSnapshot {
        ScheduleSnapshot(disconnected: Set(accounts))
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
    func searchThreads(query: String, pageToken: String?, limit: Int, accountID: String) async throws -> SearchPage { throw SwiftMailExplicitOperationError.unsupported }
    func threads(labelID: String, accountID: String) async throws -> [MailThread] { throw SwiftMailExplicitOperationError.unsupported }
    func labels(accountID: String) async throws -> [GmailLabel] { throw SwiftMailExplicitOperationError.unsupported }
    func labelDetails(_ label: GmailLabel, accountID: String) async throws -> GmailLabel {
        throw SwiftMailExplicitOperationError.unsupported
    }
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        throw SwiftMailExplicitOperationError.unsupported
    }
    func updateLabelColor(
        _ label: GmailLabel,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        throw SwiftMailExplicitOperationError.unsupported
    }
    func deleteLabel(_ label: GmailLabel, accountID: String) async throws {
        throw SwiftMailExplicitOperationError.unsupported
    }
    func thread(id: String, accountID: String) async throws -> MailThread? { throw SwiftMailExplicitOperationError.unsupported }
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
    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage] { throw SwiftMailExplicitOperationError.unsupported }
    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage? { throw SwiftMailExplicitOperationError.unsupported }
    func archive(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func markRead(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func markUnread(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func snooze(threadID: String, until: Int64, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func setFollowUpReminder(threadID: String, dueAt: Int64?, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func trash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func untrash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func markSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func unmarkSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func star(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func unstar(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func applyLabel(threadID: String, labelID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func removeLabel(threadID: String, labelID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult { throw SwiftMailExplicitOperationError.unsupported }
    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult { throw SwiftMailExplicitOperationError.unsupported }
    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt { throw SwiftMailExplicitOperationError.unsupported }
    func outbox(accountID: String) async throws -> [OutboxEntry] { [] }
    func recoverUnconfirmedSend(actionID: String, accountID: String) async throws -> OutgoingEmail {
        throw SwiftMailExplicitOperationError.unsupported
    }
    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail? {
        throw SwiftMailExplicitOperationError.unsupported
    }
    func stageOutgoingAttachment(data: Data, filename: String, mimeType: String, accountID: String, draftID: String) async throws -> OutgoingAttachment { throw SwiftMailExplicitOperationError.unsupported }
    func stageOutgoingAttachment(fileURL: URL, filename: String, mimeType: String, accountID: String, draftID: String) async throws -> OutgoingAttachment { throw SwiftMailExplicitOperationError.unsupported }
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
    func attachmentData(messageID: String, attachmentID: String, accountID: String) async throws -> Data { throw SwiftMailExplicitOperationError.unsupported }
    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] { throw SwiftMailExplicitOperationError.unsupported }
    func downloadAttachment(messageID: String, attachmentID: String, filename: String, accountID: String) async throws -> String { throw SwiftMailExplicitOperationError.unsupported }
    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String, accountID: String) async throws -> String { throw SwiftMailExplicitOperationError.unsupported }
    func discardStagedOutgoingAttachment(_ attachment: OutgoingAttachment, accountID: String, draftID: String) async throws { throw SwiftMailExplicitOperationError.unsupported }
    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws { throw SwiftMailExplicitOperationError.unsupported }
    func createDraft(_ draft: DraftSaveRequest, accountID: String, requestID: UUID) async throws -> DraftRecord { throw SwiftMailExplicitOperationError.unsupported }
    func updateDraft(_ draft: DraftSaveRequest, accountID: String, requestID: UUID) async throws -> DraftRecord { throw SwiftMailExplicitOperationError.unsupported }
    func draft(id: String, accountID: String) async throws -> DraftRecord? { throw SwiftMailExplicitOperationError.unsupported }
    func draft(threadID: String, accountID: String) async throws -> DraftRecord? { throw SwiftMailExplicitOperationError.unsupported }
    func deleteDraft(id: String, accountID: String, requestID: UUID) async throws -> NativeDraftDeletionResult { throw SwiftMailExplicitOperationError.unsupported }
    func pendingActionCount(accountID: String) async throws -> Int { 0 }
    func finishReconnectOAuth(callbackURL: String, expectedAccountID: Account.ID) async throws -> Account {
        throw SwiftMailEngineReconnectError.unavailable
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
        throw SwiftMailEngineAccountLifecycleError.unsupported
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
        throw NativeSwiftMailEngineError.notImplemented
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
