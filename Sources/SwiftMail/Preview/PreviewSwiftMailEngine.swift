// SPDX-License-Identifier: MIT

import Foundation

#if DEBUG
/// Sample-data engine used in explicit debug previews. Production construction
/// failures surface to the user and never fall back to embedded sample mail.
struct PreviewSwiftMailEngine: SwiftMailEngine {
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
            throw SwiftMailExplicitOperationError.accountNotFound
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
            throw SwiftMailExplicitOperationError.accountNotFound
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
            throw SwiftMailExplicitOperationError.accountNotFound
        }
        return await state.thread(id: id)
    }

    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage] {
        guard accountID == PreviewMailState.accountID else {
            throw SwiftMailExplicitOperationError.accountNotFound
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
            throw SwiftMailExplicitOperationError.accountNotFound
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
