// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

extension NativeSwiftMailEngine {
    func domainAvatar(email: String, senderName: String?) async throws -> String {
        try await domainAvatarService.avatar(email: email, senderName: senderName)
    }

    func attachments(messageID: String) async throws -> [MessageAttachment] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        return try persistence.attachments(accountID: activeAccountID, messageID: messageID)
    }

    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] {
        _ = try explicitAccount(id: accountID)
        return try persistence.attachments(accountID: accountID, messageID: messageID)
    }

    func attachmentData(messageID: String, attachmentID: String) async throws -> Data {
        guard let account = try activeAccount() else { throw GmailServiceError.missingAccount }
        return try await attachmentData(messageID: messageID, attachmentID: attachmentID, accountID: account.id)
    }

    func attachmentData(messageID: String, attachmentID: String, accountID: String) async throws -> Data {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try await resolvedAttachmentData(
                messageID: messageID,
                attachmentID: attachmentID,
                account: account
            ).data
        }
    }

    func downloadAttachment(messageID: String, attachmentID: String, filename: String) async throws -> String {
        guard let account = try activeAccount() else { throw GmailServiceError.missingAccount }
        return try await downloadAttachment(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: account.id
        )
    }

    func downloadAttachment(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            if let record = try persistence.attachmentRepairRecord(
                accountID: account.id,
                messageID: messageID,
                attachmentID: attachmentID
            ), let cachedPath = try attachmentFileStore.reusableCachedFilePath(
                accountID: account.id,
                messageID: messageID,
                attachmentID: attachmentID,
                filename: filename,
                expectedByteCount: record.sizeBytes
            ) {
                return cachedPath
            }
            let resolved = try await resolvedAttachmentData(
                messageID: messageID,
                attachmentID: attachmentID,
                account: account
            )
            return try attachmentFileStore.writeCache(
                resolved.data,
                accountID: account.id,
                messageID: messageID,
                attachmentID: resolved.attachmentID,
                filename: filename
            )
        }
    }

    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String) async throws -> String {
        guard let account = try activeAccount() else { throw GmailServiceError.missingAccount }
        return try await saveAttachmentToDownloads(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: account.id
        )
    }

    func saveAttachmentToDownloads(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let resolved = try await resolvedAttachmentData(
                messageID: messageID,
                attachmentID: attachmentID,
                account: account
            )
            return try attachmentFileStore.writeDownload(resolved.data, filename: filename)
        }
    }

    func resolvedAttachmentData(
        messageID: String,
        attachmentID: String,
        account: Account
    ) async throws -> (data: Data, attachmentID: String) {
        let service = gmailServiceFactory(account)
        guard let record = try persistence.attachmentRepairRecord(
            accountID: account.id,
            messageID: messageID,
            attachmentID: attachmentID
        ) else {
            let data = try await service.fetchAttachment(messageID: messageID, attachmentID: attachmentID)
            return (data, attachmentID)
        }

        let repairStatus: Int
        do {
            let data = try await service.fetchAttachment(messageID: messageID, attachmentID: attachmentID)
            return (data, attachmentID)
        } catch let error as GmailServiceError {
            guard case .requestFailed(let failure) = error,
                  failure.statusCode == 400 || failure.statusCode == 404 else { throw error }
            repairStatus = failure.statusCode
        }

        AppLog.sync.notice("attachment repair started status=\(repairStatus, privacy: .public)")
        try Task.checkCancellation()
        let rawMessage: GmailRawMessage
        do {
            rawMessage = try await service.fetchRawMessage(id: messageID)
        } catch let error as CancellationError {
            throw error
        } catch {
            AppLog.sync.error("attachment repair raw fetch failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
        try Task.checkCancellation()
        let freshID: String
        do {
            let parsed = try GmailMessageParser().parse(rawMessage)
            freshID = try replacementAttachmentID(in: parsed.attachments, for: record)
        } catch {
            AppLog.sync.error("attachment repair selection failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }

        try Task.checkCancellation()
        let data: Data
        do {
            data = try await service.fetchAttachment(messageID: messageID, attachmentID: freshID)
        } catch let error as CancellationError {
            throw error
        } catch {
            AppLog.sync.error("attachment repair retry failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }

        try Task.checkCancellation()
        do {
            try attachmentIDReplacer(record, freshID)
        } catch let error as CancellationError {
            throw error
        } catch {
            AppLog.sync.error("attachment repair persistence failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
        AppLog.sync.notice("attachment repair completed")
        return (data, freshID)
    }

    private func replacementAttachmentID(
        in candidates: [ParsedAttachment],
        for record: AttachmentRepairRecord
    ) throws -> String {
        let filenameAndMIME: (ParsedAttachment) -> Bool = { candidate in
            candidate.filename == record.filename
                && candidate.mimeType.caseInsensitiveCompare(record.mimeType) == .orderedSame
        }
        let selected: ParsedAttachment
        if let storedCID = MailContentID.normalizedIdentifier(record.contentID) {
            let cidMatches = candidates.filter {
                MailContentID.normalizedIdentifier($0.contentID) == storedCID
            }
            if cidMatches.count == 1 {
                selected = cidMatches[0]
            } else if cidMatches.count > 1 {
                let tied = cidMatches.filter(filenameAndMIME)
                guard tied.count == 1 else { throw AttachmentRepairError.ambiguous }
                selected = tied[0]
            } else {
                selected = try uniqueFilenameAndMIMECandidate(candidates.filter(filenameAndMIME))
            }
        } else {
            selected = try uniqueFilenameAndMIMECandidate(candidates.filter(filenameAndMIME))
        }
        guard !selected.attachmentId.isEmpty else { throw AttachmentRepairError.emptyFreshID }
        guard selected.attachmentId != record.attachmentID else { throw AttachmentRepairError.unchangedID }
        return selected.attachmentId
    }

    private func uniqueFilenameAndMIMECandidate(
        _ candidates: [ParsedAttachment]
    ) throws -> ParsedAttachment {
        guard !candidates.isEmpty else { throw AttachmentRepairError.noMatch }
        guard candidates.count == 1 else { throw AttachmentRepairError.ambiguous }
        return candidates[0]
    }
}
