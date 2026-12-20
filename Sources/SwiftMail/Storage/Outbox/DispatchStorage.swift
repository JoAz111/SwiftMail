// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Atomically records the pre-dispatch reconciliation intent and, when a
    /// local draft exists, reserves that account-scoped draft for this send.
    ///
    /// The reservation and intent share one Core Data context/save on the
    /// account mutation lane. That closes the read-before-write race where two
    /// callers could both observe no pending send and dispatch the same draft.
    /// Legacy intents created before reservations existed are checked inside
    /// the same critical section and continue to block their draft.
    func reserveSendDispatch(
        accountID: String,
        draftID: String?,
        intentKey: String,
        intentValue: String
    ) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    if try fetchFirst(
                        entityName: "Meta",
                        predicate: NSPredicate(format: "accountID == %@ AND key == %@", accountID, intentKey),
                        in: context
                    ) != nil {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }

                    if let draftID {
                        let reservationKey = Self.sentDraftReservationMetaKeyPrefix + draftID
                        let existingReservation = try fetchFirst(
                            entityName: "Meta",
                            predicate: NSPredicate(
                                format: "accountID == %@ AND key == %@",
                                accountID,
                                reservationKey
                            ),
                            in: context
                        )
                        let hasUnresolvedIntent = try hasUnresolvedSendIntent(
                            accountID: accountID,
                            draftID: draftID,
                            in: context
                        )
                        if existingReservation != nil || hasUnresolvedIntent {
                            throw SwiftMailExplicitOperationError.reconciliationRequired
                        }

                        let reservation = try fetchOrInsertMeta(
                            accountID: accountID,
                            key: reservationKey,
                            in: context
                        )
                        reservation.setValue(accountID, forKey: "accountID")
                        reservation.setValue(reservationKey, forKey: "key")
                        // The value links the reservation to its intent without
                        // persisting message content, recipients, or subject.
                        reservation.setValue(intentKey, forKey: "value")
                    }

                    let intent = try fetchOrInsertMeta(accountID: accountID, key: intentKey, in: context)
                    intent.setValue(accountID, forKey: "accountID")
                    intent.setValue(intentKey, forKey: "key")
                    intent.setValue(intentValue, forKey: "value")
                    try context.save()
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    // Serialize confirmation with manual Outbox recovery. Never recreate a
    // receipt after the user has released it, even if a lookup was in flight.
    func checkpointSend(accountID: String, key: String, value: String) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                guard let marker = decodeJSON(NativeSendService.ReconciliationMarker.self, from: value),
                      let receipt = try fetchFirst(entityName: "Meta", predicate: NSPredicate(
                        format: "accountID == %@ AND key == %@", accountID, key), in: context)
                else { throw SwiftMailExplicitOperationError.reconciliationRequired }
                if let id = marker.actionID, marker.status == "confirmed" || marker.sentProjectionComplete == "true",
                   let row = try fetchFirst(entityName: "UserAction", predicate: NSPredicate(
                       format: "accountID == %@ AND actionID == %@ AND kind == %@ AND status IN %@",
                       accountID, id, NativeActionKind.send.rawValue,
                       [ActionStatus.running.rawValue, ActionStatus.failedPermanent.rawValue]), in: context) {
                    row.setValue(ActionStatus.completed.rawValue, forKey: "status")
                    row.setValue(nil, forKey: "executeAfter")
                    row.setValue(nil, forKey: "lastError")
                    row.setValue(Date(), forKey: "updatedAt")
                }
                receipt.setIfChanged(value, forKey: "value")
                if context.hasChanges { try context.save() }
            }
        }
    }

    /// Clears a send intent and its matching draft reservation in one save.
    /// A mismatched or orphaned reservation is retained and surfaced for
    /// reconciliation rather than risking a second dispatch.
    func clearSendDispatch(
        accountID: String,
        draftID: String?,
        intentKey: String
    ) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let intent = try fetchFirst(
                        entityName: "Meta",
                        predicate: NSPredicate(
                            format: "accountID == %@ AND key == %@",
                            accountID,
                            intentKey
                        ),
                        in: context
                    )
                    var reservation: NSManagedObject?
                    if let draftID {
                        let reservationKey = Self.sentDraftReservationMetaKeyPrefix + draftID
                        reservation = try fetchFirst(
                            entityName: "Meta",
                            predicate: NSPredicate(
                                format: "accountID == %@ AND key == %@",
                                accountID,
                                reservationKey
                            ),
                            in: context
                        )
                        if let reservation {
                            guard intent != nil,
                                  reservation.value(forKey: "value") as? String == intentKey
                            else {
                                throw SwiftMailExplicitOperationError.reconciliationRequired
                            }
                        }
                    }

                    if let intent { context.delete(intent) }
                    if let reservation { context.delete(reservation) }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }
}
