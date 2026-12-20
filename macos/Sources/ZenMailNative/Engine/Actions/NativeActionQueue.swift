// SPDX-License-Identifier: MIT

// Serializes durable optimistic mailbox actions, executes their Gmail label mutations,
// and records completion, retry, or permanent failure. UI optimism lives in `MailStore`;
// this queue owns backend durability and deduplication after the interaction returns.

import Foundation

/// Describes the Gmail mutations that the durable action queue may execute.
///
/// Keeping this narrow protocol separate from `GmailService` lets queue tests exercise retries,
/// deduplication, and terminal failure without making network requests. Implementations must be
/// safe to call from the queue actor and should surface transport errors unchanged for retry policy.
protocol NativeGmailActionService: Sendable {
    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws
    func trashThread(id: String) async throws
    func untrashThread(id: String) async throws
    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws
}

extension NativeGmailActionService {
    func trashThread(id: String) async throws { throw ZenMailExplicitOperationError.unsupported }
    func untrashThread(id: String) async throws { throw ZenMailExplicitOperationError.unsupported }
    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        throw ZenMailExplicitOperationError.unsupported
    }
}

extension GmailService: NativeGmailActionService {}

/// Persists and drains optimistic mailbox actions for one or more Gmail accounts.
///
/// The queue is an actor because a user can issue inverse actions before the first remote request
/// completes. Persistence provides durable deduplication and recovery across launches; this type
/// provides in-process drain serialization and delegates visible rollback/reload behavior to the
/// owning `MailStore`.
actor NativeActionQueue {
    private struct DrainRun {
        let id: UInt64
        let task: Task<Void, Error>
    }

    private let persistence: MailPersistenceController
    private let serviceFactory: @Sendable (Account) -> any NativeGmailActionService
    private let now: @Sendable () -> Date
    private let sendExecutor: @Sendable (
        OutgoingEmail,
        Account,
        String
    ) async throws -> SentMessageResult
    /// Gmail attempts allowed while the network path is satisfied before a transport-failing
    /// action is rolled back and surfaced. Offline attempts never count: offline is waiting.
    static let maxTransportAttempts = 8

    private let isNetworkOnline: @Sendable () -> Bool
    private let onEvent: @Sendable (EngineEvent) -> Void
    private var drainRuns: [Account.ID: DrainRun] = [:]
    private var nextDrainRunID: UInt64 = 0
    private var wakeHandler: (@Sendable (Account.ID) async -> Void)?
    private var wakeTasks: [Account.ID: Task<Void, Never>] = [:]

    func schedulePendingActions(
        accounts: [Account], wake: @escaping @Sendable (Account.ID) async -> Void
    ) {
        for task in wakeTasks.values { task.cancel() }
        wakeTasks.removeAll()
        wakeHandler = wake
        for account in accounts { armDeadline(account.id) }
    }

    func cancelDeadline(_ id: Account.ID) {
        wakeTasks.removeValue(forKey: id)?.cancel()
    }

    private func armDeadline(_ id: Account.ID) {
        cancelDeadline(id)
        guard wakeHandler != nil, drainRuns[id] == nil, isNetworkOnline() else { return }
        do {
            guard let deadline = try persistence.nextActionDeadline(accountID: id) else { return }
            let delay = max(0.1, deadline.timeIntervalSince(now()))
            wakeTasks[id] = Task(priority: .utility) { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                await self?.fireDeadline(id)
            }
        } catch {
            // The independent sync heartbeat still discovers durable actions.
            ZenLog.sync.error("Unable to schedule local action deadline")
        }
    }

    private func fireDeadline(_ id: Account.ID) async {
        guard !Task.isCancelled else { return }
        wakeTasks[id] = nil
        await wakeHandler?(id)
    }

    init(
        persistence: MailPersistenceController,
        serviceFactory: @escaping @Sendable (Account) -> any NativeGmailActionService,
        sendExecutor: @escaping @Sendable (
            OutgoingEmail,
            Account,
            String
        ) async throws -> SentMessageResult = { _, _, _ in
            throw ZenMailExplicitOperationError.unsupported
        },
        now: @escaping @Sendable () -> Date = { Date() },
        isNetworkOnline: @escaping @Sendable () -> Bool = { true },
        onEvent: @escaping @Sendable (EngineEvent) -> Void = { _ in }
    ) {
        self.persistence = persistence
        self.serviceFactory = serviceFactory
        self.sendExecutor = sendExecutor
        self.now = now
        self.isNetworkOnline = isNetworkOnline
        self.onEvent = onEvent
    }

    /// Enqueues a send request and executes it immediately when its scheduled time has arrived.
    ///
    /// - Parameters:
    ///   - email: Fully prepared outgoing message, including its local draft identity when present.
    ///   - account: Account that owns the draft and remote send.
    ///   - executeAfter: Earliest time at which the action may reach Gmail.
    ///   - requestID: Stable operation identity used to deduplicate repeated UI submissions.
    /// - Returns: The durable action receipt observed after insertion or deduplication.
    /// - Throws: Persistence failures, send failures for immediate execution, or an explicit
    ///   unsupported error from a test double that does not implement sending.
    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        let insertion = try persistence.enqueueOrReturnActiveAction(
            accountID: account.id,
            kind: .send,
            targetID: email.draftID ?? requestID.uuidString,
            dedupeKey: "send:\(requestID.uuidString.lowercased())",
            payload: NativeUserActionPayload(
                threadID: email.threadID ?? "",
                messageIDs: [],
                until: nil,
                sendEmail: email
            ),
            operationRequestID: requestID,
            executeAfter: executeAfter
        )
        if insertion.inserted, executeAfter <= now() {
            try await drainReadyActionsOrThrow(account: account)
        } else {
            armDeadline(account.id)
        }
        guard let observed = try persistence.userAction(
            accountID: account.id,
            actionID: insertion.action.actionID
        ) else {
            throw NSError(domain: "NativeActionQueue", code: 404)
        }
        return NativeQueuedActionReceipt(
            actionID: observed.actionID,
            status: observed.status,
            inserted: insertion.inserted,
            dedupeReason: insertion.inserted ? .new : .activeSemanticAction
        )
    }

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail? {
        defer { armDeadline(accountID) }
        return try persistence.cancelPendingSend(
            accountID: accountID,
            actionID: actionID
        )?.payload.sendEmail
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws {
        let didEnqueue = try persistence.enqueueAction(
            accountID: account.id,
            kind: kind,
            targetID: targetID,
            dedupeKey: dedupeKey,
            payload: payload
        )
        guard didEnqueue else {
            return
        }
        try await drainReadyActionsOrThrow(account: account)
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        let insertion = try persistence.enqueueOrReturnActiveAction(
            accountID: account.id,
            kind: kind,
            targetID: targetID,
            dedupeKey: dedupeKey,
            payload: payload,
            operationRequestID: requestID
        )
        // The engine stages an intent in the same transaction as its visible change, then comes
        // here with the same request ID: that row is this request's own, not a duplicate press.
        let isOwnStagedAction = insertion.action.operationRequestID == requestID
            && [.pending, .retrying].contains(insertion.action.status)
        if insertion.inserted || isOwnStagedAction {
            try await drainReadyActionsOrThrow(account: account)
        }
        guard let observed = try persistence.userAction(
            accountID: account.id,
            actionID: insertion.action.actionID
        ) else {
            throw NSError(domain: "NativeActionQueue", code: 404)
        }
        let isNew = insertion.inserted || isOwnStagedAction
        return NativeQueuedActionReceipt(
            actionID: observed.actionID,
            status: observed.status,
            inserted: isNew,
            dedupeReason: isNew ? .new : .activeSemanticAction
        )
    }

    func drainReadyActions(account: Account) async {
        do {
            try await drainReadyActionsOrThrow(account: account)
        } catch is CancellationError {
            // Expected task cancellation stays quiet.
        } catch {
            ZenLog.sync.error("action queue drain failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func drainReadyActionsOrThrow(account: Account) async throws {
        guard isNetworkOnline() else { return }
        if let existing = drainRuns[account.id] {
            try await existing.task.value
            return
        }
        nextDrainRunID &+= 1
        let runID = nextDrainRunID
        let task = Task { [weak self] in
            guard let self else { return }
            try await self.performDrainReadyActions(account: account)
        }
        drainRuns[account.id] = DrainRun(id: runID, task: task)
        var finished = false
        defer {
            if drainRuns[account.id]?.id == runID {
                drainRuns.removeValue(forKey: account.id)
                if finished { armDeadline(account.id) }
            }
        }
        try await task.value
        finished = true
    }

    private func performDrainReadyActions(account: Account) async throws {
        var accountsByID = Dictionary(uniqueKeysWithValues: try persistence.accounts().map { ($0.id, $0) })
        accountsByID[account.id] = account

        while true {
            let actions = try persistence.claimReadyActions(
                now: now(), limit: 25, accountID: account.id
            )
            guard !actions.isEmpty else {
                return
            }

            for action in actions {
                guard let actionAccount = accountsByID[action.accountID] else {
                    try persistence.failAction(action, error: "Missing account \(action.accountID)")
                    continue
                }
                let service = serviceFactory(actionAccount)
                do {
                    try await execute(action, account: actionAccount, with: service)
                    try persistence.completeAction(action)
                } catch {
                    try handleExecutionError(error, for: action)
                }
            }
        }
    }

    private func execute(
        _ action: NativeUserAction,
        account: Account,
        with service: any NativeGmailActionService
    ) async throws {
        switch action.kind {
        case .send:
            guard let email = action.payload.sendEmail else {
                throw NSError(domain: "NativeActionQueue", code: 422, userInfo: [
                    NSLocalizedDescriptionKey: "Missing scheduled send payload."
                ])
            }
            _ = try await sendExecutor(email, account, action.actionID)
            return
        case .snooze where action.payload.until == nil:
            throw NSError(domain: "NativeActionQueue", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Missing snooze timestamp."
            ])
        case .applyLabel, .removeLabel:
            guard let labelID = action.payload.labelID, !labelID.isEmpty, labelID.utf8.count <= 1_024 else {
                throw NSError(domain: "NativeActionQueue", code: 422, userInfo: [
                    NSLocalizedDescriptionKey: "Missing or invalid Gmail label ID."
                ])
            }
        default:
            break
        }
        // Gmail receives exactly the delta the prediction fold replays.
        guard let delta = action.kind.labelDelta(labelID: action.payload.labelID) else {
            throw ZenMailExplicitOperationError.unsupported
        }
        let added = delta.added.sorted()
        let removed = delta.removed.sorted()
        switch action.kind {
        case .trash:
            try await service.trashThread(id: action.payload.threadID)
        case .untrash:
            // Untrash removes TRASH; the follow-up modify applies the rest of the delta.
            try await service.untrashThread(id: action.payload.threadID)
            try await service.modifyThread(
                id: action.payload.threadID,
                addLabelIDs: added,
                removeLabelIDs: removed.filter { $0 != "TRASH" }
            )
        case _ where action.kind.mutatesWholeThread:
            try await service.modifyThread(id: action.payload.threadID, addLabelIDs: added, removeLabelIDs: removed)
        default:
            try await service.batchModifyMessages(ids: action.payload.messageIDs, addLabelIDs: added, removeLabelIDs: removed)
        }
        switch action.kind {
        case .snooze:
            try persistence.upsertSnoozedItem(
                accountID: action.accountID,
                threadID: action.payload.threadID,
                until: Date(timeIntervalSince1970: TimeInterval(action.payload.until ?? 0))
            )
        case .unsnooze:
            try persistence.removeSnoozedItem(accountID: action.accountID, threadID: action.payload.threadID)
        default:
            break
        }
    }

    private func handleExecutionError(_ error: Error, for action: NativeUserAction) throws {
        if error is CancellationError {
            try persistence.retryAction(
                action,
                after: retryDelay(for: action.tryCount + 1, retryAfter: nil, now: now()),
                error: nil
            )
            return
        }
        guard let error = error as? GmailServiceError else {
            try failPermanently(action, error: error.localizedDescription)
            return
        }

        switch error {
        case .invalidBatchModifyMessageCount:
            try failPermanently(action, error: "invalidBatchModifyMessageCount")
        case .requestFailed(let failure):
            if case .retryAfter(let retryAfter) = failure.outcome {
                try persistence.retryAction(
                    action,
                    after: retryDelay(for: action.tryCount + 1, retryAfter: retryAfter, now: now()),
                    error: error.localizedDescription
                )
            } else {
                try failPermanently(action, error: error.localizedDescription)
            }
        case .transportFailed:
            // Offline is waiting, not failing: only online transport failures spend attempts.
            let isOnline = isNetworkOnline()
            guard !isOnline || action.transportFailures + 1 < Self.maxTransportAttempts else {
                try failPermanently(action, error: error.localizedDescription)
                return
            }
            try persistence.retryAction(
                action,
                after: retryDelay(for: action.tryCount + 1, retryAfter: nil, now: now()),
                error: error.localizedDescription,
                isTransportFailure: isOnline
            )
        default:
            try failPermanently(action, error: error.localizedDescription)
        }
    }

    /// Marks the action failed, which removes it from the prediction fold and so rolls the
    /// thread back to Gmail's confirmed state, then tells the UI why the row changed.
    private func failPermanently(_ action: NativeUserAction, error: String) throws {
        try persistence.failAction(action, error: error)
        guard action.kind.changesMailboxLabels || action.kind == .send else { return }
        var event = EngineEvent(
            kind: .actionRejected,
            accountID: action.accountID,
            threadID: action.payload.threadID,
            newCount: nil
        )
        event.sourceActionID = action.actionID
        event.rejectedActionKind = action.kind
        onEvent(event)
    }
}

func retryDelay(for tryCount: Int, retryAfter: Date?, now: Date) -> Date {
    if let retryAfter {
        return retryAfter
    }
    let seconds = min(300, max(1, 1 << min(tryCount, 8)))
    return now.addingTimeInterval(TimeInterval(seconds))
}
