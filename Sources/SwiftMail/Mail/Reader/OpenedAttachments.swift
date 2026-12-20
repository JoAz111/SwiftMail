// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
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
            throw SwiftMailExplicitOperationError.accountNotFound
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
            throw SwiftMailExplicitOperationError.accountNotFound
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
}
