// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func applyTerminalFinalize(
        _ finalize: MailOperationFinalizeRequest,
        to record: NSManagedObject
    ) {
        record.setValue(finalize.state.rawValue, forKey: "state")
        record.setValue(finalize.envelopeData, forKey: "envelopeData")
        record.setValue(finalize.resultCode.persistedValue, forKey: "resultCode")
        record.setValue(finalize.approvalOutcome.rawValue, forKey: "approvalOutcome")
        record.setValue(operationWallClock.now(), forKey: "completedAt")
        record.setValue(max(Int64(0), finalize.durationMilliseconds), forKey: "durationMilliseconds")
    }

    func inspectMailOperationAfterClaimConflict(
        _ claim: MailOperationClaimRequest
    ) -> MailOperationClaimResult {
        let context = newOperationContext()
        var result = MailOperationClaimResult.persistenceFailure
        context.performAndWait {
            do {
                guard let existing = try fetchMailOperationRecord(
                    accountID: claim.accountID,
                    requestID: claim.requestID,
                    in: context
                ) else {
                    return
                }
                result = try inspectMailOperationRecord(existing, for: claim, in: context)
            } catch {
                result = .persistenceFailure
            }
        }
        return result
    }

    func inspectMailOperationRecord(
        _ record: NSManagedObject,
        for claim: MailOperationClaimRequest,
        in context: NSManagedObjectContext
    ) throws -> MailOperationClaimResult {
        guard
            record.value(forKey: "operationID") as? String == claim.operationID,
            record.value(forKey: "inputFingerprint") as? String == claim.inputFingerprint
        else { return .conflict }
        guard
            let rawState = record.value(forKey: "state") as? String,
            let state = MailOperationRecordState(rawValue: rawState)
        else { return .persistenceFailure }
        switch state {
        case .inProgress:
            return .inProgress
        case .resumable:
            return try resumeDraftOperation(record, claim: claim, in: context)
        case .completed, .failed:
            if let envelope = record.value(forKey: "envelopeData") as? Data {
                return .terminalReplay(envelope)
            }
            guard
                state == .completed,
                record.value(forKey: "resultCode") as? String == "success",
                record.value(forKey: "risk") as? String == MailOperationRisk.read.rawValue
            else { return .persistenceFailure }
            return .terminalReadWithoutReplay
        }
    }

    func fetchMailOperationRecord(
        accountID: String,
        requestID: UUID,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND requestID == %@",
            accountID,
            requestID.uuidString
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func resumeDraftOperation(_ record: NSManagedObject, claim: MailOperationClaimRequest,
                                      in context: NSManagedObjectContext) throws -> MailOperationClaimResult {
        guard claim.resourceKind == "draft", let draftID = claim.recoveryDraftID else {
            return .persistenceFailure
        }
        let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
        if claim.operationID == "deleteDraft" {
            draftRequest.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@ AND syncState == %@ AND pendingOperationRequestID == %@ AND tombstoned == YES",
                claim.accountID, draftID, "deletePending", claim.requestID.uuidString
            )
        } else if claim.operationID == "createDraft" {
            draftRequest.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@ AND tombstoned == NO",
                claim.accountID,
                draftID
            )
        } else { return .persistenceFailure }
        draftRequest.fetchLimit = 1
        let draft = try context.fetch(draftRequest).first
        if claim.operationID == "deleteDraft", draft == nil { return .persistenceFailure }
        if claim.operationID == "createDraft" {
            guard let draft else { return .persistenceFailure }
            let state = draft.value(forKey: "syncState") as? String
            let owner = draft.value(forKey: "pendingOperationRequestID") as? String
            let uncertain = state == "createUncertain"
            let eligibleNoMatch = state == "dirty"
                && draft.value(forKey: "gmailDraftID") == nil
                && (draft.value(forKey: "requiresRemoteCreate") as? Bool) == true
                && owner == nil
            let remoteKnown = ["synced", "dirty"].contains(state)
                && draft.value(forKey: "gmailDraftID") != nil
            guard uncertain || eligibleNoMatch || remoteKnown else { return .persistenceFailure }
        }
        guard
            let rawApproval = record.value(forKey: "approvalOutcome") as? String,
            var approval = MailOperationApprovalOutcome(rawValue: rawApproval)
        else { return .persistenceFailure }
        if claim.operationID == "createDraft", approval == .notEvaluated {
            // Draft writes never require approval. A crash can occur after
            // the claim save but before the executor persists its ordinary
            // `notRequired` outcome, so normalize it only after validating
            // the exact durable create lifecycle row above.
            approval = .notRequired
            record.setValue(approval.rawValue, forKey: "approvalOutcome")
        }
        guard approval == .approved || approval == .notRequired else { return .persistenceFailure }
        record.setValue(MailOperationRecordState.inProgress.rawValue, forKey: "state")
        try context.save()
        if claim.operationID == "createDraft" { return .won }
        return .resumedDelete(approvalOutcome: approval)
    }
}
