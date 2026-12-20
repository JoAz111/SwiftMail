// SPDX-License-Identifier: MIT

import Foundation

extension MailOperationExecutor {
    /// All durable work after claiming a request uses this same identity and clock.
    private struct Execution {
        let descriptor: MailOperationDescriptor
        let input: DecodedInput
        let context: MailOperationContext
        let claim: MailOperationClaimRequest
        let started: Int64
        var id: String { claim.operationID }
    }

    func executeWithLease(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        func fail(_ code: MailOperationFailureCode, _ reason: String? = nil, _ field: String? = nil) -> MailOperationEnvelope {
            failureEnvelope(id: id, context: context, code: code, reason: reason, field: field)
        }
        guard !Task.isCancelled else { return fail(.cancelled) }
        guard let descriptor = catalog.descriptor(id: id) else {
            return fail(.unsupportedOperation, "unknownOperation", "id")
        }
        guard Self.implementedOperationIDs.contains(id) else {
            return fail(.unsupportedOperation, "unavailableImplementation", "id")
        }
        guard input.count <= Self.inputByteLimit else { return fail(.invalidInput, "tooLong", "input") }
        guard let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else {
            return fail(.invalidInput, "malformedJSON", "input")
        }
        if let key = Self.privilegedKeys.first(where: object.keys.contains) {
            return fail(.invalidInput, "privilegedField", key)
        }
        guard let decoded = try? decodeInput(id: id, data: input) else {
            return fail(.invalidInput, "malformedJSON", "input")
        }
        guard decoded.schemaVersion == 1 else { return fail(.invalidInput, "schemaVersion", "schemaVersion") }
        if let failure = validateInput(decoded, descriptor: descriptor) ?? validateContext(context) {
            return envelope(id: id, context: context, failure: failure)
        }
        let scopeFailure = authorize(id: id, input: decoded, context: context)
        guard let claim = try? operationClaim(id: id, input: decoded, descriptor: descriptor, context: context) else {
            return fail(.executionFailed, "auditKeyUnavailable")
        }
        guard !Task.isCancelled else { return fail(.cancelled) }

        // A replay must return the previously committed outcome without consuming approval again.
        let resumed: MailOperationApprovalOutcome?
        switch persistence.claimMailOperation(claim) {
        case .won: resumed = nil
        case .resumedDelete(let approval): resumed = approval
        case .terminalReplay(let data):
            guard let replay = try? JSONDecoder().decode(MailOperationEnvelope.self, from: data),
                  replay.operationID == id, replay.requestID == context.requestID else {
                return fail(.executionFailed, "persistenceFailure")
            }
            return replay
        case .terminalReadWithoutReplay: return fail(.resultNotReplayable, nil, "requestID")
        case .inProgress:
            return createUncertainReconciliation(id: id, input: decoded, context: context,
                claim: claim, monotonicStart: monotonicClock.nowMilliseconds())
                ?? fail(.operationInProgress, nil, "requestID")
        case .conflict: return fail(.idempotencyConflict, nil, "requestID")
        case .accountNotFound: return fail(.accountNotFound, nil, "accountID")
        case .persistenceFailure: return fail(.executionFailed, "persistenceFailure")
        }
        let job = Execution(descriptor: descriptor, input: decoded, context: context,
                            claim: claim, started: monotonicClock.nowMilliseconds())
        return await executeClaim(job, resumed: resumed, scopeFailure: scopeFailure)
    }

    private func executeClaim(_ job: Execution, resumed: MailOperationApprovalOutcome?,
                              scopeFailure: MailOperationFailure?) async -> MailOperationEnvelope {
        var approval = MailOperationApprovalOutcome.notEvaluated
        func reject(_ failure: MailOperationFailure) -> MailOperationEnvelope {
            let result = envelope(id: job.id, context: job.context, failure: failure)
            return finalize(result, claim: job.claim, descriptor: job.descriptor,
                            approvalOutcome: approval, monotonicStart: job.started)
        }
        if job.descriptor.risk == .read, Task.isCancelled {
            return reject(.init(code: .cancelled, reason: nil, field: nil))
        }
        if let scopeFailure { return reject(scopeFailure) }
        if let result = createUncertainReconciliation(id: job.id, input: job.input, context: job.context,
                                                    claim: job.claim, monotonicStart: job.started) {
            return result
        }
        if job.id == "deleteDraft", let draftID = job.input.draftID,
           let draft = try? persistence.draft(accountID: job.context.accountID, draftID: draftID),
           draft.syncState == .creating || draft.syncState == .createUncertain {
            return reject(.init(code: .executionFailed, reason: "reconciliationRequired", field: "draftID"))
        }

        approval = resumed ?? .notRequired
        if Self.requiresApproval(risk: job.descriptor.risk, actor: job.context.actor) {
            if resumed == nil {
                approval = await approvalStore.consume(accountID: job.context.accountID,
                    requestID: job.context.requestID, operationID: job.id)
            }
            if let failure = approvalFailure(for: approval) { return reject(failure) }
        }
        var expectation: MailOperationDeleteCoordinationExpectation = resumed == nil ? .generic : .required
        if job.id == "deleteDraft", resumed == nil, let draftID = job.input.draftID {
            switch persistence.persistMailOperationApproval(for: job.claim, draftID: draftID, outcome: approval) {
            case .preparedNativeDraft, .alreadyPreparedNativeDraft: expectation = .required
            case .recorded, .alreadyRecorded, .invalidDraftState: expectation = .generic
            case .mismatch, .persistenceFailure:
                return reject(.init(code: .executionFailed, reason: "persistenceFailure", field: nil))
            }
        }
        if case .snooze(let input) = job.input, let failure = validateSnoozeTime(input.until) {
            return reject(failure)
        }
        if case .followUp(let input) = job.input, let due = input.dueAt, let failure = validateSnoozeTime(due) {
            return reject(failure)
        }
        return await dispatch(job, approval: approval, expectation: expectation)
    }

    private func dispatch(_ job: Execution, approval: MailOperationApprovalOutcome,
                          expectation: MailOperationDeleteCoordinationExpectation) async -> MailOperationEnvelope {
        let descriptor = job.descriptor
        let context = job.context
        let result: MailOperationEnvelope
        switch job.input {
        case .deleteDraft(let value):
            let (outcome, coordination) = await callDeleteEngine(value, descriptor: descriptor, context: context)
            return await finalizeDelete(outcome, draftID: value.draftID, coordination: coordination,
                expectation: expectation, claim: job.claim, descriptor: descriptor,
                approvalOutcome: approval, monotonicStart: job.started)
        case .draft(let value) where job.id == "createDraft":
            let (outcome, coordination) = await callCreateEngine(value, descriptor: descriptor, context: context)
            if let coordination {
                return finalizeCreate(outcome, draftID: value.draftID, coordination: coordination, claim: job.claim,
                    descriptor: descriptor, approvalOutcome: approval, monotonicStart: job.started)
            }
            result = outcome
        case .send(let value):
            result = await callSendEngine(value, descriptor: descriptor, context: context)
        case .respondToInvite(let value):
            result = await callRespondToInviteEngine(value, descriptor: descriptor, context: context)
        case .undoSend(let value):
            result = await callUndoSendEngine(value, descriptor: descriptor, context: context)
        case .draft(let value): result = await run(.updateDraft(value), job)
        case .search(let value): result = await run(.search(value), job)
        case .getThread(let value): result = await run(.getThread(value), job)
        case .getMessages(let value): result = await run(.getMessages(value), job)
        case .thread(let value): result = await run(.thread(value), job)
        case .label(let value): result = await run(.label(value), job)
        case .snooze(let value): result = await run(.snooze(value), job)
        case .followUp(let value): result = await run(.followUp(value), job)
        }
        return finalize(result, claim: job.claim, descriptor: descriptor,
                        approvalOutcome: approval, monotonicStart: job.started)
    }

    private func run(_ input: StandardEngineInput, _ job: Execution) async -> MailOperationEnvelope {
        await callEngine(id: job.id, input: input, descriptor: job.descriptor, context: job.context)
    }
}
