// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation

extension PreviewMailState {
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
            .appendingPathComponent("SwiftMailPreviewAttachments", isDirectory: true)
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
}
#endif
