// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    static func synchronizeDraftRemote(
        key: DraftAutosaveKey,
        account: Account,
        persistence: MailPersistenceController,
        gmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService,
        draftService preparedDraftService: (any NativeGmailDraftService)? = nil,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        requestID: UUID,
        now: Date,
        clock: @escaping @Sendable () -> Date,
        preparedCreate: DraftRemoteCreateReservation? = nil,
        deferCreateCompletion: Bool = false
    ) async throws -> DraftRecord {
        guard key.accountID == account.id,
              var draft = try persistence.draft(accountID: key.accountID, draftID: key.draftID) else {
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
        // Outlook composition stays local until the immutable MIME send.
        // Never use a Gmail draft replacement or deletion against Graph.
        if account.isMicrosoft { return draft }
        let draftService = try preparedDraftService ?? resolveDraftService(gmailServiceFactory(account))

        if draft.syncState == .creating, preparedCreate == nil {
            draft = try persistence.markInterruptedDraftCreateUncertain(
                accountID: key.accountID,
                draftID: key.draftID,
                now: now
            )
        }
        if draft.syncState == .createUncertain {
            switch try await reconcileUncertainDraftCreate(
                draft, account: account, service: draftService, persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore, clock: clock
            ) {
            case .recovered(let recovered):
                return recovered
            case .createEligible:
                guard let eligible = try persistence.draft(
                    accountID: key.accountID,
                    draftID: key.draftID
                ) else { throw SwiftMailExplicitOperationError.resourceNotFound }
                draft = eligible
            }
        }

        if let gmailDraftID = draft.gmailDraftID {
            return try await replaceDraft(
                draft, remoteID: gmailDraftID, key: key, account: account,
                persistence: persistence, draftService: draftService,
                outgoingAttachmentStore: outgoingAttachmentStore, now: now
            )
        }
        let reservation = try reserveDraft(
            key, preparedCreate, persistence: persistence, requestID: requestID, now: now
        )
        let envelope = try await uploadDraft(
            reservation, key: key, account: account, persistence: persistence, draftService: draftService,
            outgoingAttachmentStore: outgoingAttachmentStore, requestID: requestID, now: now,
            deferCreateCompletion: deferCreateCompletion
        )
        return try await finishDraftUpload(
            reservation, envelope: envelope, key: key, account: account, persistence: persistence,
            draftService: draftService, outgoingAttachmentStore: outgoingAttachmentStore,
            requestID: requestID, clock: clock, deferCreateCompletion: deferCreateCompletion
        )
    }

    private static func resolveDraftService(
        _ service: any NativeGmailAccountService
    ) throws -> any NativeGmailDraftService {
        guard let resolved = service as? any NativeGmailDraftService else {
            throw NativeSwiftMailEngineError.customGmailServiceFactoryRequiresExplicitDraftService
        }
        return resolved
    }

    private static func replaceDraft(
        _ draft: DraftRecord, remoteID gmailDraftID: String, key: DraftAutosaveKey, account: Account,
        persistence: MailPersistenceController, draftService: any NativeGmailDraftService,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore, now: Date
    ) async throws -> DraftRecord {
        let sentSnapshot = draftSaveRequest(from: draft)
        let built = try buildDraftMIME(
            draft, account: account, persistence: persistence,
            outgoingAttachmentStore: outgoingAttachmentStore
        )
        let envelope = try await draftService.replaceDraft(
            gmailDraftID, raw: built.rawBase64URL, threadID: draft.threadID,
            accountID: account.id, store: persistence
        )
        guard !envelope.id.isEmpty else { throw DraftCreateDispatchError.invalidResponse }
        return try completedDraftRecord(persistence.completeDraftRemoteSave(
            accountID: key.accountID, sentSnapshot: sentSnapshot, gmailDraftID: envelope.id,
            threadID: envelope.message?.threadId, now: now
        ))
    }

    private static func reserveDraft(
        _ key: DraftAutosaveKey, _ preparedCreate: DraftRemoteCreateReservation?,
        persistence: MailPersistenceController, requestID: UUID, now: Date
    ) throws -> DraftRemoteCreateReservation {
        if let preparedCreate {
            guard preparedCreate.draft.draftID == key.draftID,
                  preparedCreate.draft.syncState == .creating else {
                throw SwiftMailExplicitOperationError.reconciliationRequired
            }
            return preparedCreate
        }
        return try persistence.reserveDraftRemoteCreate(
            accountID: key.accountID, draftID: key.draftID, requestID: requestID, now: now
        )
    }

    private static func uploadDraft(
        _ reservation: DraftRemoteCreateReservation, key: DraftAutosaveKey, account: Account,
        persistence: MailPersistenceController, draftService: any NativeGmailDraftService,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore, requestID: UUID, now: Date,
        deferCreateCompletion: Bool
    ) async throws -> GmailDraftEnvelope {
        let built: BuiltOutgoingMessage
        do {
            built = try buildDraftMIME(
                reservation.draft, account: account, persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore
            )
        } catch {
            _ = try persistence.rollbackDraftCreate(
                accountID: key.accountID, draftID: key.draftID, requestID: requestID, now: now
            )
            throw error
        }

        let envelope: GmailDraftEnvelope
        do {
            envelope = try await draftService.createDraft(
                raw: built.rawBase64URL,
                threadID: reservation.draft.threadID
            )
            guard !envelope.id.isEmpty else { throw DraftCreateDispatchError.invalidResponse }
        } catch {
            if isDefiniteCreateRejection(error) {
                _ = try persistence.rollbackDraftCreate(
                    accountID: key.accountID, draftID: key.draftID, requestID: requestID, now: now
                )
            } else if !deferCreateCompletion {
                _ = try persistence.markDraftCreateUncertain(
                    accountID: key.accountID, draftID: key.draftID, requestID: requestID, now: now
                )
            }
            throw error
        }
        return envelope
    }

    private static func finishDraftUpload(
        _ reservation: DraftRemoteCreateReservation, envelope: GmailDraftEnvelope,
        key: DraftAutosaveKey, account: Account, persistence: MailPersistenceController,
        draftService: any NativeGmailDraftService, outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        requestID: UUID, clock: @escaping @Sendable () -> Date, deferCreateCompletion: Bool
    ) async throws -> DraftRecord {
        try envelope.rememberVersion(account.id, persistence)
        if reservation.requiresDuplicateCleanup {
            let obligated = try persistence.recordDraftCreateCleanupObligation(
                accountID: key.accountID, draftID: key.draftID, requestID: requestID,
                gmailDraftID: envelope.id, threadID: envelope.message?.threadId, now: clock()
            )
            switch try await reconcileUncertainDraftCreate(
                obligated, account: account, service: draftService, persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore, clock: clock
            ) {
            case .recovered(let recovered):
                return recovered
            case .createEligible:
                throw DraftCreateReconciliationError.incomplete
            }
        }

        let completed: DraftRecord
        if deferCreateCompletion {
            completed = DraftRecord(
                draftID: reservation.draft.draftID, mode: reservation.draft.mode,
                threadID: envelope.message?.threadId ?? reservation.draft.threadID,
                replyToRFCMessageID: reservation.draft.replyToRFCMessageID, gmailDraftID: envelope.id,
                to: reservation.draft.to, cc: reservation.draft.cc, bcc: reservation.draft.bcc,
                subject: reservation.draft.subject, bodyHTML: reservation.draft.bodyHTML,
                syncState: .synced, updatedAt: clock(), createdAt: reservation.draft.createdAt,
                attachments: reservation.draft.attachments
            )
        } else {
            completed = try completedDraftRecord(persistence.completeDraftRemoteSave(
                accountID: key.accountID, sentSnapshot: draftSaveRequest(from: reservation.draft), gmailDraftID: envelope.id,
                threadID: envelope.message?.threadId, now: clock()
            ))
        }
        return completed
    }
}
