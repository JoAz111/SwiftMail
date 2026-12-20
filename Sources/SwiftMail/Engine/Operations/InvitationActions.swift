// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

extension MailOperationExecutor {
    func callRespondToInviteEngine(
        _ value: RespondToInviteInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        do {
            guard let account = try persistence.accounts().first(where: { $0.id == context.accountID }) else {
                return failureEnvelope(
                    id: descriptor.id, context: context, code: .accountNotFound, reason: nil,
                    field: "accountID"
                )
            }
            guard let message = try persistence.messageProjection(
                accountID: context.accountID, threadID: value.threadID
            ).first(where: { $0.gmailMessageID == value.messageID }),
                let invite = message.calendarInvite,
                invite.method == .request,
                let organizer = invite.organizer else {
                return failureEnvelope(
                    id: descriptor.id, context: context, code: .resourceNotFound,
                    reason: "invitationUnavailable", field: "messageID"
                )
            }
            let reply = try ICSReplyBuilder.build(
                invite: invite, attendeeEmail: account.email, attendeeName: account.displayName,
                response: value.response
            )
            let responseText: String
            switch value.response {
            case .accepted: responseText = "Accepted"
            case .tentative: responseText = "Maybe"
            case .declined: responseText = "Declined"
            }
            let subject = message.subject.lowercased().hasPrefix("re:")
                ? message.subject
                : "Re: \(message.subject)"
            let email = OutgoingEmail(
                to: [organizer.email], subject: subject,
                bodyHTML: "<p>\(responseText): \(escapeHTML(invite.summary))</p>",
                replyToRFCMessageID: message.rfcMessageID, threadID: value.threadID,
                draftID: "calendar-rsvp:\(value.messageID):\(invite.sequence):\(value.response.rawValue)",
                calendarReply: reply
            )
            let receipt = try await engine.scheduleSend(
                email, executeAfter: wallClock.now(), accountID: context.accountID,
                requestID: context.requestID
            )
            return MailOperationEnvelope(
                operationID: descriptor.id,
                requestID: context.requestID,
                outcome: .success(
                    outputSchema: descriptor.outputSchema,
                    output: .send(
                        actionID: receipt.actionID,
                        executeAfterMilliseconds: Int64(receipt.executeAfter.timeIntervalSince1970 * 1_000),
                        pending: receipt.pending
                    )
                )
            )
        } catch let error as SwiftMailExplicitOperationError {
            return mapExplicitEngineError(
                error, id: descriptor.id, input: .respondToInvite(value), context: context
            )
        } catch {
            return failureEnvelope(
                id: descriptor.id, context: context, code: .executionFailed, reason: "engineFailure",
                field: nil
            )
        }
    }

    private func escapeHTML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    func callUndoSendEngine(
        _ value: UndoSendInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        do {
            let email = try await engine.cancelScheduledSend(
                actionID: value.actionID,
                accountID: context.accountID
            )
            return MailOperationEnvelope(
                operationID: descriptor.id,
                requestID: context.requestID,
                outcome: .success(
                    outputSchema: descriptor.outputSchema,
                    output: .undoSend(
                        disposition: email == nil ? .notCancelled : .cancelled,
                        email: email
                    )
                )
            )
        } catch let error as SwiftMailExplicitOperationError {
            return mapExplicitEngineError(
                error,
                id: descriptor.id,
                input: .undoSend(value),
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

    func callThreadMutation(
        id: String,
        threadID: String,
        context: MailOperationContext
    ) async throws -> MailOperationOutput {
        let result: NativeMailboxActionResult
        switch id {
        case "archiveThread":
            result = try await engine.archive(
                threadID: threadID,
                accountID: context.accountID,
                requestID: context.requestID
            )
        case "markRead":
            result = try await engine.markRead(
                threadID: threadID,
                accountID: context.accountID,
                requestID: context.requestID
            )
        case "markUnread":
            result = try await engine.markUnread(
                threadID: threadID,
                accountID: context.accountID,
                requestID: context.requestID
            )
        case "trashThread":
            result = try await engine.trash(
                threadID: threadID, accountID: context.accountID, requestID: context.requestID)
        case "untrashThread":
            result = try await engine.untrash(
                threadID: threadID, accountID: context.accountID, requestID: context.requestID)
        case "markSpam":
            result = try await engine.markSpam(
                threadID: threadID, accountID: context.accountID, requestID: context.requestID)
        case "unmarkSpam":
            result = try await engine.unmarkSpam(
                threadID: threadID, accountID: context.accountID, requestID: context.requestID)
        case "starThread":
            result = try await engine.star(
                threadID: threadID, accountID: context.accountID, requestID: context.requestID)
        case "unstarThread":
            result = try await engine.unstar(
                threadID: threadID, accountID: context.accountID, requestID: context.requestID)
        default:
            throw SwiftMailExplicitOperationError.unsupported
        }
        return .mailboxMutation(disposition: operationDisposition(result))
    }
}
