// SPDX-License-Identifier: MIT
//
// This file defines the Mail Operation UI Runtime service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

enum MailOperationAdapterLocalError: Equatable, Sendable {
    case missingAccount
    case emptyResource
    case staleAccount
    case staleRequest
    case unexpectedOutput
}

enum MailOperationAdapterResult<Value: Equatable & Sendable>: Equatable, Sendable {
    case success(value: Value, envelope: MailOperationEnvelope)
    case executorFailure(MailOperationEnvelope)
    case localFailure(MailOperationAdapterLocalError)
}

enum MailDraftRestoreResult: Equatable, Sendable {
    case success(DraftRecord?)
    case localFailure(MailOperationAdapterLocalError)
}

struct MailOperationDraftResult: Equatable, Sendable {
    let disposition: MailOperationDraftDisposition
    let syncState: MailOperationDraftSyncState
}

protocol MailOperationExecuting: Sendable {
    func execute(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope
}

protocol MailOperationUIOperating: MailOperationExecuting {
    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope
    func executeDirectUserSend(
        _ input: SendMailInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope
    func executeDirectUserInviteResponse(
        _ input: RespondToInviteInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope
}

extension MailOperationUIOperating {
    func executeDirectUserInviteResponse(
        _ input: RespondToInviteInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await executeInviteResponseWithoutRegistration(
            input,
            accountID: accountID,
            requestID: requestID
        )
    }

    func executeDirectUserSend(
        _ input: SendMailInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        guard let draftID = input.email.draftID,
              let data = try? JSONEncoder().encode(input) else {
            return MailOperationEnvelope(
                operationID: "sendMail",
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "encodingFailed",
                    field: "input"
                ))
            )
        }
        return await execute(
            id: "sendMail",
            input: data,
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }
}

extension MailOperationExecutor: MailOperationExecuting {}

actor RequestScopedMailOperationApprovalStore: MailOperationApprovalStore {
    private struct Approval: Hashable {
        let accountID: String
        let requestID: UUID
        let operationID: String
    }

    private var approvals: Set<Approval> = []
    private var approvalOrder: [Approval] = []
    private var consumed: Set<Approval> = []
    private var consumedOrder: [Approval] = []
    /// Bounds are defense-in-depth only: eviction always degrades to
    /// fail-closed `.missing`; executor receipts remain the replay authority.
    private static let consumedLimit = 1_024
    private static let approvalLimit = 1_024

    func registerUserDelete(
        accountID: String,
        requestID: UUID,
        operationID: String,
        actor: MailOperationActor
    ) {
        registerDirectUserOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: operationID,
            actor: actor
        )
    }

    func registerDirectUserOperation(
        accountID: String,
        requestID: UUID,
        operationID: String,
        actor: MailOperationActor
    ) {
        guard actor == .user,
              ["deleteDraft", "sendMail", "respondToInvite"].contains(operationID) else { return }
        let approval = Approval(accountID: accountID, requestID: requestID, operationID: operationID)
        guard approvals.insert(approval).inserted else { return }
        approvalOrder.append(approval)
        if approvalOrder.count > Self.approvalLimit {
            approvals.remove(approvalOrder.removeFirst())
        }
    }

    func consume(accountID: String, requestID: UUID, operationID: String) -> MailOperationApprovalOutcome {
        let approval = Approval(accountID: accountID, requestID: requestID, operationID: operationID)
        if consumed.contains(approval) { return .consumed }
        guard approvals.remove(approval) != nil else { return .missing }
        approvalOrder.removeAll { $0 == approval }
        consumed.insert(approval)
        consumedOrder.append(approval)
        if consumedOrder.count > Self.consumedLimit {
            consumed.remove(consumedOrder.removeFirst())
        }
        return .approved
    }
}

actor MailOperationUIRuntimeExecutor: MailOperationUIOperating {
    private let executor: any MailOperationExecuting
    private let approvalStore: RequestScopedMailOperationApprovalStore

    init(
        executor: any MailOperationExecuting,
        approvalStore: RequestScopedMailOperationApprovalStore
    ) {
        self.executor = executor
        self.approvalStore = approvalStore
    }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await approvalStore.registerUserDelete(
            accountID: accountID,
            requestID: requestID,
            operationID: "deleteDraft",
            actor: .user
        )
        let input: Data
        do {
            input = try JSONEncoder().encode(DeleteDraftInput(schemaVersion: 1, draftID: draftID))
        } catch {
            return MailOperationEnvelope(
                operationID: "deleteDraft",
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "encodingFailed",
                    field: "input"
                ))
            )
        }
        return await executor.execute(
            id: "deleteDraft",
            input: input,
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func executeDirectUserSend(
        _ input: SendMailInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        guard let draftID = input.email.draftID else {
            return MailOperationEnvelope(
                operationID: "sendMail",
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "empty",
                    field: "draftID"
                ))
            )
        }
        await approvalStore.registerDirectUserOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: "sendMail",
            actor: .user
        )
        guard let data = try? JSONEncoder().encode(input) else {
            return MailOperationEnvelope(
                operationID: "sendMail",
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "encodingFailed",
                    field: "input"
                ))
            )
        }
        return await executor.execute(
            id: "sendMail",
            input: data,
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: accountID, draftIDs: [draftID])
            )
        )
    }

    func executeDirectUserInviteResponse(
        _ input: RespondToInviteInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        await approvalStore.registerDirectUserOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: "respondToInvite",
            actor: .user
        )
        return await executeInviteResponseWithoutRegistration(
            input,
            accountID: accountID,
            requestID: requestID
        )
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        await executor.execute(id: id, input: input, context: context)
    }
}

private extension MailOperationUIOperating {
    func executeInviteResponseWithoutRegistration(
        _ input: RespondToInviteInput,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        guard let data = try? JSONEncoder().encode(input) else {
            return MailOperationEnvelope(
                operationID: "respondToInvite",
                requestID: requestID,
                outcome: .failure(MailOperationFailure(
                    code: .invalidInput,
                    reason: "encodingFailed",
                    field: "input"
                ))
            )
        }
        return await execute(
            id: "respondToInvite",
            input: data,
            context: MailOperationContext(
                accountID: accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .thread(accountID: accountID, threadID: input.threadID)
            )
        )
    }
}

#if DEBUG
actor PreviewMailOperationExecutor: MailOperationExecuting {
    private let state: PreviewMailState

    init(state: PreviewMailState = PreviewMailState()) {
        self.state = state
    }

    func execute(id: String, input: Data, context: MailOperationContext) async -> MailOperationEnvelope {
        let output: MailOperationOutput
        do {
            switch id {
            case "searchMail":
                output = .searchMail(threads: [], nextPageToken: nil)
            case "archiveThread":
                let value = try JSONDecoder().decode(ThreadOperationInput.self, from: input)
                try await state.archive(threadID: value.threadID, accountID: context.accountID)
                output = .mailboxMutation(disposition: .accepted)
            case "createDraft", "updateDraft":
                output = .draft(disposition: .localSaved, syncState: .dirty)
            case "deleteDraft":
                output = .deleteDraft(disposition: .localTombstoned)
            case "sendMail":
                let value = try JSONDecoder().decode(SendMailInput.self, from: input)
                let executeAfter = Date().addingTimeInterval(TimeInterval(max(0, value.delaySeconds)))
                let receipt = try await state.scheduleSend(
                    value.email,
                    executeAfter: executeAfter,
                    accountID: context.accountID
                )
                output = .send(
                    actionID: receipt.actionID,
                    executeAfterMilliseconds: Int64(
                        receipt.executeAfter.timeIntervalSince1970 * 1_000
                    ),
                    pending: receipt.pending
                )
            case "undoSend":
                let value = try JSONDecoder().decode(UndoSendInput.self, from: input)
                let email = try await state.cancelScheduledSend(
                    actionID: value.actionID,
                    accountID: context.accountID
                )
                output = .undoSend(
                    disposition: email == nil ? .alreadySent : .cancelled,
                    email: email
                )
            default:
                output = .mailboxMutation(disposition: .accepted)
            }
        } catch let error as ZenMailExplicitOperationError {
            return failure(
                id: id,
                requestID: context.requestID,
                code: error == .accountNotFound ? .accountNotFound : .executionFailed
            )
        } catch is DecodingError {
            return failure(
                id: id,
                requestID: context.requestID,
                code: .invalidInput
            )
        } catch {
            return failure(
                id: id,
                requestID: context.requestID,
                code: .executionFailed
            )
        }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .success(
                outputSchema: MailOperationSchema(name: "\(id).output", version: 1),
                output: output
            )
        )
    }

    private func failure(
        id: String,
        requestID: UUID,
        code: MailOperationFailureCode
    ) -> MailOperationEnvelope {
        MailOperationEnvelope(
            operationID: id,
            requestID: requestID,
            outcome: .failure(MailOperationFailure(
                code: code,
                reason: nil,
                field: nil
            ))
        )
    }
}
#endif
