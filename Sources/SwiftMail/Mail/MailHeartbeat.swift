// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func start() async throws {
        scheduleAttachmentCachePrune()
        try persistence.performLaunchRecovery()
        do {
            try await reconcilePendingOutgoingAttachmentAccountCleanup()
        } catch {
            AppLog.send.error("outgoing attachment account cleanup recovery failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        for account in try persistence.accounts() {
            do { try await syncEngine.replayPendingNotices(accountID: account.id) }
            catch { AppLog.sync.error("Could not restore pending notifications") }
            do {
                try reconcilePendingOutgoingDraftCleanup(account: account)
            } catch {
                AppLog.send.error("outgoing draft cleanup recovery failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        for id in try persistence.resetRunningActionsToPending() {
            var event = EngineEvent(kind: .actionRejected, accountID: id, threadID: nil, newCount: nil)
            event.rejectedActionKind = .send
            emitEvent(event)
        }
        if let queue = actionQueue as? NativeActionQueue {
            await queue.schedulePendingActions(accounts: try persistence.accounts()) { [weak self] id in
                guard let self, !(await self.syncScheduler.isPaused(accountID: id)),
                      let account = try? self.explicitAccount(id: id) else { return }
                // A removal fences new work and waits for any in-flight lease.
                try? await self.withAccountWork(account) {
                    await self.actionQueue.drainReadyActions(account: account)
                }
            }
        }
        scheduleContactIndexBackfill()
        scheduleProjectionAndRecoveryMaintenance()
        await syncScheduler.start(accountsProvider: { [weak self] in
            guard let self else { return [] }
            return try self.persistence.accounts()
        }, idle: gmailIdle, calendar: { [weak self] id, interval, discover in
            guard let self else { throw CancellationError() }
            return try await self.refreshCalendar(id, interval: interval, discover: discover)
        }) { [weak self] account in
            guard let self else { throw CancellationError() }
            try await self.mailHeartbeat(account)
        }
    }

    private func mailHeartbeat(_ account: Account) async throws {
        // Per-tick heartbeat, in load-bearing order: pending local
        // mutations must reach Gmail before sync pulls state, or sync
        // re-imports the pre-action server state. Expired snoozes are
        // woken between drain and sync so their re-added INBOX label
        // lands before sync re-reads labels. A snooze-sweep failure
        // must never cost the user their mail sync.
        await actionQueue.drainReadyActions(account: account)
        _ = await scheduleDraftRecoveryHeartbeat(accountID: account.id)
        do {
            try await unsnoozeExpired(account: account)
        } catch {
            if !(error is CancellationError) {
                AppLog.sync.error("expired snooze sweep failed for \(account.email, privacy: .private(mask: .hash)): \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        var syncCompleted = false
        do {
            if account.isMicrosoft, let graph = gmailServiceFactory(account) as? MicrosoftGraph {
                let more = try await withAccountWork(account) {
                    try await GraphMailJob(graph: graph, db: persistence, emit: emitEvent).run()
                }
                if more { await syncScheduler.continueRepair(account.id) }
            } else {
                try await syncEngine.sync(account: account)
            }
            if try persistence.metaValue(accountID: account.id, key: NativeMailSyncEngine.historyRepairKey) != nil {
                await syncScheduler.continueRepair(account.id)
            }
            syncCompleted = true
        } catch GmailServiceError.reauthRequired(let email) {
            guard email == account.email else {
                throw GmailServiceError.reauthRequired(email)
            }
            // This closure is executing inside `currentRun`; the external
            // pause API intentionally awaits that task and would self-lock.
            await syncScheduler.pauseFromCurrentRun(accountID: account.id)
            emitEvent(EngineEvent(
                kind: .reauthRequired,
                accountID: account.id,
                threadID: nil,
                newCount: nil
            ))
        }
        if syncCompleted {
            do {
                try await processDueFollowUpReminders(account: account, now: now())
            } catch {
                if !(error is CancellationError) {
                    AppLog.sync.error(
                        "follow-up reminder sweep failed for \(account.email, privacy: .private(mask: .hash)): \(String(describing: type(of: error)), privacy: .public)"
                    )
                }
            }
        }
    }

    /// Queues a bounded draft-recovery page on the coordinator's per-key
    /// drains. This method intentionally completes before any Gmail request
    /// finishes so draft repair cannot delay the normal mailbox heartbeat.
    @discardableResult
    func scheduleDraftRecoveryHeartbeat(accountID: String) async -> Int {
        guard let account = try? explicitAccount(id: accountID), !account.isMicrosoft else { return 0 }
        let persistence = persistence
        return await draftAutosaveCoordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            limit: 20,
            loadBatch: { accountID, cursor, limit in
                try persistence.draftRecoveryBatch(
                    accountID: accountID,
                    after: cursor,
                    limit: limit
                )
            },
            recoverSelected: { [weak self] token in
                let key = token.key
                guard let self, key.accountID == account.id else { return }
                try await self.withAccountWork(account) {
                    guard let draft = try self.persistence.draftForRecovery(
                        accountID: key.accountID,
                        draftID: key.draftID
                    ), DraftRecoveryKind(draft) == token.kind else { return }
                    let service = try self.draftService(for: account)
                    guard await self.draftAutosaveCoordinator.validateRecoveryExecution(
                        token,
                        currentKind: DraftRecoveryKind(draft)
                    ) else { return }
                    if draft.syncState == .tombstoned
                        || draft.syncState == .deletePending {
                        try await Self.recoverTerminalDraft(
                            draft,
                            account: account,
                            service: service,
                            persistence: self.persistence,
                            outgoingAttachmentStore: self.outgoingAttachmentStore
                        )
                    } else if [DraftSyncState.creating, .createUncertain, .dirty].contains(
                        draft.syncState
                    ) {
                        _ = try await Self.synchronizeDraftRemote(
                            key: key,
                            account: account,
                            persistence: self.persistence,
                            gmailServiceFactory: self.gmailServiceFactory,
                            draftService: service,
                            outgoingAttachmentStore: self.outgoingAttachmentStore,
                            requestID: UUID(),
                            now: self.now(),
                            clock: self.now
                        )
                    }
                }
            }
        )
    }
}
