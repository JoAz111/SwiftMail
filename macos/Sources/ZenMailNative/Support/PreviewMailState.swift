// SPDX-License-Identifier: MIT
//
// Process-local mailbox state for the debug preview engine. It lets the real
// compose and reply UI complete sends without touching Gmail or user data.

#if DEBUG
import Foundation

final class PreviewEngineEventBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [@Sendable (EngineEvent) -> Void] = []

    func observe(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        lock.lock()
        observers.append(observer)
        lock.unlock()
    }

    func emit(_ event: EngineEvent) {
        lock.lock()
        let callbacks = observers
        lock.unlock()
        callbacks.forEach { $0(event) }
    }
}

actor PreviewMailState {
    static let accountID = "preview"
    static let accountEmail = "demo@swiftmail.example"

    private struct PendingSend {
        let email: OutgoingEmail
        let task: Task<Void, Never>
    }

    private struct StagedAttachmentKey: Hashable {
        let draftID: String
        let attachmentID: String
    }

    private struct DeliveredAttachmentKey: Hashable {
        let messageID: String
        let attachmentID: String
    }

    nonisolated let events = PreviewEngineEventBroadcaster()

    private var sendCounter = 0
    private var actionCounter = 0
    private var attachmentCounter = 0
    private var threadOverrides: [MailThread.ID: MailThread] = [:]
    private var messagesByThreadID: [MailThread.ID: [MailMessage]] = [:]
    private var sentThreadIDs: [MailThread.ID] = []
    private var archivedThreadIDs = Set<MailThread.ID>()
    private var pendingSends: [String: PendingSend] = [:]
    private var stagedAttachmentData: [StagedAttachmentKey: Data] = [:]
    private var attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:]
    private var deliveredAttachmentData: [DeliveredAttachmentKey: Data] = [:]
    private var userLabels: [GmailLabel] = PreviewData.userLabels

    nonisolated func observeEvents(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        events.observe(observer)
    }

    func threads(in mailbox: Mailbox) -> [MailThread] {
        let base = PreviewData.threads(for: mailbox)
            .filter { mailbox != .inbox || !archivedThreadIDs.contains($0.id) }
            .map { threadOverrides[$0.id] ?? $0 }
            .sorted { lhs, rhs in
                let lhsDate = lhs.date ?? .distantPast
                let rhsDate = rhs.date ?? .distantPast
                return lhsDate == rhsDate ? lhs.id < rhs.id : lhsDate > rhsDate
            }
        guard mailbox == .sent else { return base }

        let sent = sentThreadIDs.reversed().compactMap { threadOverrides[$0] }
        let sentIDs = Set(sent.map(\.id))
        return sent + base.filter { !sentIDs.contains($0.id) }
    }

    func archive(threadID: MailThread.ID, accountID: String) throws {
        try requirePreviewAccount(accountID)
        guard var thread = thread(id: threadID) else {
            throw ZenMailExplicitOperationError.resourceNotFound
        }
        thread.labelIDs.removeAll { $0 == "INBOX" }
        threadOverrides[threadID] = thread
        archivedThreadIDs.insert(threadID)
    }

    func thread(id: MailThread.ID) -> MailThread? {
        threadOverrides[id] ?? PreviewData.thread(id: id)
    }

    func messages(threadID: MailThread.ID) -> [MailMessage] {
        messagesByThreadID[threadID] ?? PreviewData.messages(for: threadID)
    }

    func labels(accountID: String) throws -> [GmailLabel] {
        try requirePreviewAccount(accountID)
        return userLabels
    }

    func createLabel(
        name: String,
        backgroundColor: String,
        accountID: String
    ) throws -> GmailLabel {
        try requirePreviewAccount(accountID)
        actionCounter += 1
        let label = GmailLabel(
            id: "Label_Preview_\(actionCounter)",
            name: name,
            colorHex: backgroundColor,
            unreadThreadCount: 0
        )
        userLabels.append(label)
        return label
    }

    func updateLabelColor(
        id: GmailLabel.ID,
        backgroundColor: String,
        accountID: String
    ) throws -> GmailLabel {
        try requirePreviewAccount(accountID)
        guard let index = userLabels.firstIndex(where: { $0.id == id }) else {
            throw ZenMailExplicitOperationError.unsupported
        }
        let current = userLabels[index]
        let updated = GmailLabel(
            id: current.id,
            name: current.name,
            colorHex: backgroundColor,
            unreadThreadCount: current.unreadThreadCount
        )
        userLabels[index] = updated
        return updated
    }

    func deleteLabel(id: GmailLabel.ID, accountID: String) throws {
        try requirePreviewAccount(accountID)
        guard userLabels.contains(where: { $0.id == id }) else {
            throw ZenMailExplicitOperationError.resourceNotFound
        }
        userLabels.removeAll { $0.id == id }
        for threadID in Array(threadOverrides.keys) {
            threadOverrides[threadID]?.labelIDs.removeAll { $0 == id }
        }
    }

    func setLabel(
        _ labelID: GmailLabel.ID,
        applied: Bool,
        threadID: MailThread.ID,
        accountID: String
    ) throws {
        try requirePreviewAccount(accountID)
        guard var thread = threadOverrides[threadID] ?? PreviewData.thread(id: threadID) else {
            throw ZenMailExplicitOperationError.unsupported
        }
        var labels = Set(thread.labelIDs)
        if applied {
            labels.insert(labelID)
        } else {
            labels.remove(labelID)
        }
        thread.labelIDs = labels.sorted()
        threadOverrides[threadID] = thread
        events.emit(EngineEvent(
            kind: .emailUpdated,
            accountID: Self.accountID,
            threadID: threadID,
            newCount: nil,
            sourceActionID: nil
        ))
    }

    func send(_ email: OutgoingEmail, accountID: String) throws -> SentMessageResult {
        try requirePreviewAccount(accountID)
        return try commit(email, sourceActionID: nil)
    }

    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String
    ) throws -> PendingSendReceipt {
        try requirePreviewAccount(accountID)
        _ = try validatedAttachmentData(for: email)
        actionCounter += 1
        let actionID = "preview-send-action-\(actionCounter)"
        let delay = executeAfter.timeIntervalSinceNow
        guard delay > 0 else {
            _ = try commit(email, sourceActionID: actionID)
            return PendingSendReceipt(actionID: actionID, executeAfter: executeAfter, pending: false)
        }

        let nanoseconds = UInt64(delay * 1_000_000_000)
        let task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            await self?.commitPendingSend(actionID: actionID)
        }
        pendingSends[actionID] = PendingSend(email: email, task: task)
        return PendingSendReceipt(actionID: actionID, executeAfter: executeAfter, pending: true)
    }

    func cancelScheduledSend(actionID: String, accountID: String) throws -> OutgoingEmail? {
        try requirePreviewAccount(accountID)
        guard let pending = pendingSends.removeValue(forKey: actionID) else { return nil }
        pending.task.cancel()
        return pending.email
    }

    func stageAttachment(
        data: Data,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) throws -> OutgoingAttachment {
        try requirePreviewAccount(accountID)
        attachmentCounter += 1
        let attachment = OutgoingAttachment(
            id: "preview-attachment-\(attachmentCounter)",
            filename: OutgoingAttachmentStagingStore.safeBasename(filename),
            mimeType: OutgoingAttachmentStagingStore.safeMIMEType(mimeType),
            byteCount: Int64(data.count)
        )
        try OutgoingAttachmentPolicy.validateSourceBytes([attachment])
        stagedAttachmentData[
            StagedAttachmentKey(draftID: draftID, attachmentID: attachment.id)
        ] = data
        return attachment
    }

    func stagedAttachment(
        fileURL: URL,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) throws -> OutgoingAttachment {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { fileURL.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]) else {
            throw OutgoingAttachmentError.unavailable
        }
        return try stageAttachment(
            data: data,
            filename: filename,
            mimeType: mimeType,
            accountID: accountID,
            draftID: draftID
        )
    }

    func discardAttachment(
        _ attachment: OutgoingAttachment,
        accountID: String,
        draftID: String
    ) throws {
        try requirePreviewAccount(accountID)
        stagedAttachmentData.removeValue(
            forKey: StagedAttachmentKey(draftID: draftID, attachmentID: attachment.id)
        )
    }

    func discardDraft(accountID: String, draftID: String) throws {
        try requirePreviewAccount(accountID)
        stagedAttachmentData = stagedAttachmentData.filter { $0.key.draftID != draftID }
    }

    func attachments(messageID: MailMessage.ID, accountID: String) throws -> [MessageAttachment] {
        try requirePreviewAccount(accountID)
        return attachmentsByMessageID[messageID] ?? PreviewData.attachments(for: messageID)
    }

    func attachmentData(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID,
        accountID: String
    ) throws -> Data {
        try requirePreviewAccount(accountID)
        if let data = deliveredAttachmentData[
            DeliveredAttachmentKey(messageID: messageID, attachmentID: attachmentID)
        ] {
            return data
        }
        guard let fixtureData = PreviewData.attachmentData(
            messageID: messageID,
            attachmentID: attachmentID
        ) else {
            throw AttachmentUnavailable()
        }
        return fixtureData
    }

    func materializeAttachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID,
        filename: String,
        accountID: String
    ) throws -> String {
        let data = try attachmentData(
            messageID: messageID,
            attachmentID: attachmentID,
            accountID: accountID
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenMailPreviewAttachments", isDirectory: true)
            .appendingPathComponent(
                OutgoingAttachmentStagingStore.safeBasename(messageID),
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        let fileURL = root.appendingPathComponent(
            OutgoingAttachmentStagingStore.safeBasename(filename),
            isDirectory: false
        )
        try data.write(to: fileURL, options: [.atomic])
        return fileURL.path
    }

    private func commitPendingSend(actionID: String) {
        guard let pending = pendingSends.removeValue(forKey: actionID) else { return }
        _ = try? commit(pending.email, sourceActionID: actionID)
    }

    private func commit(
        _ email: OutgoingEmail,
        sourceActionID: String?
    ) throws -> SentMessageResult {
        let attachmentData = try validatedAttachmentData(for: email)
        sendCounter += 1
        let messageID = "preview-message-\(sendCounter)"
        let threadID = email.threadID?.isEmpty == false
            ? email.threadID!
            : "preview-sent-\(sendCounter)"
        let rfcMessageID = "<\(messageID)@zenmail.preview>"
        let sentAt = Date()
        let visibleHTML = MailHTMLSanitizer.sanitize(email.bodyHTML)
        let plainText = MailPlainTextAlternative.make(from: email.bodyHTML)
        let previousMessages = messagesByThreadID[threadID] ?? PreviewData.messages(for: threadID)
        var references = previousMessages.last?.references ?? []
        if let replyID = email.replyToRFCMessageID, !references.contains(replyID) {
            references.append(replyID)
        }
        let senderEmail = email.fromIdentity?.email ?? Self.accountEmail
        let senderName = email.fromIdentity?.displayName ?? "Demo User"
        let message = MailMessage(
            id: messageID,
            threadID: threadID,
            senderName: senderName,
            senderEmail: senderEmail,
            subject: email.subject,
            timestamp: Int64(sentAt.timeIntervalSince1970),
            bodyHTML: visibleHTML,
            bodyText: plainText,
            rfcMessageID: rfcMessageID,
            inReplyTo: email.replyToRFCMessageID,
            references: references,
            gmailMessageID: messageID,
            recipients: recipients(for: email)
        )
        let messages = previousMessages + [message]
        messagesByThreadID[threadID] = messages

        let deliveredAttachments = email.attachments.map {
            MessageAttachment(
                id: $0.id,
                messageID: messageID,
                filename: $0.filename,
                mimeType: $0.mimeType,
                sizeBytes: $0.byteCount
            )
        }
        attachmentsByMessageID[messageID] = deliveredAttachments
        if let draftID = email.draftID {
            for attachment in email.attachments {
                if let data = attachmentData[attachment.id] {
                    deliveredAttachmentData[
                        DeliveredAttachmentKey(
                            messageID: messageID,
                            attachmentID: attachment.id
                        )
                    ] = data
                }
            }
            stagedAttachmentData = stagedAttachmentData.filter { $0.key.draftID != draftID }
        }

        let previous = threadOverrides[threadID] ?? PreviewData.thread(id: threadID)
        let firstRecipient = email.to.first ?? email.cc.first ?? email.bcc.first ?? "recipient"
        var labels = Set(previous?.labelIDs ?? [])
        if PreviewData.threads.contains(where: { $0.id == threadID }) {
            labels.insert("INBOX")
        }
        labels.insert("SENT")
        let snippet = String(plainText.prefix(180))
        let attachmentNames = Array(Set(
            (previous?.attachmentNames ?? []) + email.attachments.map(\.filename)
        )).sorted()
        var participantNames = previous?.participantNames ?? []
        if !participantNames.contains("me") {
            participantNames.append("me")
        }
        threadOverrides[threadID] = MailThread(
            id: threadID,
            sender: previous?.sender ?? "To: \(firstRecipient)",
            senderEmail: previous?.senderEmail ?? firstRecipient,
            subject: email.subject.isEmpty ? "(no subject)" : email.subject,
            snippet: snippet,
            dateLabel: "",
            categories: previous?.categories ?? [],
            smartCategory: previous?.smartCategory,
            avatarText: previous?.avatarText ?? String(firstRecipient.prefix(1)).uppercased(),
            isUnread: false,
            isStarred: previous?.isStarred ?? false,
            isDraft: false,
            bodyPreview: snippet,
            bodyHTML: visibleHTML,
            date: sentAt,
            messageCount: messages.count,
            participantNames: participantNames,
            attachmentNames: attachmentNames,
            labelIDs: labels.sorted(),
            isFollowUp: previous?.isFollowUp ?? false,
            followUpDueAt: previous?.followUpDueAt
        )
        sentThreadIDs.removeAll { $0 == threadID }
        sentThreadIDs.append(threadID)
        events.emit(EngineEvent(
            kind: .emailUpdated,
            accountID: Self.accountID,
            threadID: threadID,
            newCount: nil,
            sourceActionID: sourceActionID
        ))

        return SentMessageResult(
            gmailMessageID: messageID,
            threadID: threadID,
            date: sentAt,
            senderEmail: senderEmail,
            bodyHTML: email.bodyHTML,
            subject: email.subject,
            rfcMessageID: rfcMessageID
        )
    }

    private func validatedAttachmentData(
        for email: OutgoingEmail
    ) throws -> [OutgoingAttachment.ID: Data] {
        guard !email.attachments.isEmpty else { return [:] }
        guard let draftID = email.draftID, !draftID.isEmpty else {
            throw OutgoingAttachmentError.unavailable
        }
        try OutgoingAttachmentPolicy.validateSourceBytes(email.attachments)

        var result: [OutgoingAttachment.ID: Data] = [:]
        for attachment in email.attachments {
            let key = StagedAttachmentKey(
                draftID: draftID,
                attachmentID: attachment.id
            )
            guard let data = stagedAttachmentData[key] else {
                throw OutgoingAttachmentError.unavailable
            }
            guard Int64(data.count) == attachment.byteCount else {
                throw OutgoingAttachmentError.corrupt
            }
            result[attachment.id] = data
        }
        return result
    }

    private func recipients(for email: OutgoingEmail) -> [MessageRecipient] {
        email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
            + email.cc.map { MessageRecipient(name: nil, email: $0, kind: "cc") }
            + email.bcc.map { MessageRecipient(name: nil, email: $0, kind: "bcc") }
    }

    private func requirePreviewAccount(_ accountID: String) throws {
        guard accountID == Self.accountID else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
    }
}
#endif
