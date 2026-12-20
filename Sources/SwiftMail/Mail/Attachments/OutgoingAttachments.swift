// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func stageOutgoingAttachment(
        data: Data,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try outgoingAttachmentStore.stage(
                data,
                filename: filename,
                mimeType: mimeType,
                accountID: accountID,
                draftID: draftID
            )
        }
    }

    func stageForwardedAttachment(
        _ attachment: MessageAttachment,
        filename: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try OutgoingAttachmentPolicy.validateSourceBytes([
                OutgoingAttachment(
                    id: attachment.id,
                    filename: filename,
                    mimeType: attachment.mimeType,
                    byteCount: attachment.sizeBytes
                ),
            ])
            try Task.checkCancellation()
            if let cachedURL = attachmentFileStore.cachedFileURL(
                accountID: accountID,
                messageID: attachment.messageID,
                attachmentID: attachment.id,
                filename: filename,
                expectedByteCount: attachment.sizeBytes
            ) {
                do {
                    return try outgoingAttachmentStore.stage(
                        fileURL: cachedURL,
                        filename: filename,
                        mimeType: attachment.mimeType,
                        accountID: accountID,
                        draftID: draftID,
                        expectedByteCount: attachment.sizeBytes
                    )
                } catch let error as OutgoingAttachmentError where error == .corrupt || error == .unavailable {
                    // The cache may be replaced after cachedFileURL validates
                    // it. Its own failure must not prevent the authoritative
                    // account-scoped Gmail fetch below from recovering.
                }
            }

            // A miss intentionally reuses the stale-ID repair path from the
            // ordinary attachment surface, while the captured account keeps
            // this fetch isolated from concurrent account switches.
            let resolved = try await resolvedAttachmentData(
                messageID: attachment.messageID,
                attachmentID: attachment.id,
                account: account
            )
            try Task.checkCancellation()
            return try outgoingAttachmentStore.stage(
                resolved.data,
                filename: filename,
                mimeType: attachment.mimeType,
                accountID: accountID,
                draftID: draftID
            )
        }
    }

    func discardStagedOutgoingAttachment(
        _ attachment: OutgoingAttachment,
        accountID: String,
        draftID: String
    ) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try outgoingAttachmentStore.remove(attachment, accountID: accountID, draftID: draftID)
        }
    }

    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try removeOutgoingAttachmentDraft(accountID, draftID)
        }
    }

    func reconcilePendingOutgoingDraftCleanup(accountID: String) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try reconcilePendingOutgoingDraftCleanup(account: account)
        }
    }

    func reconcilePendingOutgoingDraftCleanup(account: Account) throws {
        var firstError: Error?
        for obligation in try persistence.metaValues(
            accountID: account.id,
            keyPrefix: MailPersistenceController.outgoingAttachmentDraftCleanupMetaKeyPrefix
        ) {
            guard let marker = try? JSONDecoder().decode(
                OutgoingAttachmentDraftCleanupMarker.self,
                from: Data(obligation.value.utf8)
            ), marker.status == "pendingDeleteCleanup"
            else {
                AppLog.send.error("invalid outgoing draft cleanup marker retained")
                continue
            }
            do {
                try removeOutgoingAttachmentDraft(account.id, marker.draftID)
                try persistence.deleteMetaValue(accountID: account.id, key: obligation.key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    func stageOutgoingAttachment(
        fileURL: URL,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try outgoingAttachmentStore.stage(
                fileURL: fileURL,
                filename: filename,
                mimeType: mimeType,
                accountID: accountID,
                draftID: draftID
            )
        }
    }
}
