// SPDX-License-Identifier: MIT

import Foundation

extension MailOperationExecutor {
    func mapExplicitEngineError(
        _ error: SwiftMailExplicitOperationError,
        id: String,
        input: DecodedInput,
        context: MailOperationContext
    ) -> MailOperationEnvelope {
        switch error {
        case .accountNotFound:
            return failureEnvelope(
                id: id, context: context, code: .accountNotFound, reason: nil, field: "accountID"
            )
        case .resourceNotFound:
            return resourceNotFoundEnvelope(
                id: id,
                context: context,
                field: input.draftID == nil ? "threadID" : "draftID"
            )
        case .threadHasNoMessages:
            return failureEnvelope(
                id: id, context: context, code: .executionFailed, reason: "threadHasNoMessages",
                field: "threadID"
            )
        case .tooManyThreadMessages:
            return failureEnvelope(
                id: id, context: context, code: .executionFailed, reason: "tooManyThreadMessages",
                field: "threadID"
            )
        case .previousActionFailed:
            return failureEnvelope(
                id: id, context: context, code: .executionFailed, reason: "previousActionFailed",
                field: "threadID"
            )
        case .alreadyExists:
            return failureEnvelope(
                id: id, context: context, code: .executionFailed, reason: "alreadyExists",
                field: "draftID"
            )
        case .reconciliationRequired:
            return failureEnvelope(
                id: id, context: context, code: .executionFailed, reason: "reconciliationRequired",
                field: "draftID"
            )
        case .unsupported:
            return failureEnvelope(
                id: id, context: context, code: .unsupportedOperation,
                reason: "unavailableImplementation", field: "id"
            )
        }
    }

    func operationThread(_ thread: MailThread) -> MailOperationThread {
        MailOperationThread(
            id: thread.id,
            sender: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            snippet: thread.snippet,
            timestamp: thread.date.map { Int64($0.timeIntervalSince1970) },
            isUnread: thread.isUnread,
            isStarred: thread.isStarred,
            messageCount: thread.messageCount,
            participantNames: thread.participantNames,
            attachmentNames: thread.attachmentNames,
            labelIDs: thread.labelIDs
        )
    }

    func operationMessage(_ message: MailMessage) -> MailOperationMessage {
        MailOperationMessage(
            id: message.id,
            threadID: message.threadID,
            senderName: message.senderName,
            senderEmail: message.senderEmail,
            subject: message.subject,
            timestamp: message.timestamp,
            bodyHTML: message.bodyHTML,
            bodyText: message.bodyText,
            rfcMessageID: message.rfcMessageID,
            inReplyTo: message.inReplyTo,
            references: message.references
        )
    }

    func operationDisposition(
        _ result: NativeMailboxActionResult
    ) -> MailOperationMailboxDisposition {
        switch result {
        case .accepted:
            return .accepted
        case .completed:
            return .completed
        case .alreadyInDesiredState:
            return .alreadyInDesiredState
        }
    }

    func operationDraft(_ record: DraftRecord) -> MailOperationOutput? {
        let syncState = record.syncState
        let disposition: MailOperationDraftDisposition
        switch syncState {
        case .synced:
            disposition = .remoteSynced
        case .createUncertain:
            disposition = .reconciliationRequired
        case .dirty, .creating, .deletePending, .tombstoned:
            disposition = .localSaved
        }
        return .draft(disposition: disposition, syncState: syncState)
    }

    func operationDeleteDisposition(
        _ result: NativeDraftDeletionResult
    ) -> MailOperationDeleteDraftDisposition {
        switch result {
        case .localTombstoned:
            return .localTombstoned
        case .remoteDeleted:
            return .remoteDeleted
        case .remoteAlreadyAbsent:
            return .remoteAlreadyAbsent
        }
    }

    func validateIdentifier(_ value: String, field: String) -> MailOperationFailure? {
        if value.isEmpty {
            return invalid(reason: "empty", field: field)
        }
        if byteCount(value) > Self.identifierByteLimit {
            return invalid(reason: "tooLong", field: field)
        }
        return nil
    }

    func byteCount(_ value: String) -> Int {
        value.utf8.count
    }

    func invalid(reason: String, field: String) -> MailOperationFailure {
        MailOperationFailure(code: .invalidInput, reason: reason, field: field)
    }

    func scopeDenied() -> MailOperationFailure {
        MailOperationFailure(
            code: .unauthorized,
            reason: "scopeDoesNotAllowOperation",
            field: "grantedScope"
        )
    }

    func resourceOutside(field: String) -> MailOperationFailure {
        MailOperationFailure(
            code: .unauthorized,
            reason: "resourceOutsideScope",
            field: field
        )
    }

    func resourceNotFoundEnvelope(
        id: String,
        context: MailOperationContext,
        field: String
    ) -> MailOperationEnvelope {
        failureEnvelope(
            id: id,
            context: context,
            code: .resourceNotFound,
            reason: nil,
            field: field
        )
    }

    func envelope(
        id: String,
        context: MailOperationContext,
        failure: MailOperationFailure
    ) -> MailOperationEnvelope {
        MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .failure(failure)
        )
    }

    func failureEnvelope(
        id: String,
        context: MailOperationContext,
        code: MailOperationFailureCode,
        reason: String?,
        field: String?
    ) -> MailOperationEnvelope {
        envelope(
            id: id,
            context: context,
            failure: MailOperationFailure(code: code, reason: reason, field: field)
        )
    }
}
