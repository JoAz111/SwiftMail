// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func beginDraftAutosave(
        accountID explicitAccountID: Account.ID? = nil,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool = false
    ) async -> DraftAutosaveBeginResult {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID,
              !draftID.isEmpty else { return .unavailable }
        return await engine.beginDraftAutosave(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        )
    }

    @MainActor
    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        guard !isTutorialMode else { return false }
        return await engine.stageDraftAutosave(snapshot, in: session)
    }

    @MainActor
    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus> {
        await engine.observeDraftAutosaveStatus(for: session)
    }

    @MainActor
    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult {
        await engine.flushDraftAutosave(session)
    }

    @MainActor
    func fenceVisibleAccountDraftAutosaves() -> Task<Void, Never> {
        guard let accountID = visibleAccountID else { return Task {} }
        return Task {
            await engine.fenceDraftAutosaves(accountID: accountID)
        }
    }

    @MainActor
    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        guard !isTutorialMode else { return false }
        return await engine.prepareDraftAutosaveForSend(snapshot, in: session)
    }

    @MainActor
    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool {
        await engine.retireDraftAutosave(session, reason: reason)
    }

    @discardableResult
    @MainActor
    func saveDraft(
        _ draft: DraftSaveRequest,
        accountID explicitAccountID: Account.ID? = nil
    ) -> Task<MailOperationAdapterResult<MailOperationDraftResult>, Never> {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID
        else { return Task { .localFailure(.missingAccount) } }
        guard !draft.draftID.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let capturedDraft = draft
        let requestID = uuid()
        let key = DraftOperationKey(accountID: accountID, draftID: capturedDraft.draftID)
        return enqueueDraftOperation(key: key) { [weak self] in
            guard let self else { return .localFailure(.staleAccount) }
            if !self.knownDraftKeys.contains(key) {
                do {
                    if let persisted = try await self.engine.draft(
                        id: capturedDraft.draftID,
                        accountID: accountID
                    ), !persisted.requiresRemoteCreate {
                        self.knownDraftKeys.insert(key)
                    } else {
                        self.knownDraftKeys.remove(key)
                    }
                } catch {
                    return .localFailure(.unexpectedOutput)
                }
            }
            let operationID = self.knownDraftKeys.contains(key)
                ? "updateDraft"
                : "createDraft"
            let envelope = await self.execute(
                id: operationID,
                input: DraftOperationInput(
                    schemaVersion: 1, draftID: capturedDraft.draftID, mode: capturedDraft.mode,
                    threadID: capturedDraft.threadID,
                    replyToRFCMessageID: capturedDraft.replyToRFCMessageID, to: capturedDraft.to,
                    cc: capturedDraft.cc, bcc: capturedDraft.bcc, subject: capturedDraft.subject,
                    bodyHTML: capturedDraft.bodyHTML, attachments: capturedDraft.attachments
                ),
                accountID: accountID,
                requestID: requestID,
                scope: .draftWrite(accountID: accountID, draftIDs: [capturedDraft.draftID])
            )
            if case .success(_, .draft(let disposition, let syncState)) = envelope.outcome {
                self.knownDraftKeys.insert(key)
                guard self.visibleAccountID == accountID else { return .localFailure(.staleAccount) }
                return .success(
                    value: MailOperationDraftResult(disposition: disposition, syncState: syncState),
                    envelope: envelope
                )
            }
            guard self.visibleAccountID == accountID else { return .localFailure(.staleAccount) }
            if case .failure = envelope.outcome { return .executorFailure(envelope) }
            return .localFailure(.unexpectedOutput)
        }
    }

    @MainActor
    func restoreDraft(id: String, accountID explicitAccountID: Account.ID? = nil) async -> MailDraftRestoreResult {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID
        else { return .localFailure(.missingAccount) }
        guard !id.isEmpty else { return .localFailure(.emptyResource) }
        let key = DraftOperationKey(accountID: accountID, draftID: id)
        return await enqueueDraftOperation(key: key) { [weak self] in
            guard let self else { return .localFailure(.staleAccount) }
            do {
                let draft = try await self.engine.draft(id: id, accountID: accountID)
                if draft == nil || draft?.requiresRemoteCreate == true {
                    self.knownDraftKeys.remove(key)
                } else {
                    self.knownDraftKeys.insert(key)
                }
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .success(draft)
            } catch {
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .localFailure(.unexpectedOutput)
            }
        }.value
    }

    @MainActor
    func beginDraft(threadID: MailThread.ID) async -> Bool {
        guard !isTutorialMode,
              let accountID = visibleAccountID,
              !threadID.isEmpty
        else { return false }
        draftOpenToken &+= 1
        let openToken = draftOpenToken
        do {
            guard let draft = try await engine.draft(threadID: threadID, accountID: accountID),
                  draftOpenToken == openToken,
                  visibleAccountID == accountID
            else { return false }
            composePrefill = ComposePrefill(
                subject: draft.subject,
                bodyHTML: draft.bodyHTML,
                accountID: accountID,
                draftID: draft.draftID,
                draft: draft
            )
            knownDraftKeys.insert(DraftOperationKey(accountID: accountID, draftID: draft.draftID))
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    @MainActor
    func deleteDraftThread(
        threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationDeleteDraftDisposition>, Never> {
        guard !isTutorialMode,
              mailbox == .drafts,
              let accountID = visibleAccountID,
              !threadID.isEmpty,
              let removal = optimisticRemoval(of: threadID)
        else { return Task { .localFailure(.emptyResource) } }

        return Task { @MainActor in
            let draft: DraftRecord
            do {
                guard let resolved = try await self.engine.draft(
                    threadID: threadID,
                    accountID: accountID
                ) else {
                    self.restoreOptimisticRemoval(removal, accountID: accountID)
                    return .localFailure(.emptyResource)
                }
                draft = resolved
            } catch {
                self.restoreOptimisticRemoval(removal, accountID: accountID)
                return .localFailure(.unexpectedOutput)
            }
            let result = await self.deleteDraft(id: draft.draftID, accountID: accountID).value
            if case .success = result {
                return result
            }
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    @discardableResult
    @MainActor
    func deleteDraft(
        id: String,
        accountID explicitAccountID: Account.ID? = nil
    ) -> Task<MailOperationAdapterResult<MailOperationDeleteDraftDisposition>, Never> {
        guard !isTutorialMode,
              let accountID = explicitAccountID ?? visibleAccountID
        else { return Task { .localFailure(.missingAccount) } }
        guard !id.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let capturedID = id
        let requestID = uuid()
        let key = DraftOperationKey(accountID: accountID, draftID: capturedID)
        return enqueueDraftOperation(key: key) { [weak self] in
            guard let self else { return .localFailure(.staleAccount) }
            let envelope = await self.operations.executeDirectUserDelete(
                draftID: capturedID,
                accountID: accountID,
                requestID: requestID
            )
            if case .success(_, .deleteDraft(let disposition)) = envelope.outcome {
                self.knownDraftKeys.remove(key)
                guard self.visibleAccountID == accountID else {
                    return .localFailure(.staleAccount)
                }
                return .success(value: disposition, envelope: envelope)
            }
            guard self.visibleAccountID == accountID else {
                return .localFailure(.staleAccount)
            }
            if case .failure = envelope.outcome { return .executorFailure(envelope) }
            return .localFailure(.unexpectedOutput)
        }
    }
}
