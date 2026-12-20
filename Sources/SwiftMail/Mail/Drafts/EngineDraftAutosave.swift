// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool = false
    ) async -> DraftAutosaveBeginResult {
        guard !draftID.isEmpty,
              (try? explicitAccount(id: accountID)) != nil else { return .unavailable }
        return await draftAutosaveCoordinator.begin(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        )
    }

    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        await draftAutosaveCoordinator.stage(snapshot, in: session)
    }

    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus> {
        await draftAutosaveCoordinator.observeStatus(for: session)
    }

    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult {
        await draftAutosaveCoordinator.flushLocal(session)
    }

    func fenceDraftAutosaves(accountID: String) async {
        await draftAutosaveCoordinator.fenceAccount(accountID)
    }

    func requestDraftLifecycleFlush() async {
        _ = await draftAutosaveCoordinator.requestLifecycleLocalFlush()
    }

    func updateMailConnectivity(online: Bool?, sleeping: Bool?) async {
        await syncScheduler.connectivity(online: online, sleeping: sleeping)
    }

    func requestReconnectSync() async {
        do { try await syncScheduler.triggerNow() }
        catch is CancellationError { }
        catch { AppLog.sync.error("Reconnect sync failed") }
    }

    func requestDraftWakeRecovery() async {
        await requestReconnectSync()
        guard let accounts = try? persistence.accounts() else { return }
        for account in accounts {
            _ = await scheduleDraftRecoveryHeartbeat(accountID: account.id)
        }
    }

    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        await draftAutosaveCoordinator.prepareForSend(snapshot, in: session)
    }

    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool {
        let fenceReason: DraftAutosaveFenceReason = reason == .send ? .send : .delete
        return await draftAutosaveCoordinator.fence(session, reason: fenceReason)
    }

    func saveDraft(_ draft: DraftSaveRequest) async throws -> DraftRecord {
        guard let account = try activeAccount() else {
            throw GmailServiceError.missingAccount
        }
        let key = DraftAutosaveKey(accountID: account.id, draftID: draft.draftID)
        return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
            try await self.withAccountWork(account) {
                try await self.saveDraft(draft, account: account)
            }
        }
    }

    private func saveDraft(_ draft: DraftSaveRequest, account: Account) async throws -> DraftRecord {
        if let existing = try persistence.draft(accountID: account.id, draftID: draft.draftID),
            existing.syncState == .creating || existing.syncState == .createUncertain
        {
            return try persistence.stageDraftSnapshot(
                accountID: account.id,
                request: draft,
                now: now()
            )
        }
        let local = try persistence.upsertDraft(
            accountID: account.id,
            request: draft,
            syncState: .dirty
        )
        guard local.syncState != .deletePending else {
            return local
        }
        do {
            return try await syncDraft(id: local.draftID, account: account)
        } catch {
            if !(error is CancellationError) {
                AppLog.sync.error("draft sync failed; keeping local draft: \(String(describing: type(of: error)), privacy: .public)")
            }
            return try persistence.draft(accountID: account.id, draftID: local.draftID) ?? local
        }
    }

    func draft(id: String) async throws -> DraftRecord? {
        guard let account = try activeAccount() else {
            return nil
        }
        return try persistence.draft(accountID: account.id, draftID: id)
    }

    func draft(id: String, accountID: String) async throws -> DraftRecord? {
        _ = try explicitAccount(id: accountID)
        return try persistence.draft(accountID: accountID, draftID: id)
    }
}
