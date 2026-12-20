// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

extension MailOperationExecutor {
    func decodeInput(id: String, data: Data) throws -> DecodedInput {
        let decoder = JSONDecoder()
        switch id {
        case "searchMail":
            return .search(try decoder.decode(SearchMailInput.self, from: data))
        case "getThread":
            return .getThread(try decoder.decode(GetThreadInput.self, from: data))
        case "getThreadMessages":
            return .getMessages(try decoder.decode(GetThreadMessagesInput.self, from: data))
        case "archiveThread", "markRead", "markUnread", "trashThread", "untrashThread",
             "markSpam", "unmarkSpam", "starThread", "unstarThread":
            return .thread(try decoder.decode(ThreadOperationInput.self, from: data))
        case "applyLabel", "removeLabel":
            return .label(try decoder.decode(LabelThreadInput.self, from: data))
        case "snoozeThread":
            return .snooze(try decoder.decode(SnoozeThreadInput.self, from: data))
        case "setFollowUpReminder":
            return .followUp(try decoder.decode(SetFollowUpReminderInput.self, from: data))
        case "createDraft", "updateDraft":
            return .draft(try decoder.decode(DraftOperationInput.self, from: data))
        case "deleteDraft":
            return .deleteDraft(try decoder.decode(DeleteDraftInput.self, from: data))
        case "sendMail":
            return .send(try decoder.decode(SendMailInput.self, from: data))
        case "respondToInvite":
            return .respondToInvite(try decoder.decode(RespondToInviteInput.self, from: data))
        case "undoSend":
            return .undoSend(try decoder.decode(UndoSendInput.self, from: data))
        default:
            throw InputDecodeError.unsupportedOperation
        }
    }

    func validateInput(
        _ input: DecodedInput,
        descriptor: MailOperationDescriptor
    ) -> MailOperationFailure? {
        switch input {
        case .search(let value):
            if value.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return invalid(reason: "empty", field: "query")
            }
            if byteCount(value.query) > Self.searchQueryByteLimit {
                return invalid(reason: "tooLong", field: "query")
            }
            if let pageToken = value.pageToken,
               let failure = validateIdentifier(pageToken, field: "pageToken") {
                return failure
            }
            let maximum = descriptor.maximumResultCount ?? 0
            if value.limit <= 0 || value.limit > maximum {
                return invalid(reason: "outOfRange", field: "limit")
            }
        case .getThread(let value):
            if let failure = validateIdentifier(value.threadID, field: "threadID") { return failure }
            let maximum = descriptor.maximumResultCount ?? 0
            if value.limit <= 0 || value.limit > maximum {
                return invalid(reason: "outOfRange", field: "limit")
            }
        case .getMessages(let value):
            if let failure = validateIdentifier(value.threadID, field: "threadID") { return failure }
            let maximum = descriptor.maximumResultCount ?? 0
            if value.limit <= 0 || value.limit > maximum {
                return invalid(reason: "outOfRange", field: "limit")
            }
        case .thread(let value):
            return validateIdentifier(value.threadID, field: "threadID")
        case .label(let value):
            if let failure = validateIdentifier(value.threadID, field: "threadID") { return failure }
            return validateIdentifier(value.labelID, field: "labelID")
        case .snooze(let value):
            return validateIdentifier(value.threadID, field: "threadID")
        case .followUp(let value):
            return validateIdentifier(value.threadID, field: "threadID")
        case .draft(let value):
            return validateDraftInput(value)
        case .deleteDraft(let value):
            return validateIdentifier(value.draftID, field: "draftID")
        case .send(let value):
            guard [0, 5, 10, 20].contains(value.delaySeconds) else {
                return invalid(reason: "outOfRange", field: "delaySeconds")
            }
            guard let draftID = value.email.draftID else {
                return invalid(reason: "empty", field: "draftID")
            }
            if let reply = value.email.calendarReply, !ICSReplyBuilder.isValid(reply) {
                return invalid(reason: "malformed", field: "calendarReply")
            }
            return validateDraftInput(DraftOperationInput(
                schemaVersion: value.schemaVersion, draftID: draftID, mode: .compose,
                threadID: value.email.threadID,
                replyToRFCMessageID: value.email.replyToRFCMessageID, to: value.email.to,
                cc: value.email.cc, bcc: value.email.bcc, subject: value.email.subject,
                bodyHTML: value.email.bodyHTML, attachments: value.email.attachments
            ))
        case .respondToInvite(let value):
            return validateIdentifier(value.messageID, field: "messageID")
        case .undoSend(let value):
            return validateIdentifier(value.actionID, field: "actionID")
        }
        return nil
    }

    private func validateDraftInput(_ value: DraftOperationInput) -> MailOperationFailure? {
        if let failure = validateIdentifier(value.draftID, field: "draftID") {
            return failure
        }
        for (field, recipients) in [("to", value.to), ("cc", value.cc), ("bcc", value.bcc)] {
            if recipients.count > Self.recipientItemLimit {
                return invalid(reason: "tooManyItems", field: field)
            }
            for recipient in recipients {
                if recipient.isEmpty {
                    return invalid(reason: "empty", field: field)
                }
                if byteCount(recipient) > Self.identifierByteLimit {
                    return invalid(reason: "tooLong", field: field)
                }
            }
        }
        if byteCount(value.subject) > Self.subjectByteLimit {
            return invalid(reason: "tooLong", field: "subject")
        }
        if byteCount(value.bodyHTML) > Self.bodyHTMLByteLimit {
            return invalid(reason: "tooLong", field: "bodyHTML")
        }
        if let threadID = value.threadID,
            let failure = validateIdentifier(threadID, field: "threadID")
        {
            return failure
        }
        if let replyID = value.replyToRFCMessageID,
            let failure = validateIdentifier(replyID, field: "replyToRFCMessageID")
        {
            return failure
        }
        return nil
    }

    func validateContext(_ context: MailOperationContext) -> MailOperationFailure? {
        if let failure = validateIdentifier(context.accountID, field: "accountID") {
            return failure
        }

        let scopeAccountID: String
        switch context.grantedScope {
        case .thread(let accountID, let threadID):
            scopeAccountID = accountID
            if let failure = validateIdentifier(accountID, field: "accountID") {
                return failure
            }
            if let failure = validateIdentifier(threadID, field: "threadID") {
                return failure
            }
        case .view(let accountID, let mailbox, let threadIDs):
            scopeAccountID = accountID
            if let failure = validateIdentifier(accountID, field: "accountID") {
                return failure
            }
            if byteCount(mailbox) > Self.mailboxByteLimit {
                return invalid(reason: "tooLong", field: "mailbox")
            }
            if let failure = validateScopeIDs(threadIDs, field: "threadIDs") {
                return failure
            }
        case .search(let accountID, let query, let threadIDs):
            scopeAccountID = accountID
            if let failure = validateIdentifier(accountID, field: "accountID") {
                return failure
            }
            if byteCount(query) > Self.searchQueryByteLimit {
                return invalid(reason: "tooLong", field: "query")
            }
            if let failure = validateScopeIDs(threadIDs, field: "threadIDs") {
                return failure
            }
        case .mailboxReadOnly(let accountID):
            scopeAccountID = accountID
            if let failure = validateIdentifier(accountID, field: "accountID") {
                return failure
            }
        case .draftWrite(let accountID, let draftIDs):
            scopeAccountID = accountID
            if let failure = validateIdentifier(accountID, field: "accountID") {
                return failure
            }
            if let failure = validateScopeIDs(draftIDs, field: "draftIDs") {
                return failure
            }
        }

        if context.accountID != scopeAccountID {
            return MailOperationFailure(
                code: .unauthorized,
                reason: "accountScopeMismatch",
                field: "accountID"
            )
        }
        return nil
    }

    private func validateScopeIDs(
        _ identifiers: [String],
        field: String
    ) -> MailOperationFailure? {
        if identifiers.count > Self.scopeItemLimit {
            return invalid(reason: "tooManyItems", field: field)
        }
        for identifier in identifiers {
            if identifier.isEmpty {
                return invalid(reason: "empty", field: field)
            }
            if byteCount(identifier) > Self.identifierByteLimit {
                return invalid(reason: "tooLong", field: field)
            }
        }
        return nil
    }

    func authorize(
        id: String,
        input: DecodedInput,
        context: MailOperationContext
    ) -> MailOperationFailure? {
        if id == "searchMail" {
            guard case .mailboxReadOnly = context.grantedScope else {
                return scopeDenied()
            }
            return nil
        }

        if id == "undoSend" {
            guard case .draftWrite = context.grantedScope else { return scopeDenied() }
            return nil
        }

        if let threadID = input.threadID {
            switch context.grantedScope {
            case .thread(_, let allowedThreadID):
                return allowedThreadID == threadID ? nil : resourceOutside(field: "threadID")
            case .view(_, _, let threadIDs), .search(_, _, let threadIDs):
                return threadIDs.contains(threadID) ? nil : resourceOutside(field: "threadID")
            default:
                return scopeDenied()
            }
        }

        if let draftID = input.draftID {
            guard case .draftWrite(_, let draftIDs) = context.grantedScope else {
                return scopeDenied()
            }
            return draftIDs.contains(draftID) ? nil : resourceOutside(field: "draftID")
        }

        return scopeDenied()
    }

    func validateSnoozeTime(_ until: Int64) -> MailOperationFailure? {
        let now = Int64(wallClock.now().timeIntervalSince1970)
        let maximum = now.addingReportingOverflow(Self.maximumSnoozeSeconds)
        if until <= now || maximum.overflow || until > maximum.partialValue {
            return invalid(reason: "outOfRange", field: "until")
        }
        return nil
    }
}
