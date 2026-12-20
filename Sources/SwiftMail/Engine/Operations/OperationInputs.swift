// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

struct SearchMailInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let query: String
    let pageToken: String?
    let limit: Int

    enum CodingKeys: String, CodingKey {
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

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case threadID
        case limit
    }
}

struct GetThreadMessagesInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String
    let limit: Int

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case threadID
        case limit
    }
}

struct ThreadOperationInput: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let threadID: String

    enum CodingKeys: String, CodingKey {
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

    enum CodingKeys: String, CodingKey {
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

    enum CodingKeys: String, CodingKey {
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

    enum CodingKeys: String, CodingKey {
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
