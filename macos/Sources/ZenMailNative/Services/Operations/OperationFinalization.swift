// SPDX-License-Identifier: MIT

import Foundation

extension MailOperationExecutor {
    func operationClaim(
        id: String,
        input: DecodedInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) throws -> MailOperationClaimRequest {
        let accountHash = try auditHasher.hash(domain: "account", value: context.accountID)
        let inputFingerprint = try auditHasher.hash(
            domain: "input:\(id)",
            value: String(decoding: try input.canonicalData(), as: UTF8.self)
        )
        var resourceHashes: [MailOperationResourceHash] = []
        if let threadID = input.threadID {
            resourceHashes.append(MailOperationResourceHash(
                kind: "thread",
                hash: try auditHasher.hash(domain: "thread", value: threadID)
            ))
        }
        if let draftID = input.draftID {
            resourceHashes.append(MailOperationResourceHash(
                kind: "draft",
                hash: try auditHasher.hash(domain: "draft", value: draftID)
            ))
        }
        let actorKind: String
        let actorSessionHash: String?
        switch context.actor {
        case .user:
            actorKind = "user"
            actorSessionHash = nil
        case .notification:
            actorKind = "notification"
            actorSessionHash = nil
        case .appIntent:
            actorKind = "appIntent"
            actorSessionHash = nil
        }
        return MailOperationClaimRequest(
            accountID: context.accountID,
            requestID: context.requestID,
            operationID: id,
            inputFingerprint: inputFingerprint,
            resourceKind: input.threadID == nil ? (input.draftID == nil ? nil : "draft") : "thread",
            recoveryDraftID: id == "deleteDraft" || id == "createDraft"
                ? input.draftID
                : nil,
            audit: MailOperationAuditMetadata(
                accountHash: accountHash,
                resourceHashes: resourceHashes,
                actorKind: actorKind,
                actorSessionHash: actorSessionHash,
                risk: descriptor.risk
            )
        )
    }

    func createUncertainReconciliation(
        id: String,
        input: DecodedInput,
        context: MailOperationContext,
        claim: MailOperationClaimRequest,
        monotonicStart: Int64
    ) -> MailOperationEnvelope? {
        guard id == "deleteDraft", let draftID = input.draftID else {
            return nil
        }
        let envelope = failureEnvelope(
            id: id,
            context: context,
            code: .executionFailed,
            reason: "reconciliationRequired",
            field: "draftID"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let envelopeData = try? encoder.encode(envelope) else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
        let monotonicEnd = monotonicClock.nowMilliseconds()
        let duration = MailOperationDuration.milliseconds(
            start: monotonicStart,
            end: monotonicEnd
        )
        let result = persistence.failCreateUncertainOperation(
            draftID: draftID,
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: .failed,
                envelopeData: envelopeData,
                resultCode: .failure(.executionFailed),
                approvalOutcome: .notEvaluated,
                durationMilliseconds: duration
            ),
            transitionFromCreating: false
        )
        switch result {
        case .finalized:
            return envelope
        case .mismatch:
            return nil
        case .resumable, .persistenceFailure:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
    }

    func approvalFailure(
        for outcome: MailOperationApprovalOutcome
    ) -> MailOperationFailure? {
        switch outcome {
        case .approved, .notRequired:
            return nil
        case .denied:
            return MailOperationFailure(code: .approvalDenied, reason: "deniedApproval", field: "approval")
        case .consumed:
            return MailOperationFailure(code: .approvalDenied, reason: "consumedApproval", field: "approval")
        case .missing, .notEvaluated:
            return MailOperationFailure(code: .approvalRequired, reason: "missingApproval", field: "approval")
        }
    }

    func finalize(
        _ envelope: MailOperationEnvelope,
        claim: MailOperationClaimRequest,
        descriptor: MailOperationDescriptor,
        approvalOutcome: MailOperationApprovalOutcome,
        monotonicStart: Int64
    ) -> MailOperationEnvelope {
        let persistEnvelope: Bool
        switch envelope.outcome {
        case .success:
            persistEnvelope = descriptor.risk != .read
        case .failure:
            persistEnvelope = true
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard !persistEnvelope || (try? encoder.encode(envelope)) != nil else {
            return failureEnvelope(
                id: envelope.operationID,
                context: MailOperationContext(
                    accountID: claim.accountID,
                    requestID: claim.requestID,
                    actor: .user,
                    grantedScope: .mailboxReadOnly(accountID: claim.accountID)
                ),
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
        let envelopeData = persistEnvelope ? try? encoder.encode(envelope) : nil
        let state: MailOperationRecordState
        let resultCode: MailOperationResultCode
        switch envelope.outcome {
        case .success:
            state = .completed
            resultCode = .success
        case .failure(let failure):
            state = .failed
            resultCode = .failure(failure.code)
        }
        let monotonicEnd = monotonicClock.nowMilliseconds()
        let duration = MailOperationDuration.milliseconds(
            start: monotonicStart,
            end: monotonicEnd
        )
        let result = persistence.finalizeMailOperation(MailOperationFinalizeRequest(
            accountID: claim.accountID,
            requestID: claim.requestID,
            operationID: claim.operationID,
            inputFingerprint: claim.inputFingerprint,
            state: state,
            envelopeData: envelopeData,
            resultCode: resultCode,
            approvalOutcome: approvalOutcome,
            durationMilliseconds: duration
        ))
        guard result == .finalized else {
            return MailOperationEnvelope(
                operationID: envelope.operationID,
                requestID: claim.requestID,
                outcome: .failure(MailOperationFailure(
                    code: .executionFailed,
                    reason: "persistenceFailure",
                    field: nil
                ))
            )
        }
        return envelope
    }
}
