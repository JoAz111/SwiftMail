// SPDX-License-Identifier: MIT

import Foundation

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

    enum CodingKeys: String, CodingKey {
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

    enum CodingKeys: String, CodingKey {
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
