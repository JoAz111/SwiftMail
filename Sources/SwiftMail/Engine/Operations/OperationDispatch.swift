// SPDX-License-Identifier: MIT

import Foundation

extension MailOperationExecutor {
    func callEngine(
        id: String,
        input: StandardEngineInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        do {
            let output: MailOperationOutput
            switch input {
            case .search(let value):
                let page = try await engine.searchThreads(
                    query: value.query, pageToken: value.pageToken, limit: value.limit,
                    accountID: context.accountID
                )
                output = .searchMail(threads: page.threads.map(operationThread), nextPageToken: page.nextPageToken)
            case .getThread(let value):
                guard
                    let thread = try await engine.thread(id: value.threadID, accountID: context.accountID)
                else { return resourceNotFoundEnvelope(id: id, context: context, field: "threadID") }
                output = .getThread(thread: operationThread(thread))
            case .getMessages(let value):
                let messages = try await engine.messages(
                    threadID: value.threadID,
                    limit: value.limit,
                    accountID: context.accountID
                )
                output = .getThreadMessages(messages: messages.map(operationMessage))
            case .thread(let value):
                output = try await callThreadMutation(id: id, threadID: value.threadID, context: context)
            case .label(let value):
                output = try await mutateLabel(id, value, context)
            case .snooze(let value):
                let result = try await engine.snooze(
                    threadID: value.threadID, until: value.until, accountID: context.accountID,
                    requestID: context.requestID
                )
                output = .mailboxMutation(disposition: operationDisposition(result))
            case .followUp(let value):
                let result = try await engine.setFollowUpReminder(
                    threadID: value.threadID, dueAt: value.dueAt, accountID: context.accountID,
                    requestID: context.requestID
                )
                output = .mailboxMutation(disposition: operationDisposition(result))
            case .updateDraft(let value):
                let record = try await updateDraft(value, context)
                guard let draftOutput = operationDraft(record) else {
                    return failureEnvelope(
                        id: id, context: context, code: .executionFailed,
                        reason: "reconciliationRequired", field: "draftID"
                    )
                }
                output = draftOutput
            }
            return MailOperationEnvelope(
                operationID: id,
                requestID: context.requestID,
                outcome: .success(outputSchema: descriptor.outputSchema, output: output)
            )
        } catch is CancellationError {
            return failureEnvelope(id: id, context: context, code: .cancelled, reason: nil, field: nil)
        } catch let error as SwiftMailExplicitOperationError {
            return mapExplicitEngineError(error, id: id, input: input.decodedInput, context: context)
        } catch {
            return failureEnvelope(
                id: id, context: context, code: .executionFailed, reason: "engineFailure",
                field: nil
            )
        }
    }

    func callSendEngine(
        _ value: SendMailInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        let executeAfter = wallClock.now().addingTimeInterval(TimeInterval(value.delaySeconds))
        do {
            let receipt = try await engine.scheduleSend(
                value.email,
                executeAfter: executeAfter,
                accountID: context.accountID,
                requestID: context.requestID
            )
            return MailOperationEnvelope(
                operationID: descriptor.id,
                requestID: context.requestID,
                outcome: .success(
                    outputSchema: descriptor.outputSchema,
                    output: .send(
                        actionID: receipt.actionID,
                        executeAfterMilliseconds: Int64(
                            receipt.executeAfter.timeIntervalSince1970 * 1_000
                        ),
                        pending: receipt.pending
                    )
                )
            )
        } catch let error as SwiftMailExplicitOperationError {
            return mapExplicitEngineError(
                error,
                id: descriptor.id,
                input: .send(value),
                context: context
            )
        } catch {
            return failureEnvelope(
                id: descriptor.id,
                context: context,
                code: .executionFailed,
                reason: "engineFailure",
                field: nil
            )
        }
    }

    private func mutateLabel(
        _ id: String, _ value: LabelThreadInput, _ context: MailOperationContext
    ) async throws -> MailOperationOutput {
        let result: NativeMailboxActionResult
        if id == "applyLabel" {
            result = try await engine.applyLabel(
                threadID: value.threadID, labelID: value.labelID, accountID: context.accountID,
                requestID: context.requestID
            )
        } else {
            result = try await engine.removeLabel(
                threadID: value.threadID, labelID: value.labelID, accountID: context.accountID,
                requestID: context.requestID
            )
        }
        return .mailboxMutation(disposition: operationDisposition(result))
    }

    private func updateDraft(
        _ value: DraftOperationInput, _ context: MailOperationContext
    ) async throws -> DraftRecord {
        let request = DraftSaveRequest(
            draftID: value.draftID, mode: value.mode, threadID: value.threadID,
            replyToRFCMessageID: value.replyToRFCMessageID, to: value.to, cc: value.cc,
            bcc: value.bcc, subject: value.subject, bodyHTML: value.bodyHTML,
            attachments: value.attachments
        )
        return try await engine.updateDraft(
            request,
            accountID: context.accountID,
            requestID: context.requestID
        )
    }
}
