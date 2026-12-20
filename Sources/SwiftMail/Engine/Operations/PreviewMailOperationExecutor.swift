// SPDX-License-Identifier: MIT

import Foundation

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
        } catch let error as SwiftMailExplicitOperationError {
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

    func failure(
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
