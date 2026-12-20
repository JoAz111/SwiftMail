// SPDX-License-Identifier: MIT

import Foundation

extension DraftAutosaveCoordinator {
    func scheduleLocalTimer(
        for key: DraftAutosaveKey,
        generation: UInt64,
        deadline: Int64
    ) {
        guard var state = states[key],
              state.generation == generation,
              state.barrier == nil else { return }
        let scheduler = scheduler
        let task = Task { [weak self] in
            do {
                try await scheduler.sleep(untilMilliseconds: deadline)
            } catch {
                return
            }
            await self?.localTimerFired(for: key, generation: generation, deadline: deadline)
        }
        state.localTimer = PendingTimer(deadline: deadline, task: task)
        states[key] = state
    }

    func scheduleRemoteTimer(
        for key: DraftAutosaveKey,
        generation: UInt64,
        deadline: Int64
    ) {
        guard var state = states[key],
              state.generation == generation,
              state.barrier == nil else { return }
        let scheduler = scheduler
        let task = Task { [weak self] in
            do {
                try await scheduler.sleep(untilMilliseconds: deadline)
            } catch {
                return
            }
            await self?.remoteTimerFired(for: key, generation: generation, deadline: deadline)
        }
        state.remoteTimer = PendingTimer(deadline: deadline, task: task)
        states[key] = state
    }

    private func localTimerFired(
        for key: DraftAutosaveKey,
        generation: UInt64,
        deadline: Int64
    ) async {
        guard var state = states[key],
              state.generation == generation,
              state.barrier == nil,
              state.localTimer?.deadline == deadline
        else { return }
        state.localTimer = nil
        states[key] = state
        await startLocalIfNeeded(for: key, scheduledDeadline: deadline)
    }

    func startLocalIfNeeded(
        for key: DraftAutosaveKey,
        scheduledDeadline: Int64? = nil
    ) async {
        let startedAt = await scheduler.nowMilliseconds()
        guard var state = states[key],
              state.barrier == nil || state.immediateLocalSequence != nil,
              !hasDirectOperationDemand(for: key),
              state.localTimer == nil || state.immediateLocalSequence != nil,
              state.localFlight == nil,
              let staged = state.staged,
              staged.sequence > state.localDurableSequence
        else { return }

        nextOperationToken &+= 1
        let flight = LocalFlight(
            token: nextOperationToken,
            staged: staged,
            scheduledDeadlineMilliseconds: scheduledDeadline ?? startedAt,
            startedAtMilliseconds: startedAt
        )
        if state.immediateLocalSequence != nil {
            state.localTimer?.task.cancel()
            state.localTimer = nil
        }
        if let immediateLocalSequence = state.immediateLocalSequence,
           staged.sequence >= immediateLocalSequence {
            state.immediateLocalSequence = nil
        }
        state.localFlight = flight
        states[key] = state
        let persistLocal = persistLocal
        Task { [weak self] in
            do {
                try await persistLocal(key, staged.value)
                await self?.localFinished(for: key, flight: flight, succeeded: true)
            } catch {
                await self?.localFinished(for: key, flight: flight, succeeded: false)
            }
        }
    }

    private func localFinished(
        for key: DraftAutosaveKey,
        flight: LocalFlight,
        succeeded: Bool
    ) async {
        let completedAt = await scheduler.nowMilliseconds()
        guard var state = states[key], state.localFlight?.token == flight.token else { return }
        let wasRecoveryPending = state.localRecoveryPending
        state.localFlight = nil
        if succeeded {
            state.localDurableSequence = max(state.localDurableSequence, flight.staged.sequence)
            state.localRecoveryPending = false
        } else {
            state.localRecoveryPending = true
        }
        states[key] = state
        await publishAccountDurabilityIfChanged(accountID: key.accountID)
        resolveLocalFlushWaiters(
            for: key,
            completedSequence: flight.staged.sequence,
            durableSequence: state.localDurableSequence,
            succeeded: succeeded
        )
        if succeeded, wasRecoveryPending {
            publishStatus(.localSaveRecovered, for: key)
        } else if !succeeded, !wasRecoveryPending {
            publishStatus(.localSaveFailed, for: key)
        }
        let measurement = DraftAutosaveLocalMeasurement(
            scheduledDeadlineMilliseconds: flight.scheduledDeadlineMilliseconds,
            startedAtMilliseconds: flight.startedAtMilliseconds,
            completedAtMilliseconds: completedAt,
            succeeded: succeeded
        )
        let publishLocalMeasurement = publishLocalMeasurement
        Task {
            await publishLocalMeasurement(measurement)
        }

        if succeeded,
           let staged = state.staged,
           staged.sequence > state.localDurableSequence,
           state.localTimer == nil,
           state.barrier == nil,
           state.immediateLocalSequence == nil,
           !hasDirectOperationDemand(for: key) {
            scheduleLocalTimer(
                for: key,
                generation: state.generation,
                deadline: completedAt
            )
        }
        if resumeDirectOperationIfPossible(for: key) { return }
        if startPendingRecoveryIfPossible(for: key) { return }
        if states[key]?.immediateLocalSequence != nil {
            await startLocalIfNeeded(for: key)
        }
        await startRemoteIfPossible(for: key)
    }

    private func publishAccountDurabilityIfChanged(accountID: String) async {
        let isDegraded = states.contains { key, state in
            key.accountID == accountID && state.localRecoveryPending
        }
        let wasDegraded = degradedAccountIDs.contains(accountID)
        guard isDegraded != wasDegraded else { return }
        if isDegraded {
            degradedAccountIDs.insert(accountID)
        } else {
            degradedAccountIDs.remove(accountID)
        }
        await publishAccountDurability(accountID, isDegraded)
    }

    private func resolveLocalFlushWaiters(
        for key: DraftAutosaveKey,
        completedSequence: UInt64,
        durableSequence: UInt64,
        succeeded: Bool
    ) {
        guard var waiters = localFlushWaiters[key] else { return }
        let resolved = waiters.filter { _, waiter in
            succeeded
                ? waiter.sequence <= durableSequence
                : waiter.sequence <= completedSequence
        }
        for (id, waiter) in resolved {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume(returning: succeeded
                ? .durable(sequence: waiter.sequence)
                : .failed(sequence: waiter.sequence))
        }
        localFlushWaiters[key] = waiters.isEmpty ? nil : waiters
    }

    private func remoteTimerFired(
        for key: DraftAutosaveKey,
        generation: UInt64,
        deadline: Int64
    ) async {
        guard var state = states[key],
              state.generation == generation,
              state.barrier == nil,
              state.remoteTimer?.deadline == deadline,
              state.remoteDeadline == deadline
        else { return }
        state.remoteTimer = nil
        state.remoteRequested = true
        states[key] = state

        if let staged = state.staged,
           staged.sequence > state.localDurableSequence,
           state.localFlight == nil,
           !state.localRecoveryPending {
            await startLocalIfNeeded(for: key)
        }
        await startRemoteIfPossible(for: key)
    }

    func startRemoteIfPossible(for key: DraftAutosaveKey) async {
        let now = await scheduler.nowMilliseconds()
        guard var state = states[key],
              state.barrier == nil,
              !hasDirectOperationDemand(for: key),
              state.activeSessionID != nil,
              state.remoteFlight == nil,
              state.remoteRequested,
              let deadline = state.remoteDeadline,
              deadline <= now,
              let staged = state.staged,
              staged.sequence <= state.localDurableSequence
        else { return }

        nextOperationToken &+= 1
        let flight = RemoteFlight(
            token: nextOperationToken,
            generation: state.generation,
            staged: staged
        )
        state.remoteFlight = flight
        state.remoteRequested = false
        states[key] = state
        let synchronizeRemote = synchronizeRemote
        Task { [weak self] in
            do {
                try await synchronizeRemote(key, staged.value)
                await self?.remoteFinished(for: key, flight: flight, succeeded: true)
            } catch {
                await self?.remoteFinished(for: key, flight: flight, succeeded: false)
            }
        }
    }

    private func remoteFinished(
        for key: DraftAutosaveKey,
        flight: RemoteFlight,
        succeeded: Bool
    ) async {
        guard var state = states[key], state.remoteFlight?.token == flight.token else { return }
        state.remoteFlight = nil
        if state.generation == flight.generation, state.barrier == nil {
            publishStatus(.remoteSave(succeeded), for: key)
        }
        if succeeded,
           state.generation == flight.generation,
           state.barrier == nil {
            state.remotelySynchronizedSequence = max(
                state.remotelySynchronizedSequence,
                flight.staged.sequence
            )
        }
        states[key] = state
        if succeeded,
           let demand = pendingRecoveryDemands[key],
           demand.kind == .ordinary,
           demand.generation == flight.generation {
            pendingRecoveryDemands.removeValue(forKey: key)
        }
        if resumeDirectOperationIfPossible(for: key) { return }
        if startPendingRecoveryIfPossible(for: key) { return }
        await startRemoteIfPossible(for: key)
    }

    func adding(_ delta: Int64, to value: Int64) -> Int64 {
        let result = value.addingReportingOverflow(delta)
        return result.overflow ? Int64.max : result.partialValue
    }
}
