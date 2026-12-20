// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Returns the bounded account-local worklist needed to recover draft
    /// persistence. Terminal tombstones precede uncertain/in-progress rows,
    /// which precede ordinary dirty rows; every group is stable oldest-first.
    func draftRecoveryBatch(accountID: String, limit: Int) throws -> [DraftRecord] {
        try draftRecoveryBatch(accountID: accountID, after: nil, limit: limit)
    }

    func draftRecoveryBatch(
        accountID: String,
        after cursor: DraftRecoveryCursor?,
        limit: Int
    ) throws -> [DraftRecord] {
        guard limit > 0 else { return [] }
        return try draftMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                var records: [DraftRecord] = []
                let predicates: [(priority: Int, predicate: NSPredicate)] = [
                    (0, NSPredicate(format: "accountID == %@ AND tombstoned == YES", accountID)),
                    (1, NSPredicate(
                        format: "accountID == %@ AND tombstoned == NO AND syncState IN %@",
                        accountID,
                        ["creating", "createUncertain", "deletePending"]
                    )),
                    (2, NSPredicate(
                        format: "accountID == %@ AND tombstoned == NO AND syncState == %@",
                        accountID,
                        "dirty"
                    )),
                ]
                for entry in predicates where records.count < limit {
                    if let cursor, entry.priority < cursor.priority { continue }
                    let predicate: NSPredicate
                    if let cursor, entry.priority == cursor.priority {
                        let afterCursor = NSCompoundPredicate(orPredicateWithSubpredicates: [
                            NSPredicate(format: "createdAt > %@", cursor.createdAt as NSDate),
                            NSCompoundPredicate(andPredicateWithSubpredicates: [
                                NSPredicate(format: "createdAt == %@", cursor.createdAt as NSDate),
                                NSPredicate(format: "draftID > %@", cursor.draftID),
                            ]),
                        ])
                        predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                            entry.predicate,
                            afterCursor,
                        ])
                    } else {
                        predicate = entry.predicate
                    }
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    request.predicate = predicate
                    request.sortDescriptors = [
                        NSSortDescriptor(key: "createdAt", ascending: true),
                        NSSortDescriptor(key: "draftID", ascending: true),
                    ]
                    request.fetchLimit = limit - records.count
                    records.append(contentsOf: try context.fetch(request).map(draftRecord(from:)))
                }
                return records
            }
        }
    }

    func draftForRecovery(accountID: String, draftID: String) throws -> DraftRecord? {
        let context = newBackgroundContext()
        return try context.performAndWait {
            guard let draft = try fetchDraft(
                accountID: accountID,
                draftID: draftID,
                includeTombstoned: true,
                in: context
            ) else {
                return nil
            }
            return try draftRecord(from: draft)
        }
    }

    /// Physically removes a terminal draft only after the caller has completed
    /// the stable-Message-ID lookup and every required Gmail deletion. A
    /// recovered explicit delete is finalized in the same save so its request
    /// remains replayable after the lifecycle row is gone.
    func completeDraftTerminalRecovery(
        accountID: String,
        draftID: String,
        deleteDisposition: MailOperationDeleteDraftDisposition
    ) throws {
        try draftMutationQueue.sync {
            try operationMutationQueue.sync {
                let context = newOperationContext()
                var capturedError: Error?
                context.performAndWait {
                    do {
                        guard let draft = try fetchDraft(
                            accountID: accountID, draftID: draftID, includeTombstoned: true, in: context
                        ) else { return }
                        let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool)
                            == true
                        let state = draft.value(forKey: "syncState") as? String
                        if state == "deletePending",
                           let requestIDString = draft.value(
                               forKey: "pendingOperationRequestID"
                           ) as? String,
                           let requestID = UUID(uuidString: requestIDString),
                           let record = try fetchMailOperationRecord(
                               accountID: accountID,
                               requestID: requestID,
                               in: context
                           ) {
                            try finalizeRecoveredDelete(record, accountID: accountID, requestID: requestID,
                                                        disposition: deleteDisposition)
                        } else if !isTombstoned {
                            throw SwiftMailExplicitOperationError.reconciliationRequired
                        }
                        try markOutgoingAttachmentDraftCleanup(
                            accountID: accountID,
                            draftID: draftID,
                            in: context
                        )
                        context.delete(draft)
                        try context.save()
                    } catch {
                        context.rollback()
                        capturedError = error
                    }
                }
                if let capturedError { throw capturedError }
            }
        }
    }

    func draft(accountID: String, draftID: String) throws -> DraftRecord? {
        let context = readContext
        return try context.performAndWait {
            guard let draft = try fetchDraft(
                accountID: accountID,
                draftID: draftID,
                includeTombstoned: false,
                in: context
            ) else {
                return nil
            }
            return try draftRecord(from: draft)
        }
    }

    func draft(accountID: String, threadID: String) throws -> DraftRecord? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@ AND tombstoned == NO",
                accountID,
                threadID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            request.fetchLimit = 1
            guard let draft = try context.fetch(request).first else { return nil }
            return try draftRecord(from: draft)
        }
    }

    func tombstoneDraft(accountID: String, draftID: String) throws {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        return
                    }
                    draft.setValue(true, forKey: "tombstoned")
                    draft.setValue(Date(), forKey: "updatedAt")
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
        }
    }

    func tombstoneMatchingDraft(accountID: String, email: OutgoingEmail) throws {
        if let draftID = email.draftID {
            try tombstoneDraft(accountID: accountID, draftID: draftID)
            return
        }
        if email.threadID == nil, email.replyToRFCMessageID == nil {
            try tombstoneDraft(accountID: accountID, draftID: "compose:new")
            return
        }
        guard let draft = try matchingDraftForSend(accountID: accountID, email: email) else {
            return
        }
        try tombstoneDraft(accountID: accountID, draftID: draft.draftID)
    }

    private func finalizeRecoveredDelete(_ record: NSManagedObject, accountID: String, requestID: UUID,
                                         disposition deleteDisposition: MailOperationDeleteDraftDisposition) throws {
        guard record.value(forKey: "operationID") as? String
            == "deleteDraft" else {
            throw SwiftMailExplicitOperationError.reconciliationRequired
        }
        let operationState = record.value(forKey: "state") as? String
        if operationState != MailOperationRecordState.completed.rawValue,
           operationState != MailOperationRecordState.failed.rawValue {
            guard operationState == MailOperationRecordState.resumable.rawValue
                    || operationState == MailOperationRecordState.inProgress.rawValue,
                  let inputFingerprint = record.value(
                      forKey: "inputFingerprint"
                  ) as? String,
                  let rawApproval = record.value(
                      forKey: "approvalOutcome"
                  ) as? String,
                  let approval = MailOperationApprovalOutcome(rawValue: rawApproval),
                  approval == .approved || approval == .notRequired,
                  let descriptor = MailOperationCatalog.builtIn.descriptor(
                      id: "deleteDraft"
                  ) else {
                throw SwiftMailExplicitOperationError.reconciliationRequired
            }
            let envelope = MailOperationEnvelope(
                operationID: "deleteDraft",
                requestID: requestID,
                outcome: .success(
                    outputSchema: descriptor.outputSchema,
                    output: .deleteDraft(disposition: deleteDisposition)
                )
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let envelopeData = try encoder.encode(envelope)
            applyTerminalFinalize(
                MailOperationFinalizeRequest(
                    accountID: accountID,
                    requestID: requestID,
                    operationID: "deleteDraft",
                    inputFingerprint: inputFingerprint,
                    state: .completed,
                    envelopeData: envelopeData,
                    resultCode: .success,
                    approvalOutcome: approval,
                    durationMilliseconds: (
                        record.value(forKey: "durationMilliseconds")
                            as? NSNumber
                    )?.int64Value ?? 0
                ),
                to: record
            )
        }
    }
}
