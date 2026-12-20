// SPDX-License-Identifier: MIT

import Foundation

extension NativeActionQueue {
    func drainReadyActions(account: Account) async {
        do {
            try await drainReadyActionsOrThrow(account: account)
        } catch is CancellationError {
            // Expected task cancellation stays quiet.
        } catch {
            AppLog.sync.error("action queue drain failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    func drainReadyActionsOrThrow(account: Account) async throws {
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

    func execute(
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
            throw SwiftMailExplicitOperationError.unsupported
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
