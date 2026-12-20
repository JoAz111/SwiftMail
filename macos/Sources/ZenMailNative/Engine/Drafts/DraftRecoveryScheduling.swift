// SPDX-License-Identifier: MIT

import Foundation

extension DraftAutosaveCoordinator {
    /// Schedules one bounded account-local recovery page and deliberately
    /// returns before any Gmail continuation completes. The cursor advances
    /// over every scanned row, even when its recovery later fails or the key
    /// is already active, so one bad draft cannot monopolize a heartbeat.
    @discardableResult
    func scheduleRecoveryHeartbeat(
        accountID: String,
        limit: Int = 20,
        loadBatch: LoadRecoveryBatch,
        recover: @escaping RecoverDraft
    ) -> Int {
        scheduleRecoveryHeartbeat(
            accountID: accountID,
            limit: limit,
            loadBatch: loadBatch,
            recoverSelected: { token in try await recover(token.key) }
        )
    }

    @discardableResult
    func scheduleRecoveryHeartbeat(
        accountID: String,
        limit: Int = 20,
        loadBatch: LoadRecoveryBatch,
        recoverSelected: @escaping RecoverSelectedDraft
    ) -> Int {
        guard limit > 0 else { return 0 }
        let boundedLimit = min(limit, 20)
        let previousCursor = recoveryCursors[accountID]
        let loaded: [DraftRecord]
        do {
            let next = try loadBatch(accountID, previousCursor, boundedLimit)
            if next.isEmpty, previousCursor != nil {
                recoveryCursors[accountID] = nil
                loaded = try loadBatch(accountID, nil, boundedLimit)
            } else {
                loaded = next
            }
        } catch {
            return 0
        }

        var scheduled = 0
        for draft in loaded.prefix(boundedLimit) {
            recoveryCursors[accountID] = DraftRecoveryCursor(draft)
            let key = DraftAutosaveKey(accountID: accountID, draftID: draft.draftID)
            let state = states[key]
            let demand = RecoveryDemand(
                token: DraftRecoveryExecutionToken(
                    key: key,
                    kind: DraftRecoveryKind(draft),
                    generation: state?.generation,
                    barrier: state?.barrier
                ),
                recover: recoverSelected
            )
            guard isRecoveryDemandValid(demand, for: key) else { continue }
            if let active = activeRecoveryDemands[key] {
                if isRecoveryDemandValid(active, for: key), active.kind == demand.kind {
                    continue
                }
                mergePendingRecoveryDemand(demand, for: key)
                continue
            }
            if pendingRecoveryDemands[key] != nil {
                mergePendingRecoveryDemand(demand, for: key)
                _ = startPendingRecoveryIfPossible(for: key)
                continue
            }
            guard !isRecoveryKeyActive(key) else {
                pendingRecoveryDemands[key] = demand
                _ = startPendingRecoveryIfPossible(for: key)
                continue
            }
            scheduled += 1
            startRecovery(for: key, demand: demand)
        }
        return scheduled
    }

    private func isRecoveryKeyActive(_ key: DraftAutosaveKey) -> Bool {
        if activeRecoveryDemands[key] != nil
            || pendingRecoveryDemands[key] != nil
            || directOperationOwners[key] != nil
            || !(directOperationWaiters[key]?.isEmpty ?? true) {
            return true
        }
        guard let state = states[key] else { return false }
        return state.activeSessionID != nil
            || state.localTimer != nil
            || state.remoteTimer != nil
            || state.localFlight != nil
            || state.remoteFlight != nil
            || state.localRecoveryPending
            || (state.staged?.sequence ?? 0) > state.localDurableSequence
    }

    private func mergePendingRecoveryDemand(
        _ demand: RecoveryDemand,
        for key: DraftAutosaveKey
    ) {
        if let existing = pendingRecoveryDemands[key],
           isRecoveryDemandValid(existing, for: key) {
            if existing.kind == demand.kind
                || existing.kind.isTerminal && !demand.kind.isTerminal {
                return
            }
        }
        pendingRecoveryDemands[key] = demand
    }

    private func isRecoveryDemandValid(
        _ demand: RecoveryDemand,
        for key: DraftAutosaveKey
    ) -> Bool {
        guard demand.token.key == key else { return false }
        guard let state = states[key] else {
            return demand.generation == nil && demand.token.barrier == nil
        }
        guard let generation = demand.generation,
              generation == state.generation,
              demand.token.barrier == state.barrier else { return false }
        switch demand.token.barrier {
        case .send:
            return demand.kind == .tombstoned
        case .delete:
            return demand.kind == .tombstoned || demand.kind == .deletePending
        case .accountSwitch, nil:
            return true
        }
    }

    func validateRecoveryExecution(
        _ token: DraftRecoveryExecutionToken,
        currentKind: DraftRecoveryKind
    ) -> Bool {
        guard token.kind == currentKind,
              let demand = activeRecoveryDemands[token.key],
              demand.token == token,
              isRecoveryDemandValid(demand, for: token.key)
        else { return false }
        return isRecoveryReady(for: token.key)
    }

    private func isRecoveryReady(for key: DraftAutosaveKey) -> Bool {
        guard let state = states[key] else { return true }
        return state.localFlight == nil
            && state.remoteFlight == nil
            && !state.localRecoveryPending
            && (state.staged?.sequence ?? 0) <= state.localDurableSequence
    }

    private func startRecovery(for key: DraftAutosaveKey, demand: RecoveryDemand) {
        guard activeRecoveryDemands[key] == nil else {
            mergePendingRecoveryDemand(demand, for: key)
            return
        }
        activeRecoveryDemands[key] = demand
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.performDirectOperation(for: key) {
                    guard await self.prepareRecoveryExecution(demand, for: key) else {
                        return
                    }
                    try await demand.recover(demand.token)
                }
            } catch {
                // Durable state remains the retry source. The cursor has
                // already advanced so this failure cannot starve the page.
            }
            await self.finishRecovery(for: key)
        }
    }

    @discardableResult
    func startPendingRecoveryIfPossible(for key: DraftAutosaveKey) -> Bool {
        guard let demand = pendingRecoveryDemands[key],
              activeRecoveryDemands[key] == nil,
              directOperationOwners[key] == nil,
              directOperationWaiters[key]?.isEmpty ?? true
        else { return false }
        guard isRecoveryDemandValid(demand, for: key) else {
            pendingRecoveryDemands.removeValue(forKey: key)
            return false
        }
        if let state = states[key] {
            guard state.localFlight == nil,
                  state.remoteFlight == nil,
                  !state.localRecoveryPending,
                  (state.staged?.sequence ?? 0) <= state.localDurableSequence
            else { return false }
        }
        pendingRecoveryDemands.removeValue(forKey: key)
        startRecovery(for: key, demand: demand)
        return true
    }

    /// Revalidates the captured generation immediately after direct-operation
    /// acquisition, then consumes equivalent timer work before Gmail begins.
    private func prepareRecoveryExecution(
        _ demand: RecoveryDemand,
        for key: DraftAutosaveKey
    ) -> Bool {
        guard isRecoveryDemandValid(demand, for: key),
              isRecoveryReady(for: key) else { return false }
        if var state = states[key] {
            state.remoteTimer?.task.cancel()
            state.remoteTimer = nil
            state.remoteDeadline = nil
            state.remoteRequested = false
            states[key] = state
        }
        return true
    }

    private func finishRecovery(for key: DraftAutosaveKey) async {
        activeRecoveryDemands.removeValue(forKey: key)
        if startPendingRecoveryIfPossible(for: key) { return }
        await startLocalIfNeeded(for: key)
        await startRemoteIfPossible(for: key)
    }
}
