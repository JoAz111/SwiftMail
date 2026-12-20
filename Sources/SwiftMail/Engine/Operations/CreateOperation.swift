// SPDX-License-Identifier: MIT

import Foundation

extension MailOperationExecutor {
    func finalizeCreate(
        _ envelope: MailOperationEnvelope,
        draftID: String,
        coordination: CreateCoordination,
        claim: MailOperationClaimRequest,
        descriptor: MailOperationDescriptor,
        approvalOutcome: MailOperationApprovalOutcome,
        monotonicStart: Int64
    ) -> MailOperationEnvelope {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let envelopeData = try? encoder.encode(envelope) else {
            return finalize(
                envelope, claim: claim, descriptor: descriptor, approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }
        let state: MailOperationRecordState
        let resultCode: MailOperationResultCode
        let gmailDraftID: String?
        let threadID: String?
        let sentSnapshot: DraftSaveRequest?
        switch coordination {
        case .succeeded(let value, let valueThreadID, let valueSentSnapshot):
            state = .completed
            resultCode = .success
            gmailDraftID = value
            threadID = valueThreadID
            sentSnapshot = valueSentSnapshot
        case .uncertain:
            state = .resumable
            resultCode = .failure(.executionFailed)
            gmailDraftID = nil
            threadID = nil
            sentSnapshot = nil
        }
        let result = persistence.coordinateCreateDraftOperation(
            draftID: draftID,
            gmailDraftID: gmailDraftID,
            threadID: threadID,
            sentSnapshot: sentSnapshot,
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: state,
                envelopeData: envelopeData,
                resultCode: resultCode,
                approvalOutcome: approvalOutcome,
                durationMilliseconds: MailOperationDuration.milliseconds(
                    start: monotonicStart,
                    end: monotonicClock.nowMilliseconds()
                )
            )
        )
        guard result == .finalized || result == .resumable else {
            return failureEnvelope(
                id: envelope.operationID,
                context: MailOperationContext(
                    accountID: claim.accountID, requestID: claim.requestID, actor: .user,
                    grantedScope: .draftWrite(accountID: claim.accountID, draftIDs: [draftID])
                ),
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
        return envelope
    }

    func callCreateEngine(
        _ value: DraftOperationInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> (MailOperationEnvelope, CreateCoordination?) {
        let request = DraftSaveRequest(
            draftID: value.draftID, mode: value.mode, threadID: value.threadID,
            replyToRFCMessageID: value.replyToRFCMessageID, to: value.to, cc: value.cc,
            bcc: value.bcc, subject: value.subject, bodyHTML: value.bodyHTML,
            attachments: value.attachments
        )
        do {
            let record = try await engine.createDraft(
                request,
                accountID: context.accountID,
                requestID: context.requestID
            )
            guard let output = operationDraft(record) else {
                return (
                    failureEnvelope(
                        id: descriptor.id, context: context,
                        code: .executionFailed, reason: "reconciliationRequired", field: "draftID"
                    ),
                    nil
                )
            }
            guard let gmailDraftID = record.gmailDraftID, record.syncState == .synced else {
                return (
                    MailOperationEnvelope(
                        operationID: descriptor.id,
                        requestID: context.requestID,
                        outcome: .success(outputSchema: descriptor.outputSchema, output: output)
                    ),
                    nil
                )
            }
            return (
                MailOperationEnvelope(
                    operationID: descriptor.id,
                    requestID: context.requestID,
                    outcome: .success(outputSchema: descriptor.outputSchema, output: output)
                ),
                .succeeded(gmailDraftID: gmailDraftID, threadID: record.threadID, sentSnapshot: request)
            )
        } catch NativeDraftCreateError.uncertain {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .executionFailed, reason: "reconciliationRequired", field: "draftID"
                ),
                .uncertain
            )
        } catch let error as SwiftMailExplicitOperationError {
            return (
                mapExplicitEngineError(error, id: descriptor.id, input: .draft(value), context: context),
                nil
            )
        } catch {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .executionFailed, reason: "engineFailure", field: nil
                ),
                nil
            )
        }
    }
}
