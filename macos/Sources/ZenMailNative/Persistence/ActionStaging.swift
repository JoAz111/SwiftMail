// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Number of unfinished mailbox actions for one account. The offline UI
    /// projects this durable queue state; it must not count completed history
    /// or another account's work.
    func activeActionCount(accountID: String) throws -> Int {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var count = 0
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND status IN %@",
                        accountID,
                        [ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue]
                    )
                    count = try context.count(for: request)
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return count
        }
    }

    /// Resets any `running` actions back to `pending` so they are retried.
    /// Must be called at launch, before any UI reads the UserAction table —
    /// callers on other contexts are not guaranteed to see the reset until
    /// their next fetch/refresh after this returns.
    @discardableResult
    func resetRunningActionsToPending() throws -> Set<String> {
        let context = newBackgroundContext()
        var capturedError: Error?
        var uncertainAccounts = Set<String>()
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                request.predicate = NSPredicate(format: "status == %@", ActionStatus.running.rawValue)
                let actions = try context.fetch(request)
                for action in actions {
                    if action.value(forKey: "kind") as? String == NativeActionKind.send.rawValue {
                        // The previous process could have died after Gmail accepted
                        // the write. Preserve the payload and dispatch marker.
                        action.setValue(ActionStatus.failedPermanent.rawValue, forKey: "status")
                        action.setValue("Delivery unconfirmed after interruption", forKey: "lastError")
                        if let id = action.value(forKey: "accountID") as? String { uncertainAccounts.insert(id) }
                    } else {
                        action.setValue(ActionStatus.pending.rawValue, forKey: "status")
                    }
                    action.setValue(Date(), forKey: "updatedAt")
                }
                if context.hasChanges {
                    try context.save()
                }
            } catch {
                capturedError = error
            }
        }
        if let capturedError {
            throw capturedError
        }
        return uncertainAccounts
    }

    func enqueueAction(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        executeAfter: Date? = nil
    ) throws -> Bool {
        try enqueueOrReturnActiveAction(
            accountID: accountID,
            kind: kind,
            targetID: targetID,
            dedupeKey: dedupeKey,
            payload: payload,
            operationRequestID: nil,
            executeAfter: executeAfter
        ).inserted
    }

    func enqueueOrReturnActiveAction(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        operationRequestID: UUID?,
        executeAfter: Date? = nil
    ) throws -> NativeActionEnqueueResult {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: NativeActionEnqueueResult?
            context.performAndWait {
                do {
                    // A retried or raced request returns the row it already created.
                    if let operationRequestID,
                       let own = try existingAction(accountID: accountID, operationRequestID: operationRequestID, in: context) {
                        result = NativeActionEnqueueResult(action: try nativeUserAction(from: own), inserted: false)
                        return
                    }
                    if let duplicate = try activeDuplicate(
                        accountID: accountID,
                        kind: kind,
                        targetID: targetID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        in: context
                    ) {
                        result = NativeActionEnqueueResult(action: try nativeUserAction(from: duplicate), inserted: false)
                        return
                    }
                    let action = try insertAction(
                        accountID: accountID,
                        kind: kind,
                        targetID: targetID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        operationRequestID: operationRequestID,
                        executeAfter: executeAfter,
                        in: context
                    )
                    if kind.changesMailboxLabels {
                        try recomputePredictedLabels(accountID: accountID, threadID: targetID, in: context)
                    }
                    try context.save()
                    result = NativeActionEnqueueResult(
                        action: try nativeUserAction(from: action),
                        inserted: true
                    )
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            guard let result else {
                throw NSError(domain: "MailPersistenceController", code: 500)
            }
            return result
        }
    }

    /// Applies a mailbox action locally and records its intent in one transaction, so no sync write
    /// can land between what the user sees and the intent that explains it. The visible labels come
    /// from the prediction fold; only local-only state (snooze) is written directly.
    ///
    /// - Returns: `nil` when the thread is not cached.
    func stageMailboxIntent(
        accountID: String,
        kind: NativeActionKind,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        operationRequestID: UUID
    ) throws -> MailboxIntentStage? {
        if kind == .applyLabel || kind == .removeLabel {
            try validateLabelID(payload.labelID ?? "")
        }
        return try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var stage: MailboxIntentStage?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@", accountID, payload.threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else { return }
                    try adoptVisibleLabelsAsConfirmedIfUnknown(thread: thread, in: context)
                    let before = visibleMailboxState(of: thread)
                    switch kind {
                    case .archive:
                        try deleteSnoozedItems(accountID: accountID, threadID: payload.threadID, in: context)
                        thread.setValue(nil, forKey: "snoozedUntil")
                    case .snooze:
                        thread.setValue(
                            payload.until.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                            forKey: "snoozedUntil"
                        )
                    case .unsnooze:
                        thread.setValue(nil, forKey: "snoozedUntil")
                    default:
                        break
                    }
                    let action = try activeDuplicate(
                        accountID: accountID,
                        kind: kind,
                        targetID: payload.threadID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        in: context
                    ) ?? insertAction(
                        accountID: accountID, kind: kind, targetID: payload.threadID,
                        dedupeKey: dedupeKey, payload: payload, operationRequestID: operationRequestID,
                        executeAfter: nil, in: context
                    )
                    try recomputePredictedLabels(thread: thread, in: context)
                    let removedSnoozes = context.deletedObjects.contains { $0.entity.name == "SnoozedItem" }
                    guard visibleMailboxState(of: thread) != before || removedSnoozes else {
                        context.rollback()
                        stage = MailboxIntentStage(didChangeThread: false, action: nil)
                        return
                    }
                    thread.setValue(Date(), forKey: "updatedAt")
                    try context.save()
                    stage = MailboxIntentStage(didChangeThread: true, action: try nativeUserAction(from: action))
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return stage
        }
    }
}
