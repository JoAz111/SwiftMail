// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func scheduleAttachmentCachePrune() {
        let store = attachmentFileStore
        let cutoff = now().addingTimeInterval(-30 * 86_400)
        Task.detached(priority: .utility) {
            do {
                try store.pruneCache(olderThan: cutoff)
            } catch {
                AppLog.sync.error(
                    "attachment cache prune failed: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

    func scheduleContactIndexBackfill() {
        let persistence = persistence
        Task.detached(priority: .utility) {
            let processInfo = ProcessInfo.processInfo
            guard !processInfo.isLowPowerModeEnabled else { return }
            switch processInfo.thermalState {
            case .serious, .critical:
                return
            case .nominal, .fair:
                break
            @unknown default:
                return
            }
            do {
                for account in try persistence.accounts() {
                    try persistence.backfillContactIndexIfNeeded(accountID: account.id)
                    await Task.yield()
                }
            } catch {
                AppLog.sync.error("contact index backfill failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Projection migrations and recovery scans are local/repair work, not a
    /// reason to wake the Gmail heartbeat every few seconds. Run them at utility
    /// priority in bounded passes and let user-triggered action APIs retain the
    /// immediate network path.
    func scheduleProjectionAndRecoveryMaintenance() {
        let persistence = persistence
        let gmailServiceFactory = gmailServiceFactory
        let outgoingAttachmentStore = outgoingAttachmentStore
        let emitEvent = emitEvent
        Task.detached(priority: .utility) { [weak self] in
            do {
                guard let self else { return }
                var legacyInboxRepairState = LegacyInboxProjectionRepairState.needsWork
                while !Task.isCancelled {
                    let processInfo = ProcessInfo.processInfo
                    guard !processInfo.isLowPowerModeEnabled else { return }
                    switch processInfo.thermalState {
                    case .serious, .critical:
                        return
                    case .nominal, .fair:
                        break
                    @unknown default:
                        return
                    }
                    if case .needsWork = legacyInboxRepairState {
                        legacyInboxRepairState = await self.reconcileLegacyInboxProjectionRepair()
                    }
                    // Avoid a utility-loop retry storm while Gmail is offline.
                    // A later launch/background-maintenance pass retries the
                    // untouched compatibility cursor before any index work.
                    if legacyInboxRepairState == .deferred { break }
                    let projectionComplete = try persistence.advanceThreadProjectionMigration()
                    let mailboxIndexProgress: MailboxIndexMigrationProgress
                    if legacyInboxRepairState == .complete {
                        mailboxIndexProgress = try persistence.advanceMailboxIndexMigrationProgress()
                    } else {
                        // Cached INBOX labels are ambiguous until Gmail has
                        // reconciled every legacy candidate. Do not let a
                        // local index backfill expose them while offline.
                        mailboxIndexProgress = MailboxIndexMigrationProgress(
                            isComplete: false,
                            hasProtectedRows: false
                        )
                    }
                    if projectionComplete,
                       legacyInboxRepairState == .complete,
                       mailboxIndexProgress.isComplete {
                        break
                    }
                    if legacyInboxRepairState == .complete,
                       mailboxIndexProgress.hasProtectedRows {
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50), tolerance: .milliseconds(25))
                }
                for account in try persistence.accounts() {
                    try self.reconcilePendingOutgoingDraftCleanup(account: account)
                    try await NativeSendService(
                        persistence: persistence,
                        gmailServiceFactory: gmailServiceFactory,
                        attachmentStagingStore: outgoingAttachmentStore,
                        onEvent: emitEvent
                    ).reconcilePendingSentMessages(account: account)
                }
            } catch {
                if !(error is CancellationError) {
                    AppLog.sync.error("utility recovery maintenance failed: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
    }

    /// Reconciles one bounded compatibility page against Gmail's current
    /// metadata. The marker remains untouched on any unknown/offline response;
    /// persistence advances it only in the final conditional apply transaction.
    private func reconcileLegacyInboxProjectionRepair() async -> LegacyInboxProjectionRepairState {
        do {
            let batch = try persistence.legacyInboxProjectionRepairBatch()
            guard !batch.isComplete else { return .complete }
            guard !batch.candidates.isEmpty else { return .deferred }
            let accountsByID = Dictionary(
                uniqueKeysWithValues: try persistence.accounts().map { ($0.id, $0) }
            )
            var remoteStates = [LegacyInboxProjectionRemoteState]()
            remoteStates.reserveCapacity(batch.candidates.count)
            for candidate in batch.candidates {
                guard let account = accountsByID[candidate.accountID] else {
                    // A removed account no longer has a remote source to
                    // reconcile. Treat the residual cache row as missing.
                    remoteStates.append(.missing)
                    continue
                }
                do {
                    let state = try await withAccountWork(account) {
                        try await self.syncEngine.legacyInboxProjectionRemoteState(
                            threadID: candidate.threadID,
                            account: account
                        )
                    }
                    remoteStates.append(state)
                } catch let error as SwiftMailExplicitOperationError
                    where error == .accountNotFound {
                    remoteStates.append(.missing)
                }
            }

            let result = try persistence.applyLegacyInboxProjectionRepairBatch(
                batch,
                remoteStates: remoteStates
            )
            for thread in result.updatedThreads {
                emitEvent(EngineEvent(
                    kind: .emailUpdated,
                    accountID: thread.accountID,
                    threadID: thread.threadID,
                    newCount: nil
                ))
            }
            return result.didAdvanceCursor ? .needsWork : .deferred
        } catch is CancellationError {
            return .deferred
        } catch {
            AppLog.sync.error(
                "legacy inbox projection reconciliation deferred: \(String(describing: type(of: error)), privacy: .public)"
            )
            return .deferred
        }
    }

    func performBackgroundMaintenance() async {
        let store = attachmentFileStore
        let cutoff = now().addingTimeInterval(-30 * 86_400)
        do {
            try store.pruneCache(olderThan: cutoff)
        } catch {
            AppLog.sync.error("background attachment maintenance failed")
        }

        // Finished actions stay a week for status reads and receipts; the batch delete is bounded,
        // so it runs even when the heavier maintenance below defers.
        let actionCutoff = now().addingTimeInterval(-7 * 86_400)
        do {
            for account in try persistence.accounts() {
                try persistence.pruneFinishedUserActions(accountID: account.id, olderThan: actionCutoff)
            }
        } catch {
            AppLog.sync.error("background action pruning failed")
        }

        let processInfo = ProcessInfo.processInfo
        guard BackgroundMaintenanceEligibility.shouldRun(
            isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled,
            thermalState: processInfo.thermalState
        ) else { return }
        do {
            let legacyInboxRepairState = await reconcileLegacyInboxProjectionRepair()
            for account in try persistence.accounts() {
                try persistence.backfillContactIndexIfNeeded(accountID: account.id)
                _ = try persistence.advanceThreadProjectionMigration()
                if legacyInboxRepairState == .complete {
                    _ = try persistence.advanceMailboxIndexMigrationProgress()
                }
                try reconcilePendingOutgoingDraftCleanup(account: account)
                try await NativeSendService(
                    persistence: persistence,
                    gmailServiceFactory: gmailServiceFactory,
                    attachmentStagingStore: outgoingAttachmentStore,
                    onEvent: emitEvent
                ).reconcilePendingSentMessages(account: account)
            }
        } catch {
            AppLog.sync.error("background maintenance failed")
        }
    }
}
