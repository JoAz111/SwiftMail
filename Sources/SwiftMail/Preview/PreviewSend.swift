// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation

extension PreviewMailState {
    func commitPendingSend(actionID: String) {
        guard let pending = pendingSends.removeValue(forKey: actionID) else { return }
        _ = try? commit(pending.email, sourceActionID: actionID)
    }

    func commit(
        _ email: OutgoingEmail,
        sourceActionID: String?
    ) throws -> SentMessageResult {
        let attachmentData = try validatedAttachmentData(for: email)
        sendCounter += 1
        let messageID = "preview-message-\(sendCounter)"
        let threadID = email.threadID.flatMap { $0.isEmpty ? nil : $0 } ?? "preview-sent-\(sendCounter)"
        let rfcMessageID = "<\(messageID)@swiftmail.preview>"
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
            id: messageID, threadID: threadID, senderName: senderName, senderEmail: senderEmail,
            subject: email.subject,
            timestamp: Int64(sentAt.timeIntervalSince1970), bodyHTML: visibleHTML,
            bodyText: plainText, rfcMessageID: rfcMessageID, inReplyTo: email.replyToRFCMessageID,
            references: references, gmailMessageID: messageID, recipients: recipients(for: email)
        )
        let messages = previousMessages + [message]
        messagesByThreadID[threadID] = messages

        let deliveredAttachments = email.attachments.map {
            MessageAttachment(
                id: $0.id, messageID: messageID, filename: $0.filename, mimeType: $0.mimeType,
                sizeBytes: $0.byteCount
            )
        }
        attachmentsByMessageID[messageID] = deliveredAttachments
        if let draftID = email.draftID {
            for attachment in email.attachments {
                if let data = attachmentData[attachment.id] {
                    deliveredAttachmentData[
                        DeliveredAttachmentKey(messageID: messageID, attachmentID: attachment.id)
                    ] = data
                }
            }
            stagedAttachmentData = stagedAttachmentData.filter { $0.key.draftID != draftID }
        }

        updateSentThread(
            email, threadID: threadID, messageCount: messages.count, sentAt: sentAt,
            plainText: plainText, visibleHTML: visibleHTML
        )
        events.emit(EngineEvent(
            kind: .emailUpdated, accountID: Self.accountID, threadID: threadID, newCount: nil,
            sourceActionID: sourceActionID
        ))

        return SentMessageResult(
            gmailMessageID: messageID, threadID: threadID, date: sentAt, senderEmail: senderEmail,
            bodyHTML: email.bodyHTML, subject: email.subject, rfcMessageID: rfcMessageID
        )
    }

    func validatedAttachmentData(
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

    func requirePreviewAccount(_ accountID: String) throws {
        guard accountID == Self.accountID else {
            throw SwiftMailExplicitOperationError.accountNotFound
        }
    }

    private func updateSentThread(
        _ email: OutgoingEmail, threadID: String, messageCount: Int, sentAt: Date,
        plainText: String, visibleHTML: String
    ) {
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
            messageCount: messageCount,
            participantNames: participantNames,
            attachmentNames: attachmentNames,
            labelIDs: labels.sorted(),
            isFollowUp: previous?.isFollowUp ?? false,
            followUpDueAt: previous?.followUpDueAt
        )
        sentThreadIDs.removeAll { $0 == threadID }
        sentThreadIDs.append(threadID)
    }
}
#endif
