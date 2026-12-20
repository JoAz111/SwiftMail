// SPDX-License-Identifier: MIT
//
// This file defines the Mail Operation Executor service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

struct SearchMailInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let query: String
    let pageToken: String?
    let limit: Int

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case query
        case pageToken
        case limit
    }
}

struct GetThreadInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    let limit: Int

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case threadID
        case limit
    }
}

struct GetThreadMessagesInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    let limit: Int

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case threadID
        case limit
    }
}

struct ThreadOperationInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case threadID
    }
}

struct LabelThreadInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    let labelID: String
}

struct SnoozeThreadInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    let until: Int64

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case threadID
        case until
    }
}

struct SetFollowUpReminderInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    /// Nil cancels the exact account/thread reminder.
    let dueAt: Int64?
}

struct DraftOperationInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let draftID: String
    let mode: DraftMode
    let threadID: String?
    let replyToRFCMessageID: String?
    let to: [String]
    let cc: [String]
    let bcc: [String]
    let subject: String
    let bodyHTML: String
    let attachments: [OutgoingAttachment]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case draftID
        case mode
        case threadID
        case replyToRFCMessageID
        case to
        case cc
        case bcc
        case subject
        case bodyHTML
        case attachments
    }

    init(
        schemaVersion: Int,
        draftID: String,
        mode: DraftMode,
        threadID: String?,
        replyToRFCMessageID: String?,
        to: [String],
        cc: [String],
        bcc: [String],
        subject: String,
        bodyHTML: String,
        attachments: [OutgoingAttachment] = []
    ) {
        self.schemaVersion = schemaVersion
        self.draftID = draftID
        self.mode = mode
        self.threadID = threadID
        self.replyToRFCMessageID = replyToRFCMessageID
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.bodyHTML = bodyHTML
        self.attachments = attachments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        draftID = try container.decode(String.self, forKey: .draftID)
        mode = try container.decode(DraftMode.self, forKey: .mode)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
        replyToRFCMessageID = try container.decodeIfPresent(String.self, forKey: .replyToRFCMessageID)
        to = try container.decode([String].self, forKey: .to)
        cc = try container.decode([String].self, forKey: .cc)
        bcc = try container.decode([String].self, forKey: .bcc)
        subject = try container.decode(String.self, forKey: .subject)
        bodyHTML = try container.decode(String.self, forKey: .bodyHTML)
        attachments = try container.decodeIfPresent([OutgoingAttachment].self, forKey: .attachments) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(draftID, forKey: .draftID)
        try container.encode(mode, forKey: .mode)
        try container.encodeIfPresent(threadID, forKey: .threadID)
        try container.encodeIfPresent(replyToRFCMessageID, forKey: .replyToRFCMessageID)
        try container.encode(to, forKey: .to)
        try container.encode(cc, forKey: .cc)
        try container.encode(bcc, forKey: .bcc)
        try container.encode(subject, forKey: .subject)
        try container.encode(bodyHTML, forKey: .bodyHTML)
        if !attachments.isEmpty {
            try container.encode(attachments, forKey: .attachments)
        }
    }
}

struct DeleteDraftInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let draftID: String

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case draftID
    }
}

struct SendMailInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let email: OutgoingEmail
    let delaySeconds: Int
}

struct UndoSendInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let actionID: String
}

struct RespondToInviteInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    let messageID: String
    let response: ICSRSVPResponse
}

struct MailOperationThread: Codable, Equatable, Sendable {
    let id: String
    let sender: String
    let senderEmail: String
    let subject: String
    let snippet: String
    let timestamp: Int64?
    let isUnread: Bool
    let isStarred: Bool
    let messageCount: Int
    let participantNames: [String]
    let attachmentNames: [String]
    let labelIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case sender
        case senderEmail
        case subject
        case snippet
        case timestamp
        case isUnread
        case isStarred
        case messageCount
        case participantNames
        case attachmentNames
        case labelIDs
    }

    init(
        id: String,
        sender: String,
        senderEmail: String,
        subject: String,
        snippet: String,
        timestamp: Int64?,
        isUnread: Bool,
        isStarred: Bool = false,
        messageCount: Int,
        participantNames: [String] = [],
        attachmentNames: [String],
        labelIDs: [String] = []
    ) {
        self.id = id
        self.sender = sender
        self.senderEmail = senderEmail
        self.subject = subject
        self.snippet = snippet
        self.timestamp = timestamp
        self.isUnread = isUnread
        self.isStarred = isStarred
        self.messageCount = messageCount
        self.participantNames = participantNames
        self.attachmentNames = attachmentNames
        self.labelIDs = labelIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        sender = try container.decode(String.self, forKey: .sender)
        senderEmail = try container.decode(String.self, forKey: .senderEmail)
        subject = try container.decode(String.self, forKey: .subject)
        snippet = try container.decode(String.self, forKey: .snippet)
        timestamp = try container.decodeIfPresent(Int64.self, forKey: .timestamp)
        isUnread = try container.decode(Bool.self, forKey: .isUnread)
        isStarred = try container.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        messageCount = try container.decode(Int.self, forKey: .messageCount)
        participantNames = try container.decodeIfPresent([String].self, forKey: .participantNames) ?? []
        attachmentNames = try container.decode([String].self, forKey: .attachmentNames)
        labelIDs = try container.decodeIfPresent([String].self, forKey: .labelIDs) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sender, forKey: .sender)
        try container.encode(senderEmail, forKey: .senderEmail)
        try container.encode(subject, forKey: .subject)
        try container.encode(snippet, forKey: .snippet)
        if let timestamp {
            try container.encode(timestamp, forKey: .timestamp)
        } else {
            try container.encodeNil(forKey: .timestamp)
        }
        try container.encode(isUnread, forKey: .isUnread)
        if isStarred {
            try container.encode(true, forKey: .isStarred)
        }
        try container.encode(messageCount, forKey: .messageCount)
        if !participantNames.isEmpty {
            try container.encode(participantNames, forKey: .participantNames)
        }
        try container.encode(attachmentNames, forKey: .attachmentNames)
        if !labelIDs.isEmpty {
            try container.encode(labelIDs, forKey: .labelIDs)
        }
    }
}

struct MailOperationMessage: Codable, Equatable, Sendable {
    let id: String
    let threadID: String
    let senderName: String?
    let senderEmail: String?
    let subject: String
    let timestamp: Int64
    let bodyHTML: String
    let bodyText: String?
    let rfcMessageID: String?
    let inReplyTo: String?
    let references: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case threadID
        case senderName
        case senderEmail
        case subject
        case timestamp
        case bodyHTML
        case bodyText
        case rfcMessageID
        case inReplyTo
        case references
    }

    init(
        id: String,
        threadID: String,
        senderName: String?,
        senderEmail: String?,
        subject: String,
        timestamp: Int64,
        bodyHTML: String,
        bodyText: String?,
        rfcMessageID: String?,
        inReplyTo: String?,
        references: [String]
    ) {
        self.id = id
        self.threadID = threadID
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.subject = subject
        self.timestamp = timestamp
        self.bodyHTML = bodyHTML
        self.bodyText = bodyText
        self.rfcMessageID = rfcMessageID
        self.inReplyTo = inReplyTo
        self.references = references
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        threadID = try container.decode(String.self, forKey: .threadID)
        senderName = try container.decodeIfPresent(String.self, forKey: .senderName)
        senderEmail = try container.decodeIfPresent(String.self, forKey: .senderEmail)
        subject = try container.decode(String.self, forKey: .subject)
        timestamp = try container.decode(Int64.self, forKey: .timestamp)
        bodyHTML = try container.decode(String.self, forKey: .bodyHTML)
        bodyText = try container.decodeIfPresent(String.self, forKey: .bodyText)
        rfcMessageID = try container.decodeIfPresent(String.self, forKey: .rfcMessageID)
        inReplyTo = try container.decodeIfPresent(String.self, forKey: .inReplyTo)
        references = try container.decode([String].self, forKey: .references)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(threadID, forKey: .threadID)
        try encodeOptional(senderName, forKey: .senderName, in: &container)
        try encodeOptional(senderEmail, forKey: .senderEmail, in: &container)
        try container.encode(subject, forKey: .subject)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(bodyHTML, forKey: .bodyHTML)
        try encodeOptional(bodyText, forKey: .bodyText, in: &container)
        try encodeOptional(rfcMessageID, forKey: .rfcMessageID, in: &container)
        try encodeOptional(inReplyTo, forKey: .inReplyTo, in: &container)
        try container.encode(references, forKey: .references)
    }

    private func encodeOptional(
        _ value: String?,
        forKey key: CodingKeys,
        in container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        if let value {
            try container.encode(value, forKey: key)
        } else {
            try container.encodeNil(forKey: key)
        }
    }
}

enum MailOperationMailboxDisposition: String, Codable, Equatable, Sendable {
    case accepted
    case completed
    case alreadyInDesiredState
}

enum MailOperationDraftDisposition: String, Codable, Equatable, Sendable {
    case localSaved
    case remoteSynced
    case reconciliationRequired
}

enum MailOperationDeleteDraftDisposition: String, Codable, Equatable, Sendable {
    case localTombstoned
    case remoteDeleted
    case remoteAlreadyAbsent
}

enum MailOperationUndoSendDisposition: String, Codable, Equatable, Sendable {
    case cancelled
    case alreadySent
    case notCancelled
}

enum MailOperationOutput: Codable, Equatable, Sendable {
    case searchMail(threads: [MailOperationThread], nextPageToken: String?)
    case getThread(thread: MailOperationThread)
    case getThreadMessages(messages: [MailOperationMessage])
    case mailboxMutation(disposition: MailOperationMailboxDisposition)
    case draft(disposition: MailOperationDraftDisposition, syncState: MailOperationDraftSyncState)
    case deleteDraft(disposition: MailOperationDeleteDraftDisposition)
    case send(actionID: String, executeAfterMilliseconds: Int64, pending: Bool)
    case undoSend(disposition: MailOperationUndoSendDisposition, email: OutgoingEmail?)

    private enum Tag: String {
        case searchMail
        case getThread
        case getThreadMessages
        case mailboxMutation
        case draft
        case deleteDraft
        case send
        case undoSend
    }

    private enum CodingKeys: String, CodingKey {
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

enum MailOperationFailureCode: String, Codable, Equatable, Sendable {
    case unsupportedOperation
    case invalidInput
    case unauthorized
    case approvalRequired
    case approvalDenied
    case idempotencyConflict
    case operationInProgress
    case resultNotReplayable
    case accountNotFound
    case resourceNotFound
    case cancelled
    case executionFailed
}

struct MailOperationFailure: Codable, Equatable, Sendable {
    let code: MailOperationFailureCode
    let reason: String?
    let field: String?

    private enum CodingKeys: String, CodingKey {
        case code
        case reason
        case field
    }

    init(code: MailOperationFailureCode, reason: String?, field: String?) {
        self.code = code
        self.reason = reason
        self.field = field
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(MailOperationFailureCode.self, forKey: .code)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        field = try container.decodeIfPresent(String.self, forKey: .field)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        if let reason {
            try container.encode(reason, forKey: .reason)
        } else {
            try container.encodeNil(forKey: .reason)
        }
        if let field {
            try container.encode(field, forKey: .field)
        } else {
            try container.encodeNil(forKey: .field)
        }
    }
}

enum MailOperationOutcome: Codable, Equatable, Sendable {
    case success(outputSchema: MailOperationSchema, output: MailOperationOutput)
    case failure(MailOperationFailure)

    private enum Tag: String {
        case success
        case failure
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case outputSchema
        case output
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTag = try container.decode(String.self, forKey: .type)
        guard let tag = Tag(rawValue: rawTag) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown mail operation outcome type: \(rawTag)"
            )
        }
        switch tag {
        case .success:
            self = .success(
                outputSchema: try container.decode(
                    MailOperationSchema.self,
                    forKey: .outputSchema
                ),
                output: try container.decode(MailOperationOutput.self, forKey: .output)
            )
        case .failure:
            self = .failure(
                try container.decode(MailOperationFailure.self, forKey: .error))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .success(let outputSchema, let output):
            try container.encode(Tag.success.rawValue, forKey: .type)
            try container.encode(outputSchema, forKey: .outputSchema)
            try container.encode(output, forKey: .output)
        case .failure(let error):
            try container.encode(Tag.failure.rawValue, forKey: .type)
            try container.encode(error, forKey: .error)
        }
    }
}

struct MailOperationEnvelope: Codable, Equatable, Sendable {
    let operationID: String
    let requestID: UUID
    let outcome: MailOperationOutcome

    private enum CodingKeys: String, CodingKey {
        case operationID
        case requestID
        case outcome
    }

    init(operationID: String, requestID: UUID, outcome: MailOperationOutcome) {
        self.operationID = operationID
        self.requestID = requestID
        self.outcome = outcome
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operationID = try container.decode(String.self, forKey: .operationID)
        let requestIDString = try container.decode(String.self, forKey: .requestID)
        guard let requestID = UUID(uuidString: requestIDString) else {
            throw DecodingError.dataCorruptedError(
                forKey: .requestID,
                in: container,
                debugDescription: "Invalid UUID string"
            )
        }
        self.requestID = requestID
        outcome = try container.decode(MailOperationOutcome.self, forKey: .outcome)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operationID, forKey: .operationID)
        try container.encode(requestID.uuidString, forKey: .requestID)
        try container.encode(outcome, forKey: .outcome)
    }
}

/// Decodes and executes the bounded mail-operation protocol used by the native UI and tests.
///
/// This actor is the deterministic policy layer between serialized operation inputs and the native
/// engine. It validates schema/version/limits, applies account and operation scope, and translates
/// engine results into stable envelopes. It does not decide approvals; callers register them in the
/// injected approval store before execution.
actor MailOperationExecutor {
    private enum CreateCoordination {
        case succeeded(
            gmailDraftID: String,
            threadID: String?,
            sentSnapshot: DraftSaveRequest
        )
        case uncertain
    }
    private static let inputByteLimit = 6 * 1_024 * 1_024
    private static let identifierByteLimit = 1_024
    private static let scopeItemLimit = 1_000
    private static let recipientItemLimit = 100
    private static let searchQueryByteLimit = 4_096
    private static let mailboxByteLimit = 128
    private static let subjectByteLimit = 32_768
    private static let bodyHTMLByteLimit = 5 * 1_024 * 1_024
    private static let maximumSnoozeSeconds: Int64 = 366 * 86_400

    private static let implementedOperationIDs: Set<String> = [
        "searchMail",
        "getThread",
        "getThreadMessages",
        "archiveThread",
        "markRead",
        "markUnread",
        "snoozeThread",
        "setFollowUpReminder",
        "trashThread",
        "untrashThread",
        "markSpam",
        "unmarkSpam",
        "starThread",
        "unstarThread",
        "applyLabel",
        "removeLabel",
        "createDraft",
        "updateDraft",
        "deleteDraft",
        "sendMail",
        "respondToInvite",
        "undoSend",
    ]

    private static let privilegedKeys = [
        "accountID",
        "requestID",
        "actor",
        "grantedScope",
        "scope",
        "risk",
        "approval",
        "approvalToken",
    ]

    private let catalog: MailOperationCatalog
    private let engine: any ZenMailEngine
    private let persistence: MailPersistenceController
    private let approvalStore: any MailOperationApprovalStore
    private let auditHasher: any MailOperationAuditHashing
    private let wallClock: any MailOperationWallClock
    private let monotonicClock: any MailOperationMonotonicClock
    private let accountLifecycle: AccountLifecycleBarrier

    nonisolated static func requiresApproval(
        risk: MailOperationRisk,
        actor: MailOperationActor
    ) -> Bool {
        switch risk {
        case .send, .destructive, .securityRestricted:
            return true
        case .mailboxMutation, .read, .draftWrite:
            return false
        }
    }

    init(
        catalog: MailOperationCatalog = .builtIn,
        engine: any ZenMailEngine,
        persistence: MailPersistenceController,
        approvalStore: any MailOperationApprovalStore,
        auditHasher: any MailOperationAuditHashing,
        wallClock: any MailOperationWallClock = SystemMailOperationWallClock(),
        monotonicClock: any MailOperationMonotonicClock = ContinuousMailOperationClock(),
        accountLifecycle: AccountLifecycleBarrier = AccountLifecycleBarrier()
    ) {
        self.catalog = catalog
        self.engine = engine
        self.persistence = persistence
        self.approvalStore = approvalStore
        self.auditHasher = auditHasher
        self.wallClock = wallClock
        self.monotonicClock = monotonicClock
        self.accountLifecycle = accountLifecycle
    }

    func execute(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        let lease: AccountLifecycleBarrier.Lease
        do {
            lease = try await accountLifecycle.acquire(accountID: context.accountID)
        } catch {
            return failureEnvelope(
                id: id, context: context, code: .accountNotFound,
                reason: nil, field: "accountID"
            )
        }
        let result = await executeWithLease(id: id, input: input, context: context)
        await accountLifecycle.release(lease)
        return result
    }

    private func executeWithLease(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        guard !Task.isCancelled else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .cancelled,
                reason: nil,
                field: nil
            )
        }
        guard let descriptor = catalog.descriptor(id: id) else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .unsupportedOperation,
                reason: "unknownOperation",
                field: "id"
            )
        }
        guard Self.implementedOperationIDs.contains(id) else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .unsupportedOperation,
                reason: "unavailableImplementation",
                field: "id"
            )
        }
        guard input.count <= Self.inputByteLimit else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .invalidInput,
                reason: "tooLong",
                field: "input"
            )
        }

        let object: [String: Any]
        do {
            let value = try JSONSerialization.jsonObject(with: input)
            guard let dictionary = value as? [String: Any] else {
                throw InputDecodeError.notObject
            }
            object = dictionary
        } catch {
            return failureEnvelope(
                id: id,
                context: context,
                code: .invalidInput,
                reason: "malformedJSON",
                field: "input"
            )
        }

        if let privilegedKey = Self.privilegedKeys.first(where: object.keys.contains) {
            return failureEnvelope(
                id: id,
                context: context,
                code: .invalidInput,
                reason: "privilegedField",
                field: privilegedKey
            )
        }

        let decodedInput: DecodedInput
        do {
            decodedInput = try decodeInput(id: id, data: input)
        } catch {
            return failureEnvelope(
                id: id,
                context: context,
                code: .invalidInput,
                reason: "malformedJSON",
                field: "input"
            )
        }

        if decodedInput.schemaVersion != 1 {
            return failureEnvelope(
                id: id,
                context: context,
                code: .invalidInput,
                reason: "schemaVersion",
                field: "schemaVersion"
            )
        }
        if let failure = validateInput(decodedInput, descriptor: descriptor) {
            return envelope(id: id, context: context, failure: failure)
        }
        if let failure = validateContext(context) {
            return envelope(id: id, context: context, failure: failure)
        }
        let scopeFailure = authorize(id: id, input: decodedInput, context: context)
        let claim: MailOperationClaimRequest
        do {
            claim = try operationClaim(
                id: id,
                input: decodedInput,
                descriptor: descriptor,
                context: context
            )
        } catch {
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "auditKeyUnavailable",
                field: nil
            )
        }

        guard !Task.isCancelled else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .cancelled,
                reason: nil,
                field: nil
            )
        }

        let resumedDeleteApproval: MailOperationApprovalOutcome?
        switch persistence.claimMailOperation(claim) {
        case .won:
            resumedDeleteApproval = nil
        case .resumedDelete(let approvalOutcome):
            resumedDeleteApproval = approvalOutcome
        case .terminalReplay(let data):
            guard
                let replay = try? JSONDecoder().decode(MailOperationEnvelope.self, from: data),
                replay.operationID == id,
                replay.requestID == context.requestID
            else {
                return failureEnvelope(
                    id: id,
                    context: context,
                    code: .executionFailed,
                    reason: "persistenceFailure",
                    field: nil
                )
            }
            return replay
        case .terminalReadWithoutReplay:
            return failureEnvelope(
                id: id,
                context: context,
                code: .resultNotReplayable,
                reason: nil,
                field: "requestID"
            )
        case .inProgress:
            if let reconciliation = createUncertainReconciliation(
                id: id,
                input: decodedInput,
                context: context,
                claim: claim,
                monotonicStart: monotonicClock.nowMilliseconds()
            ) {
                return reconciliation
            }
            return failureEnvelope(
                id: id,
                context: context,
                code: .operationInProgress,
                reason: nil,
                field: "requestID"
            )
        case .conflict:
            return failureEnvelope(
                id: id,
                context: context,
                code: .idempotencyConflict,
                reason: nil,
                field: "requestID"
            )
        case .accountNotFound:
            return failureEnvelope(
                id: id,
                context: context,
                code: .accountNotFound,
                reason: nil,
                field: "accountID"
            )
        case .persistenceFailure:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }

        let monotonicStart = monotonicClock.nowMilliseconds()
        if descriptor.risk == .read, Task.isCancelled {
            return finalize(
                failureEnvelope(
                    id: id,
                    context: context,
                    code: .cancelled,
                    reason: nil,
                    field: nil
                ),
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: .notEvaluated,
                monotonicStart: monotonicStart
            )
        }
        if let scopeFailure {
            return finalize(
                envelope(id: id, context: context, failure: scopeFailure),
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: .notEvaluated,
                monotonicStart: monotonicStart
            )
        }
        if let reconciliation = createUncertainReconciliation(
            id: id,
            input: decodedInput,
            context: context,
            claim: claim,
            monotonicStart: monotonicStart
        ) {
            return reconciliation
        }
        if id == "deleteDraft", let draftID = decodedInput.draftID,
            let draft = try? persistence.draft(accountID: context.accountID, draftID: draftID),
            draft.syncState == .creating || draft.syncState == .createUncertain
        {
            return finalize(
                failureEnvelope(
                    id: id,
                    context: context,
                    code: .executionFailed,
                    reason: "reconciliationRequired",
                    field: "draftID"
                ),
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: .notEvaluated,
                monotonicStart: monotonicStart
            )
        }

        var approvalOutcome = resumedDeleteApproval ?? .notRequired
        var deleteCoordinationExpectation: MailOperationDeleteCoordinationExpectation =
            resumedDeleteApproval == nil ? .generic : .required
        if Self.requiresApproval(risk: descriptor.risk, actor: context.actor) {
            if resumedDeleteApproval == nil {
                approvalOutcome = await approvalStore.consume(
                    accountID: context.accountID,
                    requestID: context.requestID,
                    operationID: id
                )
            }
            if let approvalFailure = approvalFailure(for: approvalOutcome) {
                return finalize(
                    envelope(id: id, context: context, failure: approvalFailure),
                    claim: claim,
                    descriptor: descriptor,
                    approvalOutcome: approvalOutcome,
                    monotonicStart: monotonicStart
                )
            }
        }
        if id == "deleteDraft", resumedDeleteApproval == nil,
            let draftID = decodedInput.draftID
        {
            let approvalPersistence = persistence.persistMailOperationApproval(
                for: claim,
                draftID: draftID,
                outcome: approvalOutcome
            )
            switch approvalPersistence {
            case .preparedNativeDraft, .alreadyPreparedNativeDraft:
                deleteCoordinationExpectation = .required
            case .recorded, .alreadyRecorded, .invalidDraftState:
                deleteCoordinationExpectation = .generic
            case .mismatch, .persistenceFailure:
                return finalize(
                    failureEnvelope(
                        id: id,
                        context: context,
                        code: .executionFailed,
                        reason: "persistenceFailure",
                        field: nil
                    ),
                    claim: claim,
                    descriptor: descriptor,
                    approvalOutcome: approvalOutcome,
                    monotonicStart: monotonicStart
                )
            }
        }
        if case .snooze(let snoozeInput) = decodedInput,
            let failure = validateSnoozeTime(snoozeInput.until)
        {
            return finalize(
                envelope(id: id, context: context, failure: failure),
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }
        if case .followUp(let followUpInput) = decodedInput,
           let dueAt = followUpInput.dueAt,
           let failure = validateSnoozeTime(dueAt)
        {
            return finalize(
                envelope(id: id, context: context, failure: failure),
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }

        let result: MailOperationEnvelope
        let deleteCoordination: MailOperationDeleteCoordinationOutcome?
        let createCoordination: CreateCoordination?
        switch decodedInput {
        case .deleteDraft(let value):
            (result, deleteCoordination) = await callDeleteEngine(
                value,
                descriptor: descriptor,
                context: context
            )
            createCoordination = nil
        case .draft(let value) where id == "createDraft":
            (result, createCoordination) = await callCreateEngine(
                value,
                descriptor: descriptor,
                context: context
            )
            deleteCoordination = nil
        case .draft(let value):
            result = await callEngine(
                id: id,
                input: .updateDraft(value),
                descriptor: descriptor,
                context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .search(let value):
            result = await callEngine(
                id: id, input: .search(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .getThread(let value):
            result = await callEngine(
                id: id, input: .getThread(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .getMessages(let value):
            result = await callEngine(
                id: id, input: .getMessages(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .thread(let value):
            result = await callEngine(
                id: id, input: .thread(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .label(let value):
            result = await callEngine(
                id: id, input: .label(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .snooze(let value):
            result = await callEngine(
                id: id, input: .snooze(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .followUp(let value):
            result = await callEngine(
                id: id, input: .followUp(value), descriptor: descriptor, context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .send(let value):
            result = await callSendEngine(value, descriptor: descriptor, context: context)
            deleteCoordination = nil
            createCoordination = nil
        case .respondToInvite(let value):
            result = await callRespondToInviteEngine(
                value,
                descriptor: descriptor,
                context: context
            )
            deleteCoordination = nil
            createCoordination = nil
        case .undoSend(let value):
            result = await callUndoSendEngine(value, descriptor: descriptor, context: context)
            deleteCoordination = nil
            createCoordination = nil
        }
        if id == "deleteDraft", let draftID = decodedInput.draftID {
            return await finalizeDelete(
                result,
                draftID: draftID,
                coordination: deleteCoordination,
                expectation: deleteCoordinationExpectation,
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }
        if id == "createDraft", let draftID = decodedInput.draftID,
            let createCoordination
        {
            return finalizeCreate(
                result,
                draftID: draftID,
                coordination: createCoordination,
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }
        return finalize(
            result,
            claim: claim,
            descriptor: descriptor,
            approvalOutcome: approvalOutcome,
            monotonicStart: monotonicStart
        )
    }

    private func finalizeCreate(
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
                envelope,
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: approvalOutcome,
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
                    accountID: claim.accountID,
                    requestID: claim.requestID,
                    actor: .user,
                    grantedScope: .draftWrite(accountID: claim.accountID, draftIDs: [draftID])
                ),
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
        return envelope
    }

    private func callCreateEngine(
        _ value: DraftOperationInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> (MailOperationEnvelope, CreateCoordination?) {
        let request = DraftSaveRequest(
            draftID: value.draftID,
            mode: value.mode,
            threadID: value.threadID,
            replyToRFCMessageID: value.replyToRFCMessageID,
            to: value.to,
            cc: value.cc,
            bcc: value.bcc,
            subject: value.subject,
            bodyHTML: value.bodyHTML,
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
                .succeeded(
                    gmailDraftID: gmailDraftID,
                    threadID: record.threadID,
                    sentSnapshot: request
                )
            )
        } catch NativeDraftCreateError.uncertain {
            return (
                failureEnvelope(
                    id: descriptor.id, context: context,
                    code: .executionFailed, reason: "reconciliationRequired", field: "draftID"
                ),
                .uncertain
            )
        } catch let error as ZenMailExplicitOperationError {
            return (
                mapExplicitEngineError(
                    error,
                    id: descriptor.id,
                    input: .draft(value),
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
                nil
            )
        }
    }

    private func finalizeDelete(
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
                envelope,
                claim: claim,
                descriptor: descriptor,
                approvalOutcome: approvalOutcome,
                monotonicStart: monotonicStart
            )
        }
        let persistenceFailure = {
            self.failureEnvelope(
                id: envelope.operationID,
                context: MailOperationContext(
                    accountID: claim.accountID,
                    requestID: claim.requestID,
                    actor: .user,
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
        guard let envelopeData = try? encoder.encode(envelope) else {
            return persistenceFailure()
        }
        let duration = MailOperationDuration.milliseconds(
            start: monotonicStart,
            end: monotonicClock.nowMilliseconds()
        )
        let state: MailOperationRecordState
        let resultCode: MailOperationResultCode
        let storedEnvelopeData: Data?
        switch coordination {
        case .succeeded, .localSucceeded:
            state = .completed
            resultCode = .success
            storedEnvelopeData = envelopeData
        case .permanentFailure:
            state = .failed
            if case .failure(let failure) = envelope.outcome {
                resultCode = .failure(failure.code)
            } else {
                resultCode = .failure(.executionFailed)
            }
            storedEnvelopeData = envelopeData
        case .transient:
            state = .failed
            resultCode = .failure(.executionFailed)
            storedEnvelopeData = nil
        }
        let result = persistence.coordinateDeleteDraftOperation(
            draftID: draftID,
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: state,
                envelopeData: storedEnvelopeData,
                resultCode: resultCode,
                approvalOutcome: approvalOutcome,
                durationMilliseconds: duration
            ),
            outcome: coordination
        )
        if result == .finalized {
            if coordination == .succeeded || coordination == .localSucceeded {
                do {
                    try await engine.discardStagedOutgoingDraft(
                        accountID: claim.accountID,
                        draftID: draftID
                    )
                    try persistence.deleteMetaValue(
                        accountID: claim.accountID,
                        key: MailPersistenceController.outgoingAttachmentDraftCleanupMetaKeyPrefix
                            + draftID
                    )
                } catch {
                    ZenLog.send.error("outgoing draft staging cleanup failed after durable delete finalization: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
            return envelope
        }
        if result == .resumable {
            return envelope
        }
        return persistenceFailure()
    }

    private func callDeleteEngine(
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
        } catch let error as ZenMailExplicitOperationError {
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

    private func operationClaim(
        id: String,
        input: DecodedInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) throws -> MailOperationClaimRequest {
        let accountHash = try auditHasher.hash(domain: "account", value: context.accountID)
        let inputFingerprint = try auditHasher.hash(
            domain: "input:\(id)",
            value: String(decoding: try input.canonicalData(), as: UTF8.self)
        )
        var resourceHashes: [MailOperationResourceHash] = []
        if let threadID = input.threadID {
            resourceHashes.append(MailOperationResourceHash(
                kind: "thread",
                hash: try auditHasher.hash(domain: "thread", value: threadID)
            ))
        }
        if let draftID = input.draftID {
            resourceHashes.append(MailOperationResourceHash(
                kind: "draft",
                hash: try auditHasher.hash(domain: "draft", value: draftID)
            ))
        }
        let actorKind: String
        let actorSessionHash: String?
        switch context.actor {
        case .user:
            actorKind = "user"
            actorSessionHash = nil
        case .notification:
            actorKind = "notification"
            actorSessionHash = nil
        case .appIntent:
            actorKind = "appIntent"
            actorSessionHash = nil
        }
        return MailOperationClaimRequest(
            accountID: context.accountID,
            requestID: context.requestID,
            operationID: id,
            inputFingerprint: inputFingerprint,
            resourceKind: input.threadID == nil ? (input.draftID == nil ? nil : "draft") : "thread",
            recoveryDraftID: id == "deleteDraft" || id == "createDraft"
                ? input.draftID
                : nil,
            audit: MailOperationAuditMetadata(
                accountHash: accountHash,
                resourceHashes: resourceHashes,
                actorKind: actorKind,
                actorSessionHash: actorSessionHash,
                risk: descriptor.risk
            )
        )
    }

    private func createUncertainReconciliation(
        id: String,
        input: DecodedInput,
        context: MailOperationContext,
        claim: MailOperationClaimRequest,
        monotonicStart: Int64
    ) -> MailOperationEnvelope? {
        guard id == "deleteDraft", let draftID = input.draftID else {
            return nil
        }
        let envelope = failureEnvelope(
            id: id,
            context: context,
            code: .executionFailed,
            reason: "reconciliationRequired",
            field: "draftID"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let envelopeData = try? encoder.encode(envelope) else {
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
        let monotonicEnd = monotonicClock.nowMilliseconds()
        let duration = MailOperationDuration.milliseconds(
            start: monotonicStart,
            end: monotonicEnd
        )
        let result = persistence.failCreateUncertainOperation(
            draftID: draftID,
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: .failed,
                envelopeData: envelopeData,
                resultCode: .failure(.executionFailed),
                approvalOutcome: .notEvaluated,
                durationMilliseconds: duration
            ),
            transitionFromCreating: false
        )
        switch result {
        case .finalized:
            return envelope
        case .mismatch:
            return nil
        case .resumable, .persistenceFailure:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
    }

    private func approvalFailure(
        for outcome: MailOperationApprovalOutcome
    ) -> MailOperationFailure? {
        switch outcome {
        case .approved, .notRequired:
            return nil
        case .denied:
            return MailOperationFailure(code: .approvalDenied, reason: "deniedApproval", field: "approval")
        case .consumed:
            return MailOperationFailure(code: .approvalDenied, reason: "consumedApproval", field: "approval")
        case .missing, .notEvaluated:
            return MailOperationFailure(code: .approvalRequired, reason: "missingApproval", field: "approval")
        }
    }

    private func finalize(
        _ envelope: MailOperationEnvelope,
        claim: MailOperationClaimRequest,
        descriptor: MailOperationDescriptor,
        approvalOutcome: MailOperationApprovalOutcome,
        monotonicStart: Int64
    ) -> MailOperationEnvelope {
        let persistEnvelope: Bool
        switch envelope.outcome {
        case .success:
            persistEnvelope = descriptor.risk != .read
        case .failure:
            persistEnvelope = true
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard !persistEnvelope || (try? encoder.encode(envelope)) != nil else {
            return failureEnvelope(
                id: envelope.operationID,
                context: MailOperationContext(
                    accountID: claim.accountID,
                    requestID: claim.requestID,
                    actor: .user,
                    grantedScope: .mailboxReadOnly(accountID: claim.accountID)
                ),
                code: .executionFailed,
                reason: "persistenceFailure",
                field: nil
            )
        }
        let envelopeData = persistEnvelope ? try? encoder.encode(envelope) : nil
        let state: MailOperationRecordState
        let resultCode: MailOperationResultCode
        switch envelope.outcome {
        case .success:
            state = .completed
            resultCode = .success
        case .failure(let failure):
            state = .failed
            resultCode = .failure(failure.code)
        }
        let monotonicEnd = monotonicClock.nowMilliseconds()
        let duration = MailOperationDuration.milliseconds(
            start: monotonicStart,
            end: monotonicEnd
        )
        let result = persistence.finalizeMailOperation(MailOperationFinalizeRequest(
            accountID: claim.accountID,
            requestID: claim.requestID,
            operationID: claim.operationID,
            inputFingerprint: claim.inputFingerprint,
            state: state,
            envelopeData: envelopeData,
            resultCode: resultCode,
            approvalOutcome: approvalOutcome,
            durationMilliseconds: duration
        ))
        guard result == .finalized else {
            return MailOperationEnvelope(
                operationID: envelope.operationID,
                requestID: claim.requestID,
                outcome: .failure(MailOperationFailure(
                    code: .executionFailed,
                    reason: "persistenceFailure",
                    field: nil
                ))
            )
        }
        return envelope
    }

    private func decodeInput(id: String, data: Data) throws -> DecodedInput {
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

    private func validateInput(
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
            if let failure = validateIdentifier(value.threadID, field: "threadID") {
                return failure
            }
            let maximum = descriptor.maximumResultCount ?? 0
            if value.limit <= 0 || value.limit > maximum {
                return invalid(reason: "outOfRange", field: "limit")
            }
        case .getMessages(let value):
            if let failure = validateIdentifier(value.threadID, field: "threadID") {
                return failure
            }
            let maximum = descriptor.maximumResultCount ?? 0
            if value.limit <= 0 || value.limit > maximum {
                return invalid(reason: "outOfRange", field: "limit")
            }
        case .thread(let value):
            return validateIdentifier(value.threadID, field: "threadID")
        case .label(let value):
            if let failure = validateIdentifier(value.threadID, field: "threadID") {
                return failure
            }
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
                schemaVersion: value.schemaVersion,
                draftID: draftID,
                mode: .compose,
                threadID: value.email.threadID,
                replyToRFCMessageID: value.email.replyToRFCMessageID,
                to: value.email.to,
                cc: value.email.cc,
                bcc: value.email.bcc,
                subject: value.email.subject,
                bodyHTML: value.email.bodyHTML,
                attachments: value.email.attachments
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

    private func validateContext(_ context: MailOperationContext) -> MailOperationFailure? {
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

    private func authorize(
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

    private func validateSnoozeTime(_ until: Int64) -> MailOperationFailure? {
        let now = Int64(wallClock.now().timeIntervalSince1970)
        let maximum = now.addingReportingOverflow(Self.maximumSnoozeSeconds)
        if until <= now || maximum.overflow || until > maximum.partialValue {
            return invalid(reason: "outOfRange", field: "until")
        }
        return nil
    }

    private func callEngine(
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
                    query: value.query,
                    pageToken: value.pageToken,
                    limit: value.limit,
                    accountID: context.accountID
                )
                output = .searchMail(
                    threads: page.threads.map(operationThread),
                    nextPageToken: page.nextPageToken
                )
            case .getThread(let value):
                guard
                    let thread = try await engine.thread(
                        id: value.threadID,
                        accountID: context.accountID
                    )
                else {
                    return resourceNotFoundEnvelope(id: id, context: context, field: "threadID")
                }
                output = .getThread(thread: operationThread(thread))
            case .getMessages(let value):
                let messages = try await engine.messages(
                    threadID: value.threadID,
                    limit: value.limit,
                    accountID: context.accountID
                )
                output = .getThreadMessages(messages: messages.map(operationMessage))
            case .thread(let value):
                output = try await callThreadMutation(
                    id: id,
                    threadID: value.threadID,
                    context: context
                )
            case .label(let value):
                let result: NativeMailboxActionResult
                if id == "applyLabel" {
                    result = try await engine.applyLabel(
                        threadID: value.threadID,
                        labelID: value.labelID,
                        accountID: context.accountID,
                        requestID: context.requestID
                    )
                } else {
                    result = try await engine.removeLabel(
                        threadID: value.threadID,
                        labelID: value.labelID,
                        accountID: context.accountID,
                        requestID: context.requestID
                    )
                }
                output = .mailboxMutation(disposition: operationDisposition(result))
            case .snooze(let value):
                let result = try await engine.snooze(
                    threadID: value.threadID,
                    until: value.until,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                output = .mailboxMutation(disposition: operationDisposition(result))
            case .followUp(let value):
                let result = try await engine.setFollowUpReminder(
                    threadID: value.threadID,
                    dueAt: value.dueAt,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                output = .mailboxMutation(disposition: operationDisposition(result))
            case .updateDraft(let value):
                let request = DraftSaveRequest(
                    draftID: value.draftID,
                    mode: value.mode,
                    threadID: value.threadID,
                    replyToRFCMessageID: value.replyToRFCMessageID,
                    to: value.to,
                    cc: value.cc,
                    bcc: value.bcc,
                    subject: value.subject,
                    bodyHTML: value.bodyHTML,
                    attachments: value.attachments
                )
                let record = try await engine.updateDraft(
                    request,
                    accountID: context.accountID,
                    requestID: context.requestID
                )
                guard let draftOutput = operationDraft(record) else {
                    return failureEnvelope(
                        id: id,
                        context: context,
                        code: .executionFailed,
                        reason: "reconciliationRequired",
                        field: "draftID"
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
            return failureEnvelope(
                id: id,
                context: context,
                code: .cancelled,
                reason: nil,
                field: nil
            )
        } catch let error as ZenMailExplicitOperationError {
            return mapExplicitEngineError(
                error,
                id: id,
                input: input.decodedInput,
                context: context
            )
        } catch {
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "engineFailure",
                field: nil
            )
        }
    }

    private func callSendEngine(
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
        } catch let error as ZenMailExplicitOperationError {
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

    private func callRespondToInviteEngine(
        _ value: RespondToInviteInput,
        descriptor: MailOperationDescriptor,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        do {
            guard let account = try persistence.accounts().first(where: { $0.id == context.accountID }) else {
                return failureEnvelope(
                    id: descriptor.id,
                    context: context,
                    code: .accountNotFound,
                    reason: nil,
                    field: "accountID"
                )
            }
            guard let message = try persistence.messageProjection(
                accountID: context.accountID,
                threadID: value.threadID
            ).first(where: { $0.gmailMessageID == value.messageID }),
                let invite = message.calendarInvite,
                invite.method == .request,
                let organizer = invite.organizer else {
                return failureEnvelope(
                    id: descriptor.id,
                    context: context,
                    code: .resourceNotFound,
                    reason: "invitationUnavailable",
                    field: "messageID"
                )
            }
            let reply = try ICSReplyBuilder.build(
                invite: invite,
                attendeeEmail: account.email,
                attendeeName: account.displayName,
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
                to: [organizer.email],
                subject: subject,
                bodyHTML: "<p>\(responseText): \(escapeHTML(invite.summary))</p>",
                replyToRFCMessageID: message.rfcMessageID,
                threadID: value.threadID,
                draftID: "calendar-rsvp:\(value.messageID):\(invite.sequence):\(value.response.rawValue)",
                calendarReply: reply
            )
            let receipt = try await engine.scheduleSend(
                email,
                executeAfter: wallClock.now(),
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
                        executeAfterMilliseconds: Int64(receipt.executeAfter.timeIntervalSince1970 * 1_000),
                        pending: receipt.pending
                    )
                )
            )
        } catch let error as ZenMailExplicitOperationError {
            return mapExplicitEngineError(
                error,
                id: descriptor.id,
                input: .respondToInvite(value),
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

    private func escapeHTML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func callUndoSendEngine(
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
        } catch let error as ZenMailExplicitOperationError {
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

    private func callThreadMutation(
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
            throw ZenMailExplicitOperationError.unsupported
        }
        return .mailboxMutation(disposition: operationDisposition(result))
    }

    private func mapExplicitEngineError(
        _ error: ZenMailExplicitOperationError,
        id: String,
        input: DecodedInput,
        context: MailOperationContext
    ) -> MailOperationEnvelope {
        switch error {
        case .accountNotFound:
            return failureEnvelope(
                id: id,
                context: context,
                code: .accountNotFound,
                reason: nil,
                field: "accountID"
            )
        case .resourceNotFound:
            return resourceNotFoundEnvelope(
                id: id,
                context: context,
                field: input.draftID == nil ? "threadID" : "draftID"
            )
        case .threadHasNoMessages:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "threadHasNoMessages",
                field: "threadID"
            )
        case .tooManyThreadMessages:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "tooManyThreadMessages",
                field: "threadID"
            )
        case .previousActionFailed:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "previousActionFailed",
                field: "threadID"
            )
        case .alreadyExists:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "alreadyExists",
                field: "draftID"
            )
        case .reconciliationRequired:
            return failureEnvelope(
                id: id,
                context: context,
                code: .executionFailed,
                reason: "reconciliationRequired",
                field: "draftID"
            )
        case .unsupported:
            return failureEnvelope(
                id: id,
                context: context,
                code: .unsupportedOperation,
                reason: "unavailableImplementation",
                field: "id"
            )
        }
    }

    private func operationThread(_ thread: MailThread) -> MailOperationThread {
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

    private func operationMessage(_ message: MailMessage) -> MailOperationMessage {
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

    private func operationDisposition(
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

    private func operationDraft(_ record: DraftRecord) -> MailOperationOutput? {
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

    private func operationDeleteDisposition(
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

    private func validateIdentifier(_ value: String, field: String) -> MailOperationFailure? {
        if value.isEmpty {
            return invalid(reason: "empty", field: field)
        }
        if byteCount(value) > Self.identifierByteLimit {
            return invalid(reason: "tooLong", field: field)
        }
        return nil
    }

    private func byteCount(_ value: String) -> Int {
        value.utf8.count
    }

    private func invalid(reason: String, field: String) -> MailOperationFailure {
        MailOperationFailure(code: .invalidInput, reason: reason, field: field)
    }

    private func scopeDenied() -> MailOperationFailure {
        MailOperationFailure(
            code: .unauthorized,
            reason: "scopeDoesNotAllowOperation",
            field: "grantedScope"
        )
    }

    private func resourceOutside(field: String) -> MailOperationFailure {
        MailOperationFailure(
            code: .unauthorized,
            reason: "resourceOutsideScope",
            field: field
        )
    }

    private func resourceNotFoundEnvelope(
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

    private func envelope(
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

    private func failureEnvelope(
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

private enum DecodedInput {
    case search(SearchMailInput)
    case getThread(GetThreadInput)
    case getMessages(GetThreadMessagesInput)
    case thread(ThreadOperationInput)
    case label(LabelThreadInput)
    case snooze(SnoozeThreadInput)
    case followUp(SetFollowUpReminderInput)
    case draft(DraftOperationInput)
    case deleteDraft(DeleteDraftInput)
    case send(SendMailInput)
    case respondToInvite(RespondToInviteInput)
    case undoSend(UndoSendInput)

    var schemaVersion: Int {
        switch self {
        case .search(let value):
            return value.schemaVersion
        case .getThread(let value):
            return value.schemaVersion
        case .getMessages(let value):
            return value.schemaVersion
        case .thread(let value):
            return value.schemaVersion
        case .label(let value):
            return value.schemaVersion
        case .snooze(let value):
            return value.schemaVersion
        case .followUp(let value):
            return value.schemaVersion
        case .draft(let value):
            return value.schemaVersion
        case .deleteDraft(let value):
            return value.schemaVersion
        case .send(let value):
            return value.schemaVersion
        case .respondToInvite(let value):
            return value.schemaVersion
        case .undoSend(let value):
            return value.schemaVersion
        }
    }

    var threadID: String? {
        switch self {
        case .getThread(let value):
            return value.threadID
        case .getMessages(let value):
            return value.threadID
        case .thread(let value):
            return value.threadID
        case .label(let value):
            return value.threadID
        case .snooze(let value):
            return value.threadID
        case .followUp(let value):
            return value.threadID
        case .respondToInvite(let value):
            return value.threadID
        case .search, .draft, .deleteDraft, .send, .undoSend:
            return nil
        }
    }

    var draftID: String? {
        switch self {
        case .draft(let value):
            return value.draftID
        case .deleteDraft(let value):
            return value.draftID
        case .send(let value):
            return value.email.draftID
        case .search, .getThread, .getMessages, .thread, .label, .snooze, .followUp, .respondToInvite, .undoSend:
            return nil
        }
    }

    func canonicalData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch self {
        case .search(let value):
            return try encoder.encode(value)
        case .getThread(let value):
            return try encoder.encode(value)
        case .getMessages(let value):
            return try encoder.encode(value)
        case .thread(let value):
            return try encoder.encode(value)
        case .label(let value):
            return try encoder.encode(value)
        case .snooze(let value):
            return try encoder.encode(value)
        case .followUp(let value):
            return try encoder.encode(value)
        case .draft(let value):
            return try encoder.encode(value)
        case .deleteDraft(let value):
            return try encoder.encode(value)
        case .send(let value):
            return try encoder.encode(value)
        case .respondToInvite(let value):
            return try encoder.encode(value)
        case .undoSend(let value):
            return try encoder.encode(value)
        }
    }
}

/// Operations whose execution has no crash-recovery-specific dispatch path.
/// Create and delete are intentionally unrepresentable here so generic code
/// cannot accidentally duplicate their safety-sensitive state machines.
private enum StandardEngineInput {
    case search(SearchMailInput)
    case getThread(GetThreadInput)
    case getMessages(GetThreadMessagesInput)
    case thread(ThreadOperationInput)
    case label(LabelThreadInput)
    case snooze(SnoozeThreadInput)
    case followUp(SetFollowUpReminderInput)
    case updateDraft(DraftOperationInput)

    var decodedInput: DecodedInput {
        switch self {
        case .search(let value): return .search(value)
        case .getThread(let value): return .getThread(value)
        case .getMessages(let value): return .getMessages(value)
        case .thread(let value): return .thread(value)
        case .label(let value): return .label(value)
        case .snooze(let value): return .snooze(value)
        case .followUp(let value): return .followUp(value)
        case .updateDraft(let value): return .draft(value)
        }
    }
}

private enum InputDecodeError: Error {
    case notObject
    case unsupportedOperation
}
