// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func draft(threadID: String, accountID: String) async throws -> DraftRecord? {
        let account = try explicitAccount(id: accountID)
        if let local = try persistence.draft(accountID: accountID, threadID: threadID) {
            return local
        }
        guard try persistence.threadProjection(
            accountID: accountID,
            threadID: threadID
        )?.isDraft == true else {
            return nil
        }
        return try await withAccountWork(account) {
            try await importGmailDraft(threadID: threadID, account: account)
        }
    }

    /// Turns a Gmail-created draft into the durable editor model SwiftMail uses
    /// for autosave. Gmail's thread sync only yields a message projection; the
    /// separate Draft resource id is required to update that same remote draft
    /// instead of accidentally creating a duplicate on the first keystroke.
    private func importGmailDraft(threadID: String, account: Account) async throws -> DraftRecord? {
        let service = try draftService(for: account)
        guard let envelope = try await remoteDraft(
            threadID: threadID,
            service: service
        ), let rawMessage = envelope.message,
           rawMessage.threadId == threadID,
           rawMessage.labelsForSync.contains("DRAFT") else {
            return nil
        }

        let resolved = try await service.resolveBody(rawMessage)
        let parsed = try GmailMessageParser().parse(resolved)
        guard parsed.bodyAvailable else { throw GmailMessageParserError.missingPayload }
        let localDraftID = "gmail:\(envelope.id)"
        var stagedAttachments: [OutgoingAttachment] = []
        do {
            for (index, attachment) in parsed.attachments.enumerated() {
                let filename = attachment.filename.isEmpty
                    ? "attachment-\(index + 1)"
                    : attachment.filename
                stagedAttachments.append(try await stageForwardedAttachment(
                    MessageAttachment(
                        id: attachment.attachmentId,
                        messageID: rawMessage.id,
                        filename: filename,
                        mimeType: attachment.mimeType,
                        sizeBytes: Int64(attachment.size),
                        contentID: attachment.contentID,
                        inline: attachment.isInline
                    ),
                    filename: filename,
                    accountID: account.id,
                    draftID: localDraftID
                ))
            }
            try OutgoingAttachmentPolicy.validateSourceBytes(stagedAttachments)

            let request = DraftSaveRequest(
                draftID: localDraftID,
                mode: parsed.inReplyTo == nil ? .compose : .reply,
                threadID: threadID,
                replyToRFCMessageID: parsed.inReplyTo,
                to: parsed.to.map(\.email),
                cc: parsed.cc.map(\.email),
                bcc: parsed.bcc.map(\.email),
                subject: parsed.subject,
                bodyHTML: MailHTMLSanitizer.sanitize(parsed.html),
                attachments: stagedAttachments
            )
            _ = try persistence.upsertDraft(
                accountID: account.id,
                request: request,
                syncState: .dirty
            )
            try envelope.rememberVersion(account.id, persistence)
            return try persistence.markDraftSynced(
                accountID: account.id,
                draftID: localDraftID,
                gmailDraftID: envelope.id,
                threadID: threadID
            )
        } catch {
            try? removeOutgoingAttachmentDraft(account.id, localDraftID)
            throw error
        }
    }

    /// Draft-list responses carry both the Draft id and nested Message thread
    /// id, so a bounded page walk can resolve Gmail drafts that have no RFC
    /// Message-ID header (the common case for drafts created in Gmail itself).
    private func remoteDraft(
        threadID: String,
        service: any NativeGmailDraftService
    ) async throws -> GmailDraftEnvelope? {
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        var candidateCount = 0
        repeat {
            let page = try await service.listRawDraftPage(pageToken: pageToken)
            candidateCount += page.drafts.count
            guard candidateCount <= Self.draftCreateReconciliationMatchLimit else {
                throw DraftCreateReconciliationError.incomplete
            }
            if let summary = page.drafts.first(where: { $0.message?.threadId == threadID }) {
                let fetched = try await service.fetchRawDraft(id: summary.id)
                guard fetched.id == summary.id else {
                    throw DraftCreateReconciliationError.incomplete
                }
                return fetched
            }
            if let nextPageToken = page.nextPageToken {
                guard !nextPageToken.isEmpty,
                      seenPageTokens.insert(nextPageToken).inserted else {
                    throw DraftCreateReconciliationError.incomplete
                }
                pageToken = nextPageToken
            } else {
                pageToken = nil
            }
        } while pageToken != nil
        return nil
    }
}
