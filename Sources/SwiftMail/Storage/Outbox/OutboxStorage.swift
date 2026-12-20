// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func outbox(accountID: String) throws -> [OutboxEntry] {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
            request.fetchBatchSize = 16
            func entries(_ statuses: [ActionStatus], limit: Int) throws -> [OutboxEntry] {
                request.predicate = NSPredicate(format: "accountID == %@ AND kind == %@ AND status IN %@",
                    accountID, NativeActionKind.send.rawValue, statuses.map(\.rawValue))
                request.fetchLimit = limit
                return try context.fetch(request).compactMap { row in
                    let action = try nativeUserAction(from: row)
                    guard let email = action.payload.sendEmail else { return nil }
                    return OutboxEntry(id: action.actionID, subject: String(email.subject.prefix(200)),
                        recipient: email.to.first ?? "Undisclosed recipients", date: action.createdAt, status: action.status)
                }
            }
            return try entries([.pending, .running, .retrying, .failedPermanent], limit: 0)
                + entries([.completed], limit: 20)
        }
    }

    // Only a deliberate user decision can release an uncertain send for
    // editing. The receipt, reservation and failed row change in one save.
    func releaseUnconfirmedSend(accountID: String, actionID: String) throws -> OutgoingEmail {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                let row = try fetchAction(actionID: actionID, in: context)
                let action = try nativeUserAction(from: row)
                guard action.accountID == accountID, action.kind == .send,
                      action.status == .failedPermanent, let email = action.payload.sendEmail else {
                    throw SwiftMailExplicitOperationError.resourceNotFound
                }
                let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
                request.predicate = NSPredicate(format: "accountID == %@ AND key BEGINSWITH %@",
                                                accountID, Self.sentReconciliationMetaKeyPrefix)
                for receipt in try context.fetch(request) {
                    guard let marker = decodeJSON(NativeSendService.ReconciliationMarker.self,
                                                  from: receipt.value(forKey: "value") as? String),
                          marker.actionID == actionID else { continue }
                    guard marker.status == "dispatching", marker.sentProjectionComplete != "true",
                          marker.draftID == email.draftID else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    if let draft = email.draftID, let key = receipt.value(forKey: "key") as? String,
                       let reservation = try fetchFirst(entityName: "Meta", predicate: NSPredicate(
                           format: "accountID == %@ AND key == %@ AND value == %@", accountID,
                           Self.sentDraftReservationMetaKeyPrefix + draft, key), in: context) {
                        context.delete(reservation)
                    }
                    context.delete(receipt)
                }
                row.setValue(ActionStatus.cancelled.rawValue, forKey: "status")
                try context.save()
                return email
            }
        }
    }

    func userAction(accountID: String, actionID: String) throws -> NativeUserAction? {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: NativeUserAction?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND actionID == %@",
                        accountID,
                        actionID
                    )
                    request.fetchLimit = 1
                    result = try context.fetch(request).first.map(nativeUserAction(from:))
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }

    /// Atomically removes an undoable send only while it is still pending.
    /// Once the queue claims the row (`running`), cancellation must fail so
    /// the UI never promises an undo after Gmail dispatch may have started.
    func cancelPendingSend(accountID: String, actionID: String) throws -> NativeUserAction? {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var cancelled: NativeUserAction?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "accountID == %@", accountID),
                        NSPredicate(format: "actionID == %@", actionID),
                        NSPredicate(format: "kind == %@", NativeActionKind.send.rawValue),
                        NSPredicate(format: "status == %@", ActionStatus.pending.rawValue),
                    ])
                    request.fetchLimit = 1
                    guard let action = try context.fetch(request).first else { return }
                    cancelled = try nativeUserAction(from: action)
                    context.delete(action)
                    try context.save()
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return cancelled
        }
    }

    /// Use the same per-resource ordering as claimReadyActions without
    /// materializing send payloads or claiming work before the deadline.
    func nextActionDeadline(accountID: String) throws -> Date? {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "UserAction")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["targetID", "status", "executeAfter"]
            request.predicate = NSPredicate(format: "accountID == %@ AND status IN %@", accountID, [
                ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue
            ])
            request.sortDescriptors = Self.actionOrdering
            var seen = Set<String>()
            var deadline: Date?
            for row in try context.fetch(request) {
                guard let key = row["targetID"] as? String, seen.insert(key).inserted,
                      row["status"] as? String != ActionStatus.running.rawValue else { continue }
                let date = row["executeAfter"] as? Date ?? .distantPast
                deadline = min(deadline ?? date, date)
            }
            return deadline
        }
    }

    private static var actionOrdering: [NSSortDescriptor] {
        ["sequence", "createdAt", "updatedAt", "actionID"].map { NSSortDescriptor(key: $0, ascending: true) }
    }

    func claimReadyActions(now: Date, limit: Int, accountID: String? = nil) throws -> [NativeUserAction] {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var claimed: [NativeUserAction] = []
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    let active = NSPredicate(
                        format: "status IN %@",
                        [
                            ActionStatus.pending.rawValue,
                            ActionStatus.running.rawValue,
                            ActionStatus.retrying.rawValue,
                        ]
                    )
                    request.predicate = accountID.map {
                        NSCompoundPredicate(andPredicateWithSubpredicates: [
                            active, NSPredicate(format: "accountID == %@", $0),
                        ])
                    } ?? active
                    request.sortDescriptors = Self.actionOrdering
                    request.fetchBatchSize = max(limit * 4, 32)

                    // Only the oldest active action for one account/resource
                    // may run. If it is waiting for a retry window (or is
                    // already running), later inverse actions stay pending.
                    // This preserves remote intent across star/unstar,
                    // label/unlabel, and similar rapid offline transitions.
                    var occupiedResources = Set<String>()
                    for action in try context.fetch(request) {
                        guard claimed.count < limit else { break }
                        let resourceKey = [
                            action.value(forKey: "accountID") as? String ?? "",
                            action.value(forKey: "targetID") as? String ?? "",
                        ].joined(separator: "\u{0}")
                        guard occupiedResources.insert(resourceKey).inserted else { continue }
                        let status = ActionStatus(
                            rawValue: action.value(forKey: "status") as? String ?? ""
                        )
                        guard status == .pending || status == .retrying else { continue }
                        if let executeAfter = action.value(forKey: "executeAfter") as? Date,
                           executeAfter > now
                        {
                            continue
                        }
                        // Never mark a future send as running behind another
                        // request. Recovery treats a running send as uncertain.
                        let send = action.value(forKey: "kind") as? String == NativeActionKind.send.rawValue
                        if send && !claimed.isEmpty { break }
                        action.setValue(ActionStatus.running.rawValue, forKey: "status")
                        action.setValue(now, forKey: "updatedAt")
                        claimed.append(try nativeUserAction(from: action))
                        if send { break }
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
            return claimed
        }
    }

    func completeAction(_ action: NativeUserAction) throws {
        try updateAction(actionID: action.actionID) { savedAction in
            savedAction.setValue(ActionStatus.completed.rawValue, forKey: "status")
            savedAction.setValue(nil, forKey: "lastError")
            savedAction.setValue(nil, forKey: "executeAfter")
            guard action.kind.changesMailboxLabels else { return }
            // Reads that began at or before this epoch may predate Gmail applying the change.
            savedAction.setValue(true, forKey: "awaitingSyncEcho")
            savedAction.setValue(try advanceSyncReadClock(by: 0), forKey: "acceptedEpoch")
        }
    }

    /// - Parameter isTransportFailure: `true` only for a transport failure while online; those alone
    ///   count toward `NativeActionQueue.maxTransportAttempts`.
    func retryAction(_ action: NativeUserAction, after: Date, error: String?, isTransportFailure: Bool = false) throws {
        try updateAction(actionID: action.actionID) { savedAction in
            let nextTryCount = (savedAction.value(forKey: "tryCount") as? Int64 ?? 0) + 1
            if isTransportFailure {
                let failures = savedAction.value(forKey: "transportFailures") as? Int64 ?? 0
                savedAction.setValue(failures + 1, forKey: "transportFailures")
            }
            savedAction.setValue(ActionStatus.retrying.rawValue, forKey: "status")
            savedAction.setValue(nextTryCount, forKey: "tryCount")
            savedAction.setValue(error, forKey: "lastError")
            savedAction.setValue(after, forKey: "executeAfter")
        }
    }

    func failAction(_ action: NativeUserAction, error: String) throws {
        try updateAction(actionID: action.actionID) { savedAction in
            let nextTryCount = (savedAction.value(forKey: "tryCount") as? Int64 ?? 0) + 1
            savedAction.setValue(ActionStatus.failedPermanent.rawValue, forKey: "status")
            savedAction.setValue(nextTryCount, forKey: "tryCount")
            savedAction.setValue(error, forKey: "lastError")
            savedAction.setValue(nil, forKey: "executeAfter")
            guard action.kind.changesMailboxLabels,
                  let context = savedAction.managedObjectContext else { return }
            try rollBackLocalEffects(of: action, in: context)
        }
    }
}
