// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func coordinateDeleteDraftOperation(
        draftID: String,
        finalize: MailOperationFinalizeRequest,
        outcome: MailOperationDeleteCoordinationOutcome
    ) -> MailOperationDeleteCoordinationResult {
        if let forcedResult = deleteCoordinationAttempt() { return forcedResult }
        return operationMutationQueue.sync {
            let context = newOperationContext()
            var result = MailOperationDeleteCoordinationResult.persistenceFailure
            context.performAndWait {
                do {
                    guard let record = try operationRecord("deleteDraft", for: finalize, in: context) else {
                        result = .mismatch
                        return
                    }
                    let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    draftRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND draftID == %@ AND syncState == %@ AND pendingOperationRequestID == %@ AND tombstoned == YES",
                        finalize.accountID, draftID, "deletePending", finalize.requestID.uuidString
                    )
                    draftRequest.fetchLimit = 1
                    guard let draft = try context.fetch(draftRequest).first else {
                        result = .mismatch
                        return
                    }

                    switch outcome {
                    case .transient:
                        record.setValue(MailOperationRecordState.resumable.rawValue, forKey: "state")
                        record.setValue(finalize.approvalOutcome.rawValue, forKey: "approvalOutcome")
                        record.setValue(nil, forKey: "completedAt")
                        record.setValue(nil, forKey: "envelopeData")
                        try context.save()
                        result = .resumable
                    case .succeeded, .localSucceeded:
                        guard finalize.state == .completed else {
                            result = .mismatch
                            return
                        }
                        applyTerminalFinalize(finalize, to: record)
                        try markOutgoingAttachmentDraftCleanup(
                            accountID: finalize.accountID,
                            draftID: draftID,
                            in: context
                        )
                        context.delete(draft)
                        try context.save()
                        result = .finalized
                    case .permanentFailure:
                        guard finalize.state == .failed else {
                            result = .mismatch
                            return
                        }
                        applyTerminalFinalize(finalize, to: record)
                        try context.save()
                        result = .finalized
                    }
                } catch {
                    context.rollback()
                }
            }
            return result
        }
    }

    func hasInProgressMailOperation(
        accountID: String,
        requestID: UUID,
        operationID: String
    ) -> Bool {
        operationMutationQueue.sync {
            let context = newOperationContext()
            var result = false
            context.performAndWait {
                guard let record = try? fetchMailOperationRecord(
                    accountID: accountID,
                    requestID: requestID,
                    in: context
                ) else { return }
                result = record.value(forKey: "operationID") as? String == operationID
                    && record.value(forKey: "state") as? String
                        == MailOperationRecordState.inProgress.rawValue
            }
            return result
        }
    }

    func coordinateCreateDraftOperation(
        draftID: String,
        gmailDraftID: String?,
        threadID: String? = nil,
        sentSnapshot: DraftSaveRequest?,
        finalize: MailOperationFinalizeRequest
    ) -> MailOperationDeleteCoordinationResult {
        draftMutationQueue.sync {
            operationMutationQueue.sync {
                let context = newOperationContext()
                var result = MailOperationDeleteCoordinationResult.persistenceFailure
                context.performAndWait {
                    do {
                        guard let record = try operationRecord("createDraft", for: finalize, in: context),
                              let draft = try fetchDraft(accountID: finalize.accountID, draftID: draftID,
                                                         includeTombstoned: false, in: context) else {
                            result = .mismatch
                            return
                        }
                        let state = draft.value(forKey: "syncState") as? String
                        let owner = draft.value(forKey: "pendingOperationRequestID") as? String
                        if finalize.state == .completed, let gmailDraftID {
                            guard completeCreation(draft, id: draftID, remoteID: gmailDraftID, threadID: threadID,
                                                   sentSnapshot: sentSnapshot, requestID: finalize.requestID) else {
                                result = .mismatch
                                return
                            }
                            applyTerminalFinalize(finalize, to: record)
                            try context.save()
                            result = .finalized
                        } else if finalize.state == .resumable, gmailDraftID == nil {
                            let ownsUncertain = state == "createUncertain"
                            let ownsCreating = state == "creating"
                                && owner == finalize.requestID.uuidString
                            let eligibleNoMatch = state == "dirty"
                                && draft.value(forKey: "gmailDraftID") == nil
                                && (draft.value(forKey: "requiresRemoteCreate") as? Bool) == true
                                && owner == nil
                            guard ownsCreating || ownsUncertain || eligibleNoMatch else {
                                result = .mismatch
                                return
                            }
                            if ownsCreating {
                                draft.setValue("createUncertain", forKey: "syncState")
                            }
                            record.setValue(MailOperationRecordState.resumable.rawValue, forKey: "state")
                            record.setValue(finalize.approvalOutcome.rawValue, forKey: "approvalOutcome")
                            record.setValue(nil, forKey: "completedAt")
                            record.setValue(nil, forKey: "envelopeData")
                            try context.save()
                            result = .resumable
                        } else {
                            result = .mismatch
                        }
                    } catch {
                        context.rollback()
                    }
                }
                return result
            }
        }
    }

    func failCreateUncertainOperation(
        draftID: String,
        finalize: MailOperationFinalizeRequest,
        transitionFromCreating: Bool
    ) -> MailOperationDeleteCoordinationResult {
        operationMutationQueue.sync {
            let context = newOperationContext()
            var result = MailOperationDeleteCoordinationResult.persistenceFailure
            context.performAndWait {
                do {
                    guard
                        finalize.state == .failed,
                        let record = try fetchMailOperationRecord(
                            accountID: finalize.accountID,
                            requestID: finalize.requestID,
                            in: context
                        ),
                        record.value(forKey: "operationID") as? String == finalize.operationID,
                        record.value(forKey: "inputFingerprint") as? String
                            == finalize.inputFingerprint,
                        let recordState = record.value(forKey: "state") as? String,
                        recordState == MailOperationRecordState.inProgress.rawValue
                            || recordState == MailOperationRecordState.resumable.rawValue
                    else {
                        result = .mismatch
                        return
                    }
                    let expectedState = transitionFromCreating ? "creating" : "createUncertain"
                    let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    draftRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND draftID == %@ AND syncState == %@ AND pendingOperationRequestID == %@",
                        finalize.accountID,
                        draftID,
                        expectedState,
                        finalize.requestID.uuidString
                    )
                    draftRequest.fetchLimit = 1
                    guard let draft = try context.fetch(draftRequest).first else {
                        result = .mismatch
                        return
                    }
                    draft.setValue("createUncertain", forKey: "syncState")
                    applyTerminalFinalize(finalize, to: record)
                    try context.save()
                    result = .finalized
                } catch {
                    context.rollback()
                }
            }
            return result
        }
    }

    private func operationRecord(_ operation: String, for finalize: MailOperationFinalizeRequest,
                                 in context: NSManagedObjectContext) throws -> NSManagedObject? {
        guard finalize.operationID == operation,
              let record = try fetchMailOperationRecord(accountID: finalize.accountID,
                                                        requestID: finalize.requestID, in: context),
              record.value(forKey: "operationID") as? String == operation,
              record.value(forKey: "inputFingerprint") as? String == finalize.inputFingerprint,
              record.value(forKey: "state") as? String == MailOperationRecordState.inProgress.rawValue else { return nil }
        return record
    }

    private func completeCreation(_ draft: NSManagedObject, id: String, remoteID gmailDraftID: String,
                                  threadID: String?, sentSnapshot: DraftSaveRequest?, requestID: UUID) -> Bool {
        let state = draft.value(forKey: "syncState") as? String
        let owner = draft.value(forKey: "pendingOperationRequestID") as? String
        guard state == "creating", owner == requestID.uuidString else {
            return ["synced", "dirty"].contains(state) && draft.value(forKey: "gmailDraftID") as? String == gmailDraftID
        }
        guard let sentSnapshot, sentSnapshot.draftID == id else { return false }
        let contentMatches = draftContentMatches(draft, request: sentSnapshot)
        let durableUpdatedAt = draft.value(forKey: "updatedAt") as? Date
            ?? Date()
        draft.setValue(gmailDraftID, forKey: "gmailDraftID")
        if let threadID, !threadID.isEmpty,
           draft.value(forKey: "threadID") as? String
            == sentSnapshot.threadID {
            draft.setValue(threadID, forKey: "threadID")
        }
        draft.setValue(contentMatches ? "synced" : "dirty", forKey: "syncState")
        draft.setValue(false, forKey: "requiresRemoteCreate")
        draft.setValue(nil, forKey: "pendingOperationRequestID")
        draft.setValue(max(durableUpdatedAt, Date()), forKey: "updatedAt")
        return true
    }
}
