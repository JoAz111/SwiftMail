// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine Draft Autosave Coordinator layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import Foundation

struct DraftAutosaveKey: Hashable, Sendable {
    let accountID: String
    let draftID: String
}

struct DraftRecoveryCursor: Equatable, Sendable {
    let priority: Int
    let createdAt: Date
    let draftID: String

    init(_ draft: DraftRecord) {
        if draft.syncState == .tombstoned {
            priority = 0
        } else if [.creating, .createUncertain, .deletePending].contains(draft.syncState) {
            priority = 1
        } else {
            priority = 2
        }
        createdAt = draft.createdAt
        draftID = draft.draftID
    }
}

enum DraftRecoveryKind: Equatable, Sendable {
    case ordinary
    case tombstoned
    case deletePending

    init(_ draft: DraftRecord) {
        switch draft.syncState {
        case .tombstoned:
            self = .tombstoned
        case .deletePending:
            self = .deletePending
        default:
            self = .ordinary
        }
    }

    var isTerminal: Bool {
        self == .tombstoned || self == .deletePending
    }
}

struct DraftRecoveryExecutionToken: Equatable, Sendable {
    let key: DraftAutosaveKey
    let kind: DraftRecoveryKind
    fileprivate let generation: UInt64?
    fileprivate let barrier: DraftAutosaveFenceReason?
}

enum DraftEditorSlot: Hashable, Sendable {
    case compose
    case reply(threadID: String, mode: DraftMode, targetMessageID: MailMessage.ID?)
}

/// Immediate UI projection of a locally retained reply. Durable content still
/// belongs to `DraftRecord`; this small value lets the conversation and thread
/// list acknowledge the draft synchronously while autosave flushes.
struct CollapsedReplyDraft: Equatable, Sendable {
    let accountID: Account.ID
    let draftID: String
    let slot: DraftEditorSlot
    let threadID: MailThread.ID
    let targetMessageID: MailMessage.ID
    let mode: DraftMode
    let recipientSummary: String
    let preview: String

    var replyMode: ReplyMode {
        mode == .replyAll ? .replyAll : .reply
    }

    var markerTitle: String {
        recipientSummary.isEmpty ? "Draft" : "Draft to \(recipientSummary)"
    }
}

struct DraftAutosaveSession: Equatable, Hashable, Sendable {
    let key: DraftAutosaveKey
    let slot: DraftEditorSlot
    fileprivate let sessionID: UUID
    fileprivate let generation: UInt64
}

enum DraftAutosaveBeginResult: Equatable, Sendable {
    case opened(DraftAutosaveSession)
    case alreadyOpen(DraftAutosaveSession)
    case terminal
    case unavailable
}

struct DraftAutosaveSnapshot: Equatable, Sendable {
    let request: DraftSaveRequest
    let revision: UInt64
}

struct DraftAutosaveLocalMeasurement: Equatable, Sendable {
    let scheduledDeadlineMilliseconds: Int64
    let startedAtMilliseconds: Int64
    let completedAtMilliseconds: Int64
    let succeeded: Bool

    var wakeLatencyMilliseconds: Int64 {
        max(0, startedAtMilliseconds - scheduledDeadlineMilliseconds)
    }

    var writeLatencyMilliseconds: Int64 {
        max(0, completedAtMilliseconds - startedAtMilliseconds)
    }
}

enum DraftAutosaveFenceReason: Equatable, Sendable {
    case send
    case delete
    case accountSwitch
}

enum DraftAutosaveRetirementReason: Equatable, Sendable {
    case send
    case delete
}

enum DraftAutosaveStatus: Equatable, Sendable {
    case localSaveFailed
    case localSaveRecovered
    case remoteSave(Bool)
}

enum DraftAutosaveLocalFlushResult: Equatable, Sendable {
    case durable(sequence: UInt64)
    case failed(sequence: UInt64)
    case noSnapshot
    case inactive
}

protocol DraftAutosaveScheduling: Sendable {
    func nowMilliseconds() async -> Int64
    func sleep(untilMilliseconds deadline: Int64) async throws
}

struct ContinuousDraftAutosaveScheduler: DraftAutosaveScheduling {
    private let originNanoseconds = DispatchTime.now().uptimeNanoseconds

    func nowMilliseconds() async -> Int64 {
        let elapsed = DispatchTime.now().uptimeNanoseconds &- originNanoseconds
        return Int64(clamping: elapsed / 1_000_000)
    }

    func sleep(untilMilliseconds deadline: Int64) async throws {
        let now = await nowMilliseconds()
        guard deadline > now else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(for: .milliseconds(deadline - now))
    }
}

private enum DraftDirectOperationTaskContext {
    @TaskLocal static var ownerID: UUID?
}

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

    private struct StagedSnapshot {
        let sequence: UInt64
        let value: DraftAutosaveSnapshot
    }

    private struct LocalFlight {
        let token: UInt64
        let staged: StagedSnapshot
        let scheduledDeadlineMilliseconds: Int64
        let startedAtMilliseconds: Int64
    }

    private struct RemoteFlight {
        let token: UInt64
        let generation: UInt64
        let staged: StagedSnapshot
    }

    private struct PendingTimer {
        let deadline: Int64
        let task: Task<Void, Never>
    }

    private struct StatusObserver {
        let key: DraftAutosaveKey
        let sessionID: UUID
        let continuation: AsyncStream<DraftAutosaveStatus>.Continuation
    }

    private struct LocalFlushWaiter {
        let sequence: UInt64
        let continuation: CheckedContinuation<DraftAutosaveLocalFlushResult, Never>
    }

    private enum LocalFlushRequest {
        case inactive
        case noSnapshot
        case durable(sequence: UInt64)
        case pending(sequence: UInt64)
    }

    private enum DirectOperationAcquireResult: Sendable {
        case acquired
        case cancelled
    }

    private struct DirectOperationWaiter {
        let id: UUID
        let ownerID: UUID
        let continuation: CheckedContinuation<DirectOperationAcquireResult, Never>
    }

    private struct DirectOperationOwner {
        let id: UUID
        var depth: Int
    }

    private struct RecoveryDemand: Sendable {
        let token: DraftRecoveryExecutionToken
        let recover: RecoverSelectedDraft

        var generation: UInt64? { token.generation }
        var kind: DraftRecoveryKind { token.kind }
    }

    private struct State {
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

    private let scheduler: any DraftAutosaveScheduling
    private let persistLocal: PersistLocal
    private let synchronizeRemote: SynchronizeRemote
    private let publishLocalMeasurement: PublishLocalMeasurement
    private let publishAccountDurability: PublishAccountDurability
    private let localDelayMilliseconds: Int64
    private let remoteDelayMilliseconds: Int64
    private var states: [DraftAutosaveKey: State] = [:]
    private var nextOperationToken: UInt64 = 0
    private var statusObservers: [UUID: StatusObserver] = [:]
    private var localFlushWaiters: [DraftAutosaveKey: [UUID: LocalFlushWaiter]] = [:]
    private var directOperationOwners: [DraftAutosaveKey: DirectOperationOwner] = [:]
    private var directOperationWaiters: [DraftAutosaveKey: [DirectOperationWaiter]] = [:]
    private var recoveryCursors: [String: DraftRecoveryCursor] = [:]
    private var activeRecoveryDemands: [DraftAutosaveKey: RecoveryDemand] = [:]
    private var pendingRecoveryDemands: [DraftAutosaveKey: RecoveryDemand] = [:]
    private var degradedAccountIDs: Set<String> = []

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
    private func startPendingRecoveryIfPossible(for key: DraftAutosaveKey) -> Bool {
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

    private func performOwnedDirectOperation<Value: Sendable>(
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

    private func activeState(for session: DraftAutosaveSession) -> State? {
        guard let state = states[session.key],
              state.barrier == nil,
              state.generation == session.generation,
              state.activeSessionID == session.sessionID
        else { return nil }
        return state
    }

    private func removeStatusObserver(_ observerID: UUID) {
        statusObservers.removeValue(forKey: observerID)
    }

    private func finishStatusObservers(for key: DraftAutosaveKey, sessionID: UUID) {
        let matching = statusObservers.filter {
            $0.value.key == key && $0.value.sessionID == sessionID
        }
        for (observerID, observer) in matching {
            statusObservers.removeValue(forKey: observerID)
            observer.continuation.finish()
        }
    }

    private func publishStatus(_ status: DraftAutosaveStatus, for key: DraftAutosaveKey) {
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
    private func resumeDirectOperationIfPossible(for key: DraftAutosaveKey) -> Bool {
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

    private func hasDirectOperationDemand(for key: DraftAutosaveKey) -> Bool {
        directOperationOwners[key] != nil || !(directOperationWaiters[key]?.isEmpty ?? true)
    }

    private func scheduleLocalTimer(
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

    private func scheduleRemoteTimer(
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

    private func startLocalIfNeeded(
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

    private func startRemoteIfPossible(for key: DraftAutosaveKey) async {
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

    private func adding(_ delta: Int64, to value: Int64) -> Int64 {
        let result = value.addingReportingOverflow(delta)
        return result.overflow ? Int64.max : result.partialValue
    }
}
