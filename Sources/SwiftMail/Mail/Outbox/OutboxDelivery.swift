// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        guard let account = try activeAccount() else {
            throw GmailServiceError.missingAccount
        }
        return try await send(email, accountID: account.id)
    }

    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let preparation = try await prepareDraftForSendIfNeeded(email, accountID: accountID)
            do {
                return try await NativeSendService(
                    persistence: persistence,
                    gmailServiceFactory: gmailServiceFactory,
                    attachmentStagingStore: outgoingAttachmentStore,
                    onEvent: emitEvent
                ).send(
                    email,
                    account: account,
                    allowImmediateDraftCleanup: preparation.allowsKnownDraftTransport
                )
            } catch {
                await releaseSendFenceIfDispatchDidNotStart(
                    accountID: accountID,
                    draftID: preparation.draftID
                )
                throw error
            }
        }
    }

    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let preparation = try await prepareDraftForSendIfNeeded(email, accountID: accountID)
            do {
                let receipt = try await actionQueue.enqueueSend(
                    email,
                    account: account,
                    executeAfter: executeAfter,
                    requestID: requestID
                )
                switch receipt.status {
                case .failedPermanent, .cancelled:
                    throw SwiftMailExplicitOperationError.previousActionFailed
                case .pending, .running, .retrying, .completed:
                    break
                }
                return PendingSendReceipt(
                    actionID: receipt.actionID,
                    executeAfter: executeAfter,
                    pending: receipt.status != .completed
                )
            } catch {
                await releaseSendFenceIfDispatchDidNotStart(
                    accountID: accountID,
                    draftID: preparation.draftID
                )
                throw error
            }
        }
    }

    func outbox(accountID: String) async throws -> [OutboxEntry] {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) { try persistence.outbox(accountID: accountID) }
    }

    func recoverUnconfirmedSend(actionID: String, accountID: String) async throws -> OutgoingEmail {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let email = try persistence.releaseUnconfirmedSend(accountID: accountID, actionID: actionID)
            if let id = email.draftID {
                _ = await draftAutosaveCoordinator.releaseSendFence(accountID: accountID, draftID: id)
            }
            return email
        }
    }

    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail? {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let email = try await actionQueue.cancelPendingSend(
                accountID: account.id,
                actionID: actionID
            )
            if let draftID = email?.draftID {
                _ = await draftAutosaveCoordinator.releaseSendFence(
                    accountID: account.id,
                    draftID: draftID
                )
            }
            return email
        }
    }

    private struct DraftSendPreparation {
        let draftID: String?
        let allowsKnownDraftTransport: Bool
    }

    private func prepareDraftForSendIfNeeded(
        _ email: OutgoingEmail,
        accountID: String
    ) async throws -> DraftSendPreparation {
        guard let draftID = email.draftID, !draftID.isEmpty else {
            return DraftSendPreparation(draftID: nil, allowsKnownDraftTransport: false)
        }
        let existing = try persistence.draftForRecovery(
            accountID: accountID,
            draftID: draftID
        )
        let request = DraftSaveRequest(
            draftID: draftID,
            mode: existing?.mode ?? (email.threadID == nil ? .compose : .reply),
            threadID: email.threadID,
            replyToRFCMessageID: email.replyToRFCMessageID,
            to: email.to,
            cc: email.cc,
            bcc: email.bcc,
            subject: email.subject,
            bodyHTML: email.bodyHTML,
            attachments: email.attachments
        )
        let allowsKnownDraftTransport = await draftAutosaveCoordinator.prepareForSend(
            request,
            accountID: accountID
        )
        do {
            _ = try persistence.stageDraftSnapshot(
                accountID: accountID,
                request: request,
                now: now()
            )
        } catch {
            _ = await draftAutosaveCoordinator.releaseSendFence(
                accountID: accountID,
                draftID: draftID
            )
            throw error
        }
        return DraftSendPreparation(
            draftID: draftID,
            allowsKnownDraftTransport: allowsKnownDraftTransport
        )
    }

    private func releaseSendFenceIfDispatchDidNotStart(
        accountID: String,
        draftID: String?
    ) async {
        guard let draftID else { return }
        let reservationKey = MailPersistenceController.sentDraftReservationMetaKeyPrefix + draftID
        guard (try? persistence.metaValue(accountID: accountID, key: reservationKey)) == nil
        else { return }
        _ = await draftAutosaveCoordinator.releaseSendFence(
            accountID: accountID,
            draftID: draftID
        )
    }
}
