// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func hasAnyMailOperationRecord() throws -> Bool {
        let context = newOperationContext()
        var result = false
        var capturedError: Error?
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
                request.fetchLimit = 1
                result = try context.count(for: request) > 0
            } catch {
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return result
    }

    func mailOperationRecordCount(accountID: String? = nil) throws -> Int {
        let context = newOperationContext()
        var result = 0
        var capturedError: Error?
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
                if let accountID {
                    request.predicate = NSPredicate(format: "accountID == %@", accountID)
                }
                result = try context.count(for: request)
            } catch {
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return result
    }

    func claimMailOperation(_ claim: MailOperationClaimRequest) -> MailOperationClaimResult {
        operationMutationQueue.sync {
            let context = newOperationContext()
            var result = MailOperationClaimResult.persistenceFailure
            var saveFailed = false
            context.performAndWait {
                do {
                    if let existing = try fetchMailOperationRecord(
                        accountID: claim.accountID,
                        requestID: claim.requestID,
                        in: context
                    ) {
                        result = try inspectMailOperationRecord(existing, for: claim, in: context)
                        return
                    }

                    let accountRequest = NSFetchRequest<NSManagedObject>(entityName: "Account")
                    accountRequest.predicate = NSPredicate(format: "accountID == %@", claim.accountID)
                    accountRequest.fetchLimit = 1
                    guard let account = try context.fetch(accountRequest).first else {
                        result = .accountNotFound
                        return
                    }

                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    let resourceHashesData = try encoder.encode(claim.audit.resourceHashes)
                    let record = NSEntityDescription.insertNewObject(
                        forEntityName: "MailOperationRecord",
                        into: context
                    )
                    record.setValue(claim.accountID, forKey: "accountID")
                    record.setValue(claim.requestID.uuidString, forKey: "requestID")
                    record.setValue(claim.operationID, forKey: "operationID")
                    record.setValue(claim.inputFingerprint, forKey: "inputFingerprint")
                    record.setValue(MailOperationRecordState.inProgress.rawValue, forKey: "state")
                    record.setValue(operationWallClock.now(), forKey: "createdAt")
                    record.setValue(nil, forKey: "completedAt")
                    record.setValue(nil, forKey: "envelopeData")
                    record.setValue(claim.audit.accountHash, forKey: "accountHash")
                    record.setValue(resourceHashesData, forKey: "resourceHashesData")
                    record.setValue(claim.audit.actorKind, forKey: "actorKind")
                    record.setValue(claim.audit.actorSessionHash, forKey: "actorSessionHash")
                    record.setValue(claim.audit.risk.rawValue, forKey: "risk")
                    record.setValue(MailOperationApprovalOutcome.notEvaluated.rawValue, forKey: "approvalOutcome")
                    record.setValue("", forKey: "resultCode")
                    record.setValue(Int64(0), forKey: "durationMilliseconds")
                    record.setValue(account, forKey: "account")
                    try context.save()
                    result = .won
                } catch {
                    context.rollback()
                    saveFailed = true
                }
            }
            guard saveFailed else { return result }
            return inspectMailOperationAfterClaimConflict(claim)
        }
    }

    func finalizeMailOperation(
        _ finalize: MailOperationFinalizeRequest
    ) -> MailOperationFinalizeResult {
        operationMutationQueue.sync {
            guard finalize.state == .completed || finalize.state == .failed else {
                return .persistenceFailure
            }
            let context = newOperationContext()
            var result = MailOperationFinalizeResult.persistenceFailure
            context.performAndWait {
                do {
                    guard let record = try fetchMailOperationRecord(
                        accountID: finalize.accountID,
                        requestID: finalize.requestID,
                        in: context
                    ) else {
                        result = .mismatch
                        return
                    }
                    guard
                        record.value(forKey: "operationID") as? String == finalize.operationID,
                        record.value(forKey: "inputFingerprint") as? String
                            == finalize.inputFingerprint
                    else {
                        result = .mismatch
                        return
                    }
                    guard
                        let rawState = record.value(forKey: "state") as? String,
                        let state = MailOperationRecordState(rawValue: rawState)
                    else {
                        return
                    }
                    guard state == .inProgress else {
                        result = state == .completed || state == .failed
                            ? .alreadyTerminal : .mismatch
                        return
                    }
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

    func persistMailOperationApproval(
        for claim: MailOperationClaimRequest,
        draftID: String,
        outcome: MailOperationApprovalOutcome
    ) -> MailOperationApprovalPersistenceResult {
        guard outcome == .approved || outcome == .notRequired else { return .mismatch }
        return draftMutationQueue.sync {
            operationMutationQueue.sync {
                let context = newOperationContext()
                var result = MailOperationApprovalPersistenceResult.persistenceFailure
                context.performAndWait {
                    do {
                        var requiresNativeCoordination = false
                        guard
                            let record = try fetchMailOperationRecord(
                                accountID: claim.accountID,
                                requestID: claim.requestID,
                                in: context
                            ),
                            record.value(forKey: "operationID") as? String == claim.operationID,
                            record.value(forKey: "inputFingerprint") as? String == claim.inputFingerprint,
                            record.value(forKey: "state") as? String == MailOperationRecordState.inProgress.rawValue,
                            let rawApproval = record.value(forKey: "approvalOutcome") as? String,
                            let storedApproval = MailOperationApprovalOutcome(rawValue: rawApproval)
                        else {
                            result = .mismatch
                            return
                        }
                        guard storedApproval == .notEvaluated || storedApproval == outcome else {
                            result = .mismatch
                            return
                        }
                        if let draft = try fetchDraft(
                            accountID: claim.accountID,
                            draftID: draftID,
                            includeTombstoned: true,
                            in: context
                        ), (draft.value(forKey: "tombstoned") as? Bool) != true {
                            guard prepareDeletion(draft, requestID: claim.requestID) else {
                                result = .invalidDraftState
                                return
                            }
                            requiresNativeCoordination = true
                        }
                        if storedApproval == .notEvaluated {
                            record.setValue(outcome.rawValue, forKey: "approvalOutcome")
                        }
                        if context.hasChanges {
                            try context.save()
                            result = requiresNativeCoordination ? .preparedNativeDraft : .recorded
                        } else {
                            result = requiresNativeCoordination
                                ? .alreadyPreparedNativeDraft : .alreadyRecorded
                        }
                    } catch {
                        context.rollback()
                    }
                }
                return result
            }
        }
    }

    func recoverInterruptedMailOperations() throws {
        var capturedError: Error?
        operationMutationQueue.sync {
            let context = newOperationContext()
            context.performAndWait {
                do {
                    let creatingDrafts = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    creatingDrafts.predicate = NSPredicate(format: "syncState == %@", "creating")
                    for draft in try context.fetch(creatingDrafts) {
                        draft.setValue("createUncertain", forKey: "syncState")
                    }

                    let operationRequest = NSFetchRequest<NSManagedObject>(
                        entityName: "MailOperationRecord"
                    )
                    operationRequest.predicate = NSPredicate(
                        format: "state == %@ AND operationID IN %@",
                        MailOperationRecordState.inProgress.rawValue,
                        ["createDraft", "deleteDraft"]
                    )
                    for record in try context.fetch(operationRequest) {
                        if record.value(forKey: "operationID") as? String == "createDraft" {
                            // The raw draft identifier intentionally is not in
                            // the audit receipt. Offer a resume after restart;
                            // the next claim validates the caller-supplied ID
                            // against the durable lifecycle row.
                            record.setValue(
                                MailOperationRecordState.resumable.rawValue,
                                forKey: "state"
                            )
                            continue
                        }
                        guard
                            let accountID = record.value(forKey: "accountID") as? String,
                            let requestID = record.value(forKey: "requestID") as? String
                        else {
                            continue
                        }
                        let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                        draftRequest.predicate = NSPredicate(
                            format: "accountID == %@ AND syncState == %@ AND pendingOperationRequestID == %@",
                            accountID,
                            "deletePending",
                            requestID
                        )
                        draftRequest.fetchLimit = 1
                        if let draft = try context.fetch(draftRequest).first {
                            draft.setValue(true, forKey: "tombstoned")
                            record.setValue(MailOperationRecordState.resumable.rawValue, forKey: "state")
                        }
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
        }
        if let capturedError { throw capturedError }
    }

    /// Performs process-start recovery exactly when the production engine is
    /// ready to own operation execution. Additional controllers remain passive.
    func performLaunchRecovery() throws {
        launchRecoveryLock.lock()
        defer { launchRecoveryLock.unlock() }
        guard !launchRecoveryCompleted else { return }
        do {
            try launchRecoveryAttempt()
            try recoverInterruptedMailOperations()
            launchRecoveryCompleted = true
        } catch {
            throw MailPersistenceError.operationRecoveryFailed(error)
        }
    }

    private func prepareDeletion(_ draft: NSManagedObject, requestID: UUID) -> Bool {
        let state = draft.value(forKey: "syncState") as? String ?? "dirty"
        if state == "deletePending" {
            return draft.value(forKey: "pendingOperationRequestID") as? String == requestID.uuidString
                && draft.value(forKey: "gmailDraftID") as? String != nil
        }
        guard let remote = draft.value(forKey: "gmailDraftID") as? String else { return state == "dirty" }
        guard !remote.isEmpty, !["creating", "createUncertain"].contains(state) else { return false }
        draft.setValue("deletePending", forKey: "syncState")
        draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
        draft.setValue(state, forKey: "preDeleteSyncState")
        return true
    }
}
