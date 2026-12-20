// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func createDraft(
        _ draft: DraftSaveRequest,
        accountID: String,
        requestID: UUID
    ) async throws -> DraftRecord {
        let account = try explicitAccount(id: accountID)
        let key = DraftAutosaveKey(accountID: accountID, draftID: draft.draftID)
        return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
            try await self.withAccountWork(account) {
                try await self.createDraft(draft, account: account, requestID: requestID)
            }
        }
    }

    func createDraft(
        _ draft: DraftSaveRequest,
        account: Account,
        requestID: UUID
    ) async throws -> DraftRecord {
        let accountID = account.id
        let coordinated = persistence.hasInProgressMailOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: "createDraft"
        )
        let existing = try persistence.draft(accountID: accountID, draftID: draft.draftID)
        if coordinated,
           let existing,
           existing.gmailDraftID != nil,
           existing.syncState == .synced || existing.syncState == .dirty {
            // Recovery may resume after the remote identifier was associated
            // but before the operation receipt was finalized. The durable row
            // is already authoritative; never dispatch another create.
            return existing
        }
        if account.isMicrosoft {
            return try persistence.stageDraftSnapshot(accountID: accountID, request: draft, now: now())
        }
        // Resolve the capability before reserving. A missing draft transport is
        // a proven pre-dispatch failure and must not manufacture uncertainty.
        _ = try draftService(for: account)

        let currentTime = now()
        let prepared: DraftRemoteCreateReservation?
        if let existing,
           existing.syncState == .creating || existing.syncState == .createUncertain {
            if !coordinated, Self.draftSaveRequest(from: existing) != draft {
                _ = try persistence.stageDraftSnapshot(accountID: accountID, request: draft, now: currentTime)
            }
            prepared = nil
        } else {
            prepared = try persistence.prepareDraftCreateReservation(
                accountID: accountID, request: draft, requestID: requestID, now: currentTime
            )
        }

        do {
            return try await Self.synchronizeDraftRemote(
                key: DraftAutosaveKey(accountID: accountID, draftID: draft.draftID), account: account,
                persistence: persistence,
                gmailServiceFactory: gmailServiceFactory,
                outgoingAttachmentStore: outgoingAttachmentStore, requestID: requestID,
                now: currentTime, clock: now, preparedCreate: prepared,
                deferCreateCompletion: coordinated
            )
        } catch {
            let persisted = try? persistence.draft(accountID: accountID, draftID: draft.draftID)
            if persisted?.syncState == .creating || persisted?.syncState == .createUncertain {
                if coordinated { throw NativeDraftCreateError.uncertain }
                throw SwiftMailExplicitOperationError.reconciliationRequired
            }
            throw error
        }
    }

    func updateDraft(
        _ draft: DraftSaveRequest,
        accountID: String,
        requestID: UUID
    ) async throws -> DraftRecord {
        let account = try explicitAccount(id: accountID)
        let key = DraftAutosaveKey(accountID: accountID, draftID: draft.draftID)
        return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
            try await self.withAccountWork(account) {
                try await self.updateDraft(draft, account: account)
            }
        }
    }

    func updateDraft(
        _ draft: DraftSaveRequest,
        account: Account
    ) async throws -> DraftRecord {
        let accountID = account.id
        let local = try persistence.prepareDraftUpdate(accountID: accountID, request: draft)
        guard let gmailDraftID = local.gmailDraftID else {
            return local
        }
        do {
            let built = try buildDraftMIME(local, account: account)
            let envelope = try await draftService(for: account).replaceDraft(
                gmailDraftID, raw: built.rawBase64URL, threadID: local.threadID,
                accountID: account.id, store: persistence
            )
            return try persistence.markDraftSynced(
                accountID: accountID,
                draftID: local.draftID,
                gmailDraftID: envelope.id,
                threadID: envelope.message?.threadId
            )
        } catch is GmailServiceError {
            return local
        } catch is CancellationError {
            return local
        }
    }

    func deleteDraft(id: String) async throws {
        guard let account = try activeAccount() else {
            return
        }
        let key = DraftAutosaveKey(accountID: account.id, draftID: id)
        _ = await draftAutosaveCoordinator.fenceActiveDraft(key, reason: .delete)
        try persistence.tombstoneDraft(accountID: account.id, draftID: id)
        if account.isMicrosoft {
            try persistence.completeDraftTerminalRecovery(accountID: account.id, draftID: id,
                                                           deleteDisposition: .remoteAlreadyAbsent)
            try outgoingAttachmentStore.removeDraft(accountID: account.id, draftID: id)
            return
        }
        do {
            try await draftAutosaveCoordinator.performDirectOperation(for: key) {
                try await self.withAccountWork(account) {
                    guard let draft = try self.persistence.draftForRecovery(
                        accountID: account.id,
                        draftID: id
                    ) else { return }
                    try await Self.recoverTerminalDraft(
                        draft,
                        account: account,
                        service: try self.draftService(for: account),
                        persistence: self.persistence,
                        outgoingAttachmentStore: self.outgoingAttachmentStore,
                        now: self.now()
                    )
                }
            }
        } catch {
            // The local terminal boundary is the user-visible success. The
            // durable row remains available for bounded heartbeat cleanup.
        }
    }

    func deleteDraft(
        id: String,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeDraftDeletionResult {
        let account = try explicitAccount(id: accountID)
        let key = DraftAutosaveKey(accountID: accountID, draftID: id)
        _ = await draftAutosaveCoordinator.fenceActiveDraft(key, reason: .delete)
        let coordinated = persistence.hasInProgressMailOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: "deleteDraft"
        )
        let preparation = try persistence.prepareDraftDelete(
            accountID: accountID,
            draftID: id,
            requestID: requestID
        )
        do {
            return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
                try await self.withAccountWork(account) {
                    guard let draft = try self.persistence.draftForRecovery(
                        accountID: accountID,
                        draftID: id
                    ) else {
                        throw SwiftMailExplicitOperationError.resourceNotFound
                    }
                    let disposition: MailOperationDeleteDraftDisposition = account.isMicrosoft
                        ? .remoteAlreadyAbsent : try await Self.cleanTerminalDraftsRemotely(
                        draft,
                        account: account,
                        service: try self.draftService(for: account),
                        persistence: self.persistence,
                        now: self.now()
                    )
                    if !coordinated {
                        try self.persistence.completeDraftTerminalRecovery(
                            accountID: accountID,
                            draftID: id,
                            deleteDisposition: disposition
                        )
                        try? self.outgoingAttachmentStore.removeDraft(
                            accountID: accountID,
                            draftID: id
                        )
                    }
                    if preparation == .localTombstoned {
                        return .localTombstoned
                    }
                    return disposition == .remoteDeleted ? .remoteDeleted : .remoteAlreadyAbsent
                }
            }
        } catch is CancellationError {
            throw NativeDraftDeletionError.cancelled
        } catch {
            throw NativeDraftDeletionError.transient
        }
    }
}
