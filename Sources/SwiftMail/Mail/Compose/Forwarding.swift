// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Stage a forward: stash a compose prefill (Fwd: subject + quoted body)
    /// for the compose overlay to pick up. Returns false with nothing to forward.
    @discardableResult
    func beginForward(messageID: MailMessage.ID? = nil) -> Bool {
        guard let thread = openedThread ?? selectedThread,
              let accountID = visibleAccountID else { return false }
        let messages = openedThreadID == thread.id ? openedMessages : []
        let targetMessage: MailMessage?
        if let messageID {
            guard let resolved = messages.first(where: { $0.id == messageID }) else { return false }
            targetMessage = resolved
        } else {
            targetMessage = nil
        }
        let context = ReplyBuilder.makeUnpreparedForward(
            thread: thread, messages: messages, targetMessage: targetMessage,
            ownEmails: activeAccountEmail.map { [$0] } ?? []
        )
        let draftID = "forward:\(uuid().uuidString.lowercased())"
        composePrefill = ComposePrefill(
            subject: context.subject, bodyHTML: context.quotedHTML, bodyPreview: thread.bodyPreview,
            accountID: accountID, draftID: draftID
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
                sourceMessage = try await engine.latestMessage(threadID: thread.id, accountID: accountID)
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

            let staged = try await Self.stageForwardAttachments(
                sourceMessageID, engine: engine, accountID: accountID, draftID: draftID
            )
            return await PreparedForwardContent(
                quotedHTML: preparedHTML,
                plainTextPreview: plainTextPreview,
                attachments: staged
            )
        }
        attachmentPreparationTasks[key] = AttachmentPreparation(token: UUID(), task: task, consumed: false)
        return true
    }

    private static func stageForwardAttachments(
        _ sourceMessageID: String, engine: SwiftMailEngine, accountID: String, draftID: String
    ) async throws -> [OutgoingAttachment] {
        let metadata = try await engine.attachments(messageID: sourceMessageID, accountID: accountID)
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
                id: attachment.id, filename: filename, mimeType: attachment.mimeType,
                byteCount: attachment.sizeBytes
            )
        })
        try Task.checkCancellation()

        var staged: [OutgoingAttachment] = []
        do {
            for (attachment, filename) in candidates {
                try Task.checkCancellation()
                staged.append(try await engine.stageForwardedAttachment(
                    attachment, filename: filename, accountID: accountID, draftID: draftID
                ))
                try Task.checkCancellation()
                // Metadata is a preflight, not trust. Staged manifests use
                // actual byte counts and receive the same aggregate guard.
                try OutgoingAttachmentPolicy.validateSourceBytes(staged)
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
}
