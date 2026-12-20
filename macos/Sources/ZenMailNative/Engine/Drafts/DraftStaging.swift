// SPDX-License-Identifier: MIT

import Foundation

extension DraftAutosaveCoordinator {
    @discardableResult
    func stage(_ snapshot: DraftAutosaveSnapshot, in session: DraftAutosaveSession) async -> Bool {
        let now = await scheduler.nowMilliseconds()
        guard var state = activeState(for: session),
              snapshot.request.draftID == session.key.draftID,
              state.highestSessionRevision.map({ snapshot.revision > $0 }) ?? true
        else { return false }

        state.nextSequence &+= 1
        state.staged = StagedSnapshot(sequence: state.nextSequence, value: snapshot)
        state.highestSessionRevision = snapshot.revision
        let shouldScheduleLocal = state.localTimer == nil
        state.remoteTimer?.task.cancel()
        state.remoteTimer = nil
        state.remoteDeadline = adding(remoteDelayMilliseconds, to: now)
        state.remoteRequested = false
        states[session.key] = state

        if shouldScheduleLocal {
            scheduleLocalTimer(
                for: session.key,
                generation: session.generation,
                deadline: adding(localDelayMilliseconds, to: now)
            )
        }
        scheduleRemoteTimer(
            for: session.key,
            generation: session.generation,
            deadline: adding(remoteDelayMilliseconds, to: now)
        )
        return true
    }

    @discardableResult
    func flushLocal(_ session: DraftAutosaveSession) async -> DraftAutosaveLocalFlushResult {
        switch requestLocalFlush(for: session) {
        case .inactive:
            return .inactive
        case .noSnapshot:
            return .noSnapshot
        case .durable(let sequence):
            return .durable(sequence: sequence)
        case .pending(let sequence):
            let waiterID = UUID()
            return await withCheckedContinuation { continuation in
                localFlushWaiters[session.key, default: [:]][waiterID] = LocalFlushWaiter(
                    sequence: sequence,
                    continuation: continuation
                )
                Task {
                    await self.startLocalIfNeeded(for: session.key)
                }
            }
        }
    }

    private func requestLocalFlush(
        for session: DraftAutosaveSession
    ) -> LocalFlushRequest {
        guard let state = activeState(for: session) else { return .inactive }
        guard let staged = state.staged else { return .noSnapshot }
        if staged.sequence <= state.localDurableSequence {
            return .durable(sequence: staged.sequence)
        }
        state.localTimer?.task.cancel()
        var updated = state
        updated.localTimer = nil
        if staged.sequence > state.localDurableSequence,
           state.localFlight?.staged.sequence != staged.sequence {
            updated.immediateLocalSequence = max(
                updated.immediateLocalSequence ?? 0,
                staged.sequence
            )
        }
        states[session.key] = updated
        return .pending(sequence: staged.sequence)
    }

    private func requestLocalFlushWithoutAcknowledgement(
        _ session: DraftAutosaveSession
    ) async -> Bool {
        switch requestLocalFlush(for: session) {
        case .inactive, .noSnapshot:
            return false
        case .durable:
            return true
        case .pending:
            await startLocalIfNeeded(for: session.key)
            return true
        }
    }

    func observeStatus(for session: DraftAutosaveSession) -> AsyncStream<DraftAutosaveStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: DraftAutosaveStatus.self)
        guard let state = activeState(for: session) else {
            continuation.finish()
            return stream
        }
        let observerID = UUID()
        statusObservers[observerID] = StatusObserver(
            key: session.key,
            sessionID: session.sessionID,
            continuation: continuation
        )
        if state.localRecoveryPending {
            continuation.yield(.localSaveFailed)
        }
        continuation.onTermination = { [weak self] _ in
            Task {
                await self?.removeStatusObserver(observerID)
            }
        }
        return stream
    }

    func hasUnflushedChanges(_ accountID: String) -> Bool {
        states.contains { key, state in
            key.accountID == accountID && (state.staged?.sequence ?? 0) > state.localDurableSequence
        }
    }

    func fenceAccount(_ accountID: String) async {
        let sessions = states.compactMap { key, state -> DraftAutosaveSession? in
            guard key.accountID == accountID,
                  let sessionID = state.activeSessionID,
                  state.barrier == nil else { return nil }
            return DraftAutosaveSession(
                key: key,
                slot: state.slot,
                sessionID: sessionID,
                generation: state.generation
            )
        }
        for session in sessions {
            _ = await requestLocalFlushWithoutAcknowledgement(session)
            _ = fence(session, reason: .accountSwitch)
        }
    }

    /// Requests a bounded local-only flush for each active editor. Persistence
    /// runs in the coordinator's existing detached flights, so lifecycle and
    /// navigation callbacks never wait for disk or Gmail.
    @discardableResult
    func requestLifecycleLocalFlush() async -> Int {
        let sessions = states.compactMap { key, state -> DraftAutosaveSession? in
            guard let sessionID = state.activeSessionID,
                  state.barrier == nil else { return nil }
            return DraftAutosaveSession(
                key: key,
                slot: state.slot,
                sessionID: sessionID,
                generation: state.generation
            )
        }
        var requested = 0
        for session in sessions where await requestLocalFlushWithoutAcknowledgement(session) {
            requested += 1
        }
        return requested
    }

    func prepareForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        guard let state = activeState(for: session),
              snapshot.request.draftID == session.key.draftID else { return false }
        if state.highestSessionRevision == snapshot.revision {
            guard state.staged?.value == snapshot else { return false }
        } else {
            guard await stage(snapshot, in: session) else { return false }
        }
        guard activeState(for: session) != nil else { return false }
        _ = await requestLocalFlushWithoutAcknowledgement(session)
        return fence(session, reason: .send)
    }

    /// Captures the immutable send payload even when the view's ordinary
    /// change callback has not staged it yet. The returned transport hint is
    /// false whenever an older Gmail mutation may still be in flight.
    func prepareForSend(
        _ request: DraftSaveRequest,
        accountID: String
    ) async -> Bool {
        let key = DraftAutosaveKey(accountID: accountID, draftID: request.draftID)
        guard let state = states[key] else { return true }
        if state.barrier == .send {
            return state.sendAllowsKnownDraftTransport
        }
        guard let sessionID = state.activeSessionID,
              state.barrier == nil else { return false }
        let session = DraftAutosaveSession(
            key: key,
            slot: state.slot,
            sessionID: sessionID,
            generation: state.generation
        )
        let resumeHighestRevision = state.highestSessionRevision
        let snapshot: DraftAutosaveSnapshot
        if let staged = state.staged, staged.value.request == request {
            snapshot = staged.value
        } else {
            snapshot = DraftAutosaveSnapshot(
                request: request,
                revision: (state.highestSessionRevision ?? 0) &+ 1
            )
        }
        guard await prepareForSend(snapshot, in: session) else { return false }
        if var fenced = states[key], fenced.barrier == .send {
            fenced.sendResumeHighestRevision = resumeHighestRevision
            states[key] = fenced
        }
        return states[key]?.sendAllowsKnownDraftTransport ?? false
    }

    /// Re-enables the exact editor session only when Gmail definitely did not
    /// receive the send. Ambiguous and confirmed outcomes retain the fence.
    @discardableResult
    func releaseSendFence(accountID: String, draftID: String) -> Bool {
        let key = DraftAutosaveKey(accountID: accountID, draftID: draftID)
        guard var state = states[key],
              state.barrier == .send,
              let sessionID = state.sendResumeSessionID,
              let generation = state.sendResumeGeneration else { return false }
        state.barrier = nil
        state.activeSessionID = sessionID
        state.generation = generation
        state.highestSessionRevision = state.sendResumeHighestRevision
        state.sendResumeSessionID = nil
        state.sendResumeGeneration = nil
        state.sendResumeHighestRevision = nil
        state.sendAllowsKnownDraftTransport = false
        states[key] = state
        return true
    }

    func performDirectOperation<Value: Sendable>(
        for key: DraftAutosaveKey,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        if let ownerID = DraftDirectOperationTaskContext.ownerID {
            return try await performOwnedDirectOperation(
                for: key,
                ownerID: ownerID,
                operation: operation
            )
        }
        let ownerID = UUID()
        return try await DraftDirectOperationTaskContext.$ownerID.withValue(ownerID) {
            try await self.performOwnedDirectOperation(
                for: key,
                ownerID: ownerID,
                operation: operation
            )
        }
    }
}
