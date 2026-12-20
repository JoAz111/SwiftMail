// SPDX-License-Identifier: MIT

import Foundation

enum MailOperationOutput: Codable, Equatable, Sendable {
    case searchMail(threads: [MailOperationThread], nextPageToken: String?)
    case getThread(thread: MailOperationThread)
    case getThreadMessages(messages: [MailOperationMessage])
    case mailboxMutation(disposition: MailOperationMailboxDisposition)
    case draft(disposition: MailOperationDraftDisposition, syncState: MailOperationDraftSyncState)
    case deleteDraft(disposition: MailOperationDeleteDraftDisposition)
    case send(actionID: String, executeAfterMilliseconds: Int64, pending: Bool)
    case undoSend(disposition: MailOperationUndoSendDisposition, email: OutgoingEmail?)

    enum Tag: String {
        case searchMail
        case getThread
        case getThreadMessages
        case mailboxMutation
        case draft
        case deleteDraft
        case send
        case undoSend
    }

    enum CodingKeys: String, CodingKey {
        case type
        case threads
        case nextPageToken
        case thread
        case messages
        case disposition
        case syncState
        case actionID
        case executeAfterMilliseconds
        case pending
        case email
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTag = try container.decode(String.self, forKey: .type)
        guard let tag = Tag(rawValue: rawTag) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown mail operation output type: \(rawTag)"
            )
        }
        switch tag {
        case .searchMail:
            self = .searchMail(
                threads: try container.decode([MailOperationThread].self, forKey: .threads),
                nextPageToken: try container.decodeIfPresent(String.self, forKey: .nextPageToken)
            )
        case .getThread:
            self = .getThread(
                thread: try container.decode(MailOperationThread.self, forKey: .thread))
        case .getThreadMessages:
            self = .getThreadMessages(
                messages: try container.decode([MailOperationMessage].self, forKey: .messages))
        case .mailboxMutation:
            self = .mailboxMutation(
                disposition: try container.decode(
                    MailOperationMailboxDisposition.self,
                    forKey: .disposition
                ))
        case .draft:
            self = .draft(
                disposition: try container.decode(
                    MailOperationDraftDisposition.self,
                    forKey: .disposition
                ),
                syncState: try container.decode(
                    MailOperationDraftSyncState.self,
                    forKey: .syncState
                )
            )
        case .deleteDraft:
            self = .deleteDraft(
                disposition: try container.decode(
                    MailOperationDeleteDraftDisposition.self,
                    forKey: .disposition
                ))
        case .send:
            self = .send(
                actionID: try container.decode(String.self, forKey: .actionID),
                executeAfterMilliseconds: try container.decode(
                    Int64.self,
                    forKey: .executeAfterMilliseconds
                ),
                pending: try container.decode(Bool.self, forKey: .pending)
            )
        case .undoSend:
            self = .undoSend(
                disposition: try container.decode(
                    MailOperationUndoSendDisposition.self,
                    forKey: .disposition
                ),
                email: try container.decodeIfPresent(OutgoingEmail.self, forKey: .email)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .searchMail(let threads, let nextPageToken):
            try container.encode(Tag.searchMail.rawValue, forKey: .type)
            try container.encode(threads, forKey: .threads)
            if let nextPageToken {
                try container.encode(nextPageToken, forKey: .nextPageToken)
            } else {
                try container.encodeNil(forKey: .nextPageToken)
            }
        case .getThread(let thread):
            try container.encode(Tag.getThread.rawValue, forKey: .type)
            try container.encode(thread, forKey: .thread)
        case .getThreadMessages(let messages):
            try container.encode(Tag.getThreadMessages.rawValue, forKey: .type)
            try container.encode(messages, forKey: .messages)
        case .mailboxMutation(let disposition):
            try container.encode(Tag.mailboxMutation.rawValue, forKey: .type)
            try container.encode(disposition, forKey: .disposition)
        case .draft(let disposition, let syncState):
            try container.encode(Tag.draft.rawValue, forKey: .type)
            try container.encode(disposition, forKey: .disposition)
            try container.encode(syncState, forKey: .syncState)
        case .deleteDraft(let disposition):
            try container.encode(Tag.deleteDraft.rawValue, forKey: .type)
            try container.encode(disposition, forKey: .disposition)
        case .send(let actionID, let executeAfterMilliseconds, let pending):
            try container.encode(Tag.send.rawValue, forKey: .type)
            try container.encode(actionID, forKey: .actionID)
            try container.encode(executeAfterMilliseconds, forKey: .executeAfterMilliseconds)
            try container.encode(pending, forKey: .pending)
        case .undoSend(let disposition, let email):
            try container.encode(Tag.undoSend.rawValue, forKey: .type)
            try container.encode(disposition, forKey: .disposition)
            try container.encodeIfPresent(email, forKey: .email)
        }
    }
}
