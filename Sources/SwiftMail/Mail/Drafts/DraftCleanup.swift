// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    static func recoverTerminalDraft(
        _ draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        now: Date = Date()
    ) async throws {
        let disposition = try await cleanTerminalDraftsRemotely(
            draft,
            account: account,
            service: service,
            persistence: persistence,
            now: now
        )
        try persistence.completeDraftTerminalRecovery(
            accountID: account.id,
            draftID: draft.draftID,
            deleteDisposition: disposition
        )
        try? outgoingAttachmentStore.removeDraft(
            accountID: account.id,
            draftID: draft.draftID
        )
    }

    static func cleanTerminalDraftsRemotely(
        _ draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        now: Date = Date()
    ) async throws -> MailOperationDeleteDraftDisposition {
        let messageID = DraftLifecycleMessageID.make(
            accountID: account.id,
            draftID: draft.draftID,
            createdAt: draft.createdAt
        )
        // Complete the lookup before deleting anything. A page failure or the
        // safety cap therefore leaves the full terminal obligation durable.
        let matches: [GmailDraftEnvelope]
        do {
            matches = try await exactDraftMatches(
                rfcMessageID: messageID,
                service: service
            )
        } catch is AttachmentUnavailable {
            // Compatibility for narrow injected draft services. Production
            // Gmail services always execute the complete Message-ID lookup.
            matches = []
        }
        if matches.isEmpty,
           draft.gmailDraftID == nil,
           draft.terminalCreateMayBeUnresolved {
            guard try persistence.recordTerminalDraftNoMatch(
                accountID: account.id,
                draftID: draft.draftID,
                now: now,
                graceInterval: draftCreateReconciliationGrace
            ) == .cleanupEligible else {
                throw DraftCreateReconciliationError.waitingForGrace
            }
        }
        var draftIDs = Set(matches.map(\.id))
        if let gmailDraftID = draft.gmailDraftID, !gmailDraftID.isEmpty {
            draftIDs.insert(gmailDraftID)
        }
        var deletedAtLeastOne = false
        for draftID in draftIDs.sorted() {
            // Unknown or replaced revisions belong to the other editor.
            guard try await service.ownsDraft(draftID, accountID: account.id, store: persistence) else { continue }
            do {
                try await service.deleteDraft(id: draftID)
                try persistence.deleteMetaValue(accountID: account.id, key: "draft_version:" + draftID)
                deletedAtLeastOne = true
            } catch let GmailServiceError.requestFailed(failure)
                where failure.statusCode == 404 {
                continue
            }
        }
        return deletedAtLeastOne ? .remoteDeleted : .remoteAlreadyAbsent
    }

    static func completedDraftRecord(
        _ result: DraftRemoteCompletionResult
    ) throws -> DraftRecord {
        switch result {
        case .synchronized(let record),
             .identifierAssociatedButNewerLocalContent(let record),
             .terminal(let record):
            return record
        case .missing:
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
    }

    static func draftSaveRequest(from draft: DraftRecord) -> DraftSaveRequest {
        DraftSaveRequest(
            draftID: draft.draftID,
            mode: draft.mode,
            threadID: draft.threadID,
            replyToRFCMessageID: draft.replyToRFCMessageID,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            bodyHTML: draft.bodyHTML,
            attachments: draft.attachments
        )
    }

    static func isDefiniteCreateRejection(_ error: Error) -> Bool {
        guard let serviceError = error as? GmailServiceError else { return false }
        switch serviceError {
        case .missingAccount, .missingTokens, .tokenLookupFailed,
             .invalidMaxResults, .invalidBatchModifyMessageCount, .invalidRequest,
             .reauthRequired:
            return true
        case .requestFailed(let failure):
            switch failure.outcome {
            case .success, .retryAfter:
                return false
            case .authFailed, .clockMismatch, .permanentFailure:
                return true
            }
        case .invalidPayload, .transportFailed:
            return false
        }
    }

    func syncDraft(id: String, account: Account) async throws -> DraftRecord {
        try await Self.synchronizeDraftRemote(
            key: DraftAutosaveKey(accountID: account.id, draftID: id),
            account: account,
            persistence: persistence,
            gmailServiceFactory: gmailServiceFactory,
            outgoingAttachmentStore: outgoingAttachmentStore,
            requestID: UUID(),
            now: now(),
            clock: now
        )
    }

    func buildDraftMIME(_ draft: DraftRecord, account: Account) throws -> BuiltOutgoingMessage {
        try Self.buildDraftMIME(
            draft,
            account: account,
            persistence: persistence,
            outgoingAttachmentStore: outgoingAttachmentStore
        )
    }

    static func buildDraftMIME(
        _ draft: DraftRecord,
        account: Account,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore
    ) throws -> BuiltOutgoingMessage {
        let existingReferences: [String]
        if let threadID = draft.threadID {
            existingReferences = try persistence.messageProjection(
                accountID: account.id,
                threadID: threadID
            ).last?.references ?? []
        } else {
            existingReferences = []
        }
        let email = OutgoingEmail(
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            bodyHTML: draft.bodyHTML,
            replyToRFCMessageID: draft.replyToRFCMessageID,
            threadID: draft.threadID,
            attachments: draft.attachments
        )
        return try MailMIMEBuilder.build(
            AuthenticatedOutgoingEmail(
                email,
                sender: try NativeSendService.authenticatedAccountSender(for: account)
            ),
            existingReferences: existingReferences,
            now: Date(),
            idSeed: UUID(),
            rfcMessageID: DraftLifecycleMessageID.make(
                accountID: account.id,
                draftID: draft.draftID,
                createdAt: draft.createdAt
            ),
            attachmentFileURL: { attachment in
                try outgoingAttachmentStore.fileURL(
                    for: attachment,
                    accountID: account.id,
                    draftID: draft.draftID
                )
            }
        )
    }
}
