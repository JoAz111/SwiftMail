// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ReadingPaneView {
    func handleMessageAction(_ action: WebKitWarmer.MessageAction) {
        switch action.kind {
        case .reply:
            store.showReplyCard(mode: .reply, targetMessageID: action.messageID)
        case .replyAll:
            store.showReplyCard(mode: .replyAll, targetMessageID: action.messageID)
        case .forward:
            if store.beginForward(messageID: action.messageID) {
                ui.overlay = .compose
            }
        case .undoSend:
            guard let pending = inlinePendingSends.first(where: {
                PendingSendMessageProjection.messageID(for: $0) == action.messageID
            }), pending.canUndo else { return }
            undoPendingSend(presentationID: pending.id)
        case .resumeDraft:
            guard let threadID = store.openedThreadID else { return }
            let draft = store.collapsedReplyDraft(
                threadID: threadID,
                targetMessageID: action.messageID
            )
            store.showReplyCard(
                mode: draft?.replyMode ?? .reply,
                targetMessageID: action.messageID
            )
        case .openAttachment:
            openAttachment(messageID: action.messageID, attachmentID: action.attachmentID)
        case .saveAttachment:
            saveAttachment(messageID: action.messageID, attachmentID: action.attachmentID)
        }
    }

    func attachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID?
    ) -> MessageAttachment? {
        guard let attachmentID else { return nil }
        return renderMetadata.attachmentsByMessageID[messageID]?.first {
            !$0.inline && $0.id == attachmentID
        }
    }

    func openAttachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID?
    ) {
        guard attachmentOperationTask == nil,
              let attachment = attachment(messageID: messageID, attachmentID: attachmentID),
              let threadID = store.openedThreadID
        else { return }
        attachmentOperationTask = Task { @MainActor in
            defer { attachmentOperationTask = nil }
            do {
                let path = try await store.openAttachment(attachment)
                try Task.checkCancellation()
                guard store.openedThreadID == threadID else { return }
                attachmentQuickLookRequest = AttachmentQuickLookRequest(path: path)
            } catch {
                return
            }
        }
    }

    private func saveAttachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID?
    ) {
        guard attachmentOperationTask == nil,
              let attachment = attachment(messageID: messageID, attachmentID: attachmentID),
              let threadID = store.openedThreadID
        else { return }
        attachmentOperationTask = Task { @MainActor in
            defer { attachmentOperationTask = nil }
            do {
                let path = try await store.saveAttachmentToDownloads(attachment)
                try Task.checkCancellation()
                guard store.openedThreadID == threadID else { return }
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } catch {
                return
            }
        }
    }

    var summaryMessage: MailMessage? {
        renderMetadata.summaryMessage
    }

    func analyzeShield() async {
        guard let threadID = renderMetadata.threadID else { return }
        await shield.analyze(
            threadID: threadID,
            messages: renderMetadata.authoritativeMessages,
            accountEmail: store.activeAccountEmail,
            attachmentsByMessageID: renderMetadata.attachmentsByMessageID
        )
    }

    private func undoPendingSend(presentationID: UUID) {
        Task { @MainActor in
            if case .cancelled = await store.undoPendingSend(
                presentationID: presentationID
            ) {
                ui.overlay = .compose
            }
        }
    }

    @MainActor
    func loadMessageAvatars() async {
        let metadata = renderMetadata
        var loaded: [String: String] = [:]
        for address in metadata.avatarAddresses {
            guard !Task.isCancelled else { return }
            if let uri = await avatars.avatar(
                email: address.email,
                senderName: address.senderName
            ) {
                guard !Task.isCancelled else { return }
                loaded[address.email.lowercased()] = uri
            }
        }
        guard !Task.isCancelled,
              renderMetadata.threadID == metadata.threadID,
              renderMetadata.revision == metadata.revision
        else { return }
        WebKitWarmer.shared.setMessageAvatars(loaded, for: .reading)
    }
}
