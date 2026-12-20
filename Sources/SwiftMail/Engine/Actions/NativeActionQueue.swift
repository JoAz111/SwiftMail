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
    func trashThread(id: String) async throws { throw SwiftMailExplicitOperationError.unsupported }
    func untrashThread(id: String) async throws { throw SwiftMailExplicitOperationError.unsupported }
    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        throw SwiftMailExplicitOperationError.unsupported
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
    struct DrainRun {
        let id: UInt64
        let task: Task<Void, Error>
    }

    let persistence: MailPersistenceController
    let serviceFactory: @Sendable (Account) -> any NativeGmailActionService
    let now: @Sendable () -> Date
    let sendExecutor: @Sendable (
        OutgoingEmail,
        Account,
        String
    ) async throws -> SentMessageResult
    /// Gmail attempts allowed while the network path is satisfied before a transport-failing
    /// action is rolled back and surfaced. Offline attempts never count: offline is waiting.
    static let maxTransportAttempts = 8

    let isNetworkOnline: @Sendable () -> Bool
    let onEvent: @Sendable (EngineEvent) -> Void
    var drainRuns: [Account.ID: DrainRun] = [:]
    var nextDrainRunID: UInt64 = 0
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

    func armDeadline(_ id: Account.ID) {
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
            AppLog.sync.error("Unable to schedule local action deadline")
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
            throw SwiftMailExplicitOperationError.unsupported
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
}

func retryDelay(for tryCount: Int, retryAfter: Date?, now: Date) -> Date {
    if let retryAfter {
        return retryAfter
    }
    let seconds = min(300, max(1, 1 << min(tryCount, 8)))
    return now.addingTimeInterval(TimeInterval(seconds))
}
