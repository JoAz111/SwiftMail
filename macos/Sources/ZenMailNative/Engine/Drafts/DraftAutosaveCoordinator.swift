// SPDX-License-Identifier: MIT

import Foundation

/// Serializes local draft durability, remote synchronization, and editor-session ownership.
///
/// A draft can be edited, sent, deleted, or replaced by an account switch while debounce work is
/// still in flight. This actor gives each account/draft pair a generation and fence so stale tasks
/// cannot resurrect content after a terminal operation. The injected closures keep storage and
/// Gmail behavior outside the coordinator and make timing/recovery tests deterministic.
actor DraftAutosaveCoordinator {
    typealias PersistLocal = @Sendable (DraftAutosaveKey, DraftAutosaveSnapshot) async throws -> Void
    typealias SynchronizeRemote = @Sendable (DraftAutosaveKey, DraftAutosaveSnapshot) async throws -> Void
    typealias PublishLocalMeasurement = @Sendable (DraftAutosaveLocalMeasurement) async -> Void
    typealias PublishAccountDurability = @Sendable (_ accountID: String, _ degraded: Bool) async -> Void
    typealias LoadRecoveryBatch = @Sendable (
        _ accountID: String,
        _ cursor: DraftRecoveryCursor?,
        _ limit: Int
    ) throws -> [DraftRecord]
    typealias RecoverDraft = @Sendable (DraftAutosaveKey) async throws -> Void
    typealias RecoverSelectedDraft = @Sendable (DraftRecoveryExecutionToken) async throws -> Void

    struct StagedSnapshot {
        let sequence: UInt64
        let value: DraftAutosaveSnapshot
    }

    struct LocalFlight {
        let token: UInt64
        let staged: StagedSnapshot
        let scheduledDeadlineMilliseconds: Int64
        let startedAtMilliseconds: Int64
    }

    struct RemoteFlight {
        let token: UInt64
        let generation: UInt64
        let staged: StagedSnapshot
    }

    struct PendingTimer {
        let deadline: Int64
        let task: Task<Void, Never>
    }

    struct StatusObserver {
        let key: DraftAutosaveKey
        let sessionID: UUID
        let continuation: AsyncStream<DraftAutosaveStatus>.Continuation
    }

    struct LocalFlushWaiter {
        let sequence: UInt64
        let continuation: CheckedContinuation<DraftAutosaveLocalFlushResult, Never>
    }

    enum LocalFlushRequest {
        case inactive
        case noSnapshot
        case durable(sequence: UInt64)
        case pending(sequence: UInt64)
    }

    enum DirectOperationAcquireResult: Sendable {
        case acquired
        case cancelled
    }

    struct DirectOperationWaiter {
        let id: UUID
        let ownerID: UUID
        let continuation: CheckedContinuation<DirectOperationAcquireResult, Never>
    }

    struct DirectOperationOwner {
        let id: UUID
        var depth: Int
    }

    struct RecoveryDemand: Sendable {
        let token: DraftRecoveryExecutionToken
        let recover: RecoverSelectedDraft

        var generation: UInt64? { token.generation }
        var kind: DraftRecoveryKind { token.kind }
    }

    struct State {
        var slot: DraftEditorSlot
        var generation: UInt64
        var activeSessionID: UUID?
        var highestSessionRevision: UInt64?
        var nextSequence: UInt64
        var staged: StagedSnapshot?
        var localDurableSequence: UInt64
        var remotelySynchronizedSequence: UInt64
        var localTimer: PendingTimer?
        var remoteTimer: PendingTimer?
        var remoteDeadline: Int64?
        var localFlight: LocalFlight?
        var remoteFlight: RemoteFlight?
        var remoteRequested: Bool
        var localRecoveryPending: Bool
        var immediateLocalSequence: UInt64?
        var barrier: DraftAutosaveFenceReason?
        var sendResumeSessionID: UUID?
        var sendResumeGeneration: UInt64?
        var sendResumeHighestRevision: UInt64?
        var sendAllowsKnownDraftTransport: Bool
    }

    let scheduler: any DraftAutosaveScheduling
    let persistLocal: PersistLocal
    let synchronizeRemote: SynchronizeRemote
    let publishLocalMeasurement: PublishLocalMeasurement
    let publishAccountDurability: PublishAccountDurability
    let localDelayMilliseconds: Int64
    let remoteDelayMilliseconds: Int64
    var states: [DraftAutosaveKey: State] = [:]
    var nextOperationToken: UInt64 = 0
    var statusObservers: [UUID: StatusObserver] = [:]
    var localFlushWaiters: [DraftAutosaveKey: [UUID: LocalFlushWaiter]] = [:]
    var directOperationOwners: [DraftAutosaveKey: DirectOperationOwner] = [:]
    var directOperationWaiters: [DraftAutosaveKey: [DirectOperationWaiter]] = [:]
    var recoveryCursors: [String: DraftRecoveryCursor] = [:]
    var activeRecoveryDemands: [DraftAutosaveKey: RecoveryDemand] = [:]
    var pendingRecoveryDemands: [DraftAutosaveKey: RecoveryDemand] = [:]
    var degradedAccountIDs: Set<String> = []

    init(
        scheduler: any DraftAutosaveScheduling = ContinuousDraftAutosaveScheduler(),
        localDelayMilliseconds: Int64 = 500,
        remoteDelayMilliseconds: Int64 = 2_000,
        persistLocal: @escaping PersistLocal,
        synchronizeRemote: @escaping SynchronizeRemote,
        publishLocalMeasurement: @escaping PublishLocalMeasurement = { _ in },
        publishAccountDurability: @escaping PublishAccountDurability = { _, _ in }
    ) {
        self.scheduler = scheduler
        self.localDelayMilliseconds = localDelayMilliseconds
        self.remoteDelayMilliseconds = remoteDelayMilliseconds
        self.persistLocal = persistLocal
        self.synchronizeRemote = synchronizeRemote
        self.publishLocalMeasurement = publishLocalMeasurement
        self.publishAccountDurability = publishAccountDurability
        precondition(localDelayMilliseconds >= 0)
        precondition(remoteDelayMilliseconds >= 0)
    }

    func begin(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool = false
    ) async -> DraftAutosaveBeginResult {
        let key = DraftAutosaveKey(accountID: accountID, draftID: draftID)
        if let state = states[key] {
            if let activeSessionID = state.activeSessionID, !takeover {
                return .alreadyOpen(DraftAutosaveSession(
                    key: key,
                    slot: state.slot,
                    sessionID: activeSessionID,
                    generation: state.generation
                ))
            }
            guard state.barrier != .send, state.barrier != .delete else { return .terminal }
            return .opened(await activate(state, for: key, slot: slot))
        }

        let sessionID = UUID()
        let generation: UInt64 = 1
        states[key] = State(
            slot: slot,
            generation: generation,
            activeSessionID: sessionID,
            highestSessionRevision: nil,
            nextSequence: 0,
            staged: nil,
            localDurableSequence: 0,
            remotelySynchronizedSequence: 0,
            localTimer: nil,
            remoteTimer: nil,
            remoteDeadline: nil,
            localFlight: nil,
            remoteFlight: nil,
            remoteRequested: false,
            localRecoveryPending: false,
            immediateLocalSequence: nil,
            barrier: nil,
            sendResumeSessionID: nil,
            sendResumeGeneration: nil,
            sendResumeHighestRevision: nil,
            sendAllowsKnownDraftTransport: false
        )
        return .opened(DraftAutosaveSession(
            key: key,
            slot: slot,
            sessionID: sessionID,
            generation: generation
        ))
    }

    private func activate(
        _ existing: State,
        for key: DraftAutosaveKey,
        slot: DraftEditorSlot
    ) async -> DraftAutosaveSession {
        var state = existing
        let replacedSessionID = state.activeSessionID
        state.localTimer?.task.cancel()
        state.remoteTimer?.task.cancel()
        state.generation &+= 1
        let sessionID = UUID()
        state.slot = slot
        state.activeSessionID = sessionID
        state.highestSessionRevision = nil
        state.localTimer = nil
        state.remoteTimer = nil
        state.remoteDeadline = nil
        state.remoteRequested = false
        state.barrier = nil
        state.sendResumeSessionID = nil
        state.sendResumeGeneration = nil
        state.sendResumeHighestRevision = nil
        state.sendAllowsKnownDraftTransport = false
        states[key] = state
        if let replacedSessionID {
            finishStatusObservers(for: key, sessionID: replacedSessionID)
        }

        if let staged = state.staged,
           staged.sequence > state.localDurableSequence {
            let now = await scheduler.nowMilliseconds()
            scheduleLocalTimer(for: key, generation: state.generation, deadline: now)
        }
        return DraftAutosaveSession(
            key: key,
            slot: slot,
            sessionID: sessionID,
            generation: state.generation
        )
    }
}
