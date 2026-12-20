// SPDX-License-Identifier: MIT

import Foundation

extension DraftAutosaveCoordinator {
    func performOwnedDirectOperation<Value: Sendable>(
        for key: DraftAutosaveKey,
        ownerID: UUID,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await acquireDirectOperation(for: key, ownerID: ownerID)
        do {
            try Task.checkCancellation()
            let value = try await operation()
            await releaseDirectOperation(for: key, ownerID: ownerID)
            return value
        } catch {
            await releaseDirectOperation(for: key, ownerID: ownerID)
            throw error
        }
    }

    @discardableResult
    func fence(_ session: DraftAutosaveSession, reason: DraftAutosaveFenceReason) -> Bool {
        guard var state = activeState(for: session) else { return false }
        let allowsKnownDraftTransport = state.remoteFlight == nil
            && activeRecoveryDemands[session.key] == nil
            && pendingRecoveryDemands[session.key] == nil
            && directOperationOwners[session.key] == nil
            && (directOperationWaiters[session.key]?.isEmpty ?? true)
        state.localTimer?.task.cancel()
        state.remoteTimer?.task.cancel()
        if reason == .send {
            state.sendResumeSessionID = session.sessionID
            state.sendResumeGeneration = session.generation
            state.sendResumeHighestRevision = state.highestSessionRevision
            state.sendAllowsKnownDraftTransport = allowsKnownDraftTransport
        } else {
            state.sendResumeSessionID = nil
            state.sendResumeGeneration = nil
            state.sendResumeHighestRevision = nil
            state.sendAllowsKnownDraftTransport = false
        }
        state.generation &+= 1
        state.activeSessionID = nil
        if reason != .send {
            state.highestSessionRevision = nil
        }
        state.localTimer = nil
        state.remoteTimer = nil
        state.remoteDeadline = nil
        state.remoteRequested = false
        state.barrier = reason
        states[session.key] = state
        finishStatusObservers(for: session.key, sessionID: session.sessionID)
        return true
    }

    /// Advances an active editor into a terminal generation when a delete is
    /// initiated outside the editor surface. A key with no active session has
    /// no delayed coordinator work to invalidate.
    @discardableResult
    func fenceActiveDraft(_ key: DraftAutosaveKey, reason: DraftAutosaveFenceReason) -> Bool {
        guard var state = states[key] else { return true }
        if state.barrier == reason { return true }
        if state.barrier == nil, let sessionID = state.activeSessionID {
            return fence(DraftAutosaveSession(
                key: key,
                slot: state.slot,
                sessionID: sessionID,
                generation: state.generation
            ), reason: reason)
        }
        // Delete is the final lifecycle boundary. It must supersede a send or
        // account-switch fence so a later send rejection cannot reactivate the
        // retired editor generation.
        guard reason == .delete else { return false }
        state.localTimer?.task.cancel()
        state.remoteTimer?.task.cancel()
        if let sessionID = state.activeSessionID {
            finishStatusObservers(for: key, sessionID: sessionID)
        }
        state.generation &+= 1
        state.activeSessionID = nil
        state.highestSessionRevision = nil
        state.localTimer = nil
        state.remoteTimer = nil
        state.remoteDeadline = nil
        state.remoteRequested = false
        state.sendResumeSessionID = nil
        state.sendResumeGeneration = nil
        state.sendResumeHighestRevision = nil
        state.sendAllowsKnownDraftTransport = false
        state.barrier = .delete
        states[key] = state
        return true
    }

    func isTerminal(_ key: DraftAutosaveKey) -> Bool {
        states[key]?.barrier == .send || states[key]?.barrier == .delete
    }

    func activeState(for session: DraftAutosaveSession) -> State? {
        guard let state = states[session.key],
              state.barrier == nil,
              state.generation == session.generation,
              state.activeSessionID == session.sessionID
        else { return nil }
        return state
    }

    func removeStatusObserver(_ observerID: UUID) {
        statusObservers.removeValue(forKey: observerID)
    }

    func finishStatusObservers(for key: DraftAutosaveKey, sessionID: UUID) {
        let matching = statusObservers.filter {
            $0.value.key == key && $0.value.sessionID == sessionID
        }
        for (observerID, observer) in matching {
            statusObservers.removeValue(forKey: observerID)
            observer.continuation.finish()
        }
    }

    func publishStatus(_ status: DraftAutosaveStatus, for key: DraftAutosaveKey) {
        guard let sessionID = states[key]?.activeSessionID else { return }
        for observer in statusObservers.values
            where observer.key == key && observer.sessionID == sessionID {
            observer.continuation.yield(status)
        }
    }

    private func acquireDirectOperation(
        for key: DraftAutosaveKey,
        ownerID: UUID
    ) async throws {
        try Task.checkCancellation()
        if var owner = directOperationOwners[key], owner.id == ownerID {
            owner.depth += 1
            directOperationOwners[key] = owner
            return
        }
        let hasAutosaveFlight = states[key].map {
            $0.localFlight != nil || $0.remoteFlight != nil
        } ?? false
        guard directOperationOwners[key] != nil || hasAutosaveFlight else {
            directOperationOwners[key] = DirectOperationOwner(id: ownerID, depth: 1)
            return
        }

        let waiterID = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation {
                (continuation: CheckedContinuation<DirectOperationAcquireResult, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                } else {
                    directOperationWaiters[key, default: []].append(DirectOperationWaiter(
                        id: waiterID,
                        ownerID: ownerID,
                        continuation: continuation
                    ))
                }
            }
        } onCancel: {
            Task {
                await self.cancelDirectOperationWaiter(for: key, id: waiterID)
            }
        }
        guard case .acquired = result else { throw CancellationError() }
        if Task.isCancelled {
            await releaseDirectOperation(for: key, ownerID: ownerID)
            throw CancellationError()
        }
    }

    private func cancelDirectOperationWaiter(for key: DraftAutosaveKey, id: UUID) {
        guard var waiters = directOperationWaiters[key],
              let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        directOperationWaiters[key] = waiters.isEmpty ? nil : waiters
        waiter.continuation.resume(returning: .cancelled)
    }

    private func releaseDirectOperation(for key: DraftAutosaveKey, ownerID: UUID) async {
        guard var owner = directOperationOwners[key], owner.id == ownerID else { return }
        if owner.depth > 1 {
            owner.depth -= 1
            directOperationOwners[key] = owner
            return
        }
        directOperationOwners.removeValue(forKey: key)
        if var waiters = directOperationWaiters[key], !waiters.isEmpty {
            let next = waiters.removeFirst()
            directOperationWaiters[key] = waiters.isEmpty ? nil : waiters
            directOperationOwners[key] = DirectOperationOwner(id: next.ownerID, depth: 1)
            next.continuation.resume(returning: .acquired)
            return
        }
        if startPendingRecoveryIfPossible(for: key) { return }
        await startLocalIfNeeded(for: key)
        await startRemoteIfPossible(for: key)
    }

    @discardableResult
    func resumeDirectOperationIfPossible(for key: DraftAutosaveKey) -> Bool {
        guard directOperationOwners[key] == nil,
              states[key]?.localFlight == nil,
              states[key]?.remoteFlight == nil,
              var waiters = directOperationWaiters[key],
              !waiters.isEmpty else { return false }
        let next = waiters.removeFirst()
        directOperationWaiters[key] = waiters.isEmpty ? nil : waiters
        directOperationOwners[key] = DirectOperationOwner(id: next.ownerID, depth: 1)
        next.continuation.resume(returning: .acquired)
        return true
    }

    func hasDirectOperationDemand(for key: DraftAutosaveKey) -> Bool {
        directOperationOwners[key] != nil || !(directOperationWaiters[key]?.isEmpty ?? true)
    }
}
