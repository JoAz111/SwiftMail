// SPDX-License-Identifier: MIT

import Foundation

extension MailOperationExecutor {
    func finalizeDelete(
        _ envelope: MailOperationEnvelope,
        draftID: String,
        coordination: MailOperationDeleteCoordinationOutcome?,
        expectation: MailOperationDeleteCoordinationExpectation,
        claim: MailOperationClaimRequest,
        descriptor: MailOperationDescriptor,
        approvalOutcome: MailOperationApprovalOutcome,
        monotonicStart: Int64
    ) async -> MailOperationEnvelope {
        guard expectation == .required else {
            return finalize(
                envelope, claim: claim, descriptor: descriptor, approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }
        let persistenceFailure = {
            self.failureEnvelope(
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
        guard let coordination else { return persistenceFailure() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let envelopeData = try? encoder.encode(envelope) else { return persistenceFailure() }
        let duration = MailOperationDuration.milliseconds(
            start: monotonicStart,
            end: monotonicClock.nowMilliseconds()
        )
        let (state, resultCode, storedEnvelopeData) = deletionResult(coordination, envelope, envelopeData)
        let result = persistence.coordinateDeleteDraftOperation(
            draftID: draftID,
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID, requestID: claim.requestID, operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint, state: state, envelopeData: storedEnvelopeData,
                resultCode: resultCode, approvalOutcome: approvalOutcome, durationMilliseconds: duration
            ),
            outcome: coordination
        )
        if result == .finalized {
            if coordination == .succeeded || coordination == .localSucceeded {
                do {
                    try await engine.discardStagedOutgoingDraft(accountID: claim.accountID, draftID: draftID)
                    try persistence.deleteMetaValue(
                        accountID: claim.accountID,
                        key: MailPersistenceController.outgoingAttachmentDraftCleanupMetaKeyPrefix
                            + draftID
                    )
                } catch {
                    AppLog.send.error("outgoing draft staging cleanup failed after durable delete finalization: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
            return envelope
        }
        if result == .resumable { return envelope }
        return persistenceFailure()
    }

    func callDeleteEngine(
        _ value: DeleteDraftInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> (MailOperationEnvelope, MailOperationDeleteCoordinationOutcome?) {
        do {
            let result = try await engine.deleteDraft(
                id: value.draftID,
                accountID: context.accountID,
                requestID: context.requestID
            )
            let envelope = MailOperationEnvelope(
                operationID: descriptor.id,
                requestID: context.requestID,
                outcome: .success(
                    outputSchema: descriptor.outputSchema,
                    output: .deleteDraft(disposition: operationDeleteDisposition(result))
                )
            )
            let coordination: MailOperationDeleteCoordinationOutcome? = result == .localTombstoned
                ? .localSucceeded : .succeeded
            return (envelope, coordination)
        } catch NativeDraftDeletionError.cancelled {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .cancelled, reason: nil, field: nil
                ),
                .transient
            )
        } catch NativeDraftDeletionError.transient {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .executionFailed, reason: "engineFailure", field: nil
                ),
                .transient
            )
        } catch NativeDraftDeletionError.permanent {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .executionFailed, reason: "engineFailure", field: nil
                ),
                .permanentFailure
            )
        } catch let error as SwiftMailExplicitOperationError {
            return (
                mapExplicitEngineError(
                    error,
                    id: descriptor.id,
                    input: .deleteDraft(value),
                    context: context
                ),
                nil
            )
        } catch {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .executionFailed, reason: "engineFailure", field: nil
                ),
                .permanentFailure
            )
        }
    }

    private func deletionResult(
        _ coordination: MailOperationDeleteCoordinationOutcome,
        _ envelope: MailOperationEnvelope,
        _ data: Data
    ) -> (MailOperationRecordState, MailOperationResultCode, Data?) {
        switch coordination {
        case .succeeded, .localSucceeded:
            return (.completed, .success, data)
        case .permanentFailure:
            if case .failure(let failure) = envelope.outcome {
                return (.failed, .failure(failure.code), data)
            }
            return (.failed, .failure(.executionFailed), data)
        case .transient:
            return (.failed, .failure(.executionFailed), nil)
        }
    }
}
