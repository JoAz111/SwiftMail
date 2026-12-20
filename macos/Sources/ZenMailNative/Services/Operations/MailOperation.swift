// SPDX-License-Identifier: MIT
//
// This file defines the Mail Operation service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

enum MailOperationRisk: String, Codable, Equatable, Sendable {
    case read
    case draftWrite
    case mailboxMutation
    case send
    case destructive
    case securityRestricted
}

enum MailOperationActor: Codable, Equatable, Sendable {
    case user
    case notification
    case appIntent

    private enum Tag: String {
        case user
        case notification
        case appIntent
    }

    private enum CodingKeys: String, CodingKey {
        case type
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTag = try container.decode(String.self, forKey: .type)
        guard let tag = Tag(rawValue: rawTag) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown mail operation actor type: \(rawTag)"
            )
        }
        switch tag {
        case .user:
            self = .user
        case .notification:
            self = .notification
        case .appIntent:
            self = .appIntent
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .user:
            try container.encode(Tag.user.rawValue, forKey: .type)
        case .notification:
            try container.encode(Tag.notification.rawValue, forKey: .type)
        case .appIntent:
            try container.encode(Tag.appIntent.rawValue, forKey: .type)
        }
    }
}

enum MailOperationScope: Codable, Equatable, Sendable {
    case thread(accountID: String, threadID: String)
    case view(accountID: String, mailbox: String, threadIDs: [String])
    case search(accountID: String, query: String, threadIDs: [String])
    case mailboxReadOnly(accountID: String)
    case draftWrite(accountID: String, draftIDs: [String])

    private enum Tag: String {
        case thread
        case view
        case search
        case mailboxReadOnly
        case draftWrite
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case accountID
        case threadID
        case mailbox
        case threadIDs
        case query
        case draftIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTag = try container.decode(String.self, forKey: .type)
        guard let tag = Tag(rawValue: rawTag) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown mail operation scope type: \(rawTag)"
            )
        }
        switch tag {
        case .thread:
            self = .thread(
                accountID: try container.decode(String.self, forKey: .accountID),
                threadID: try container.decode(String.self, forKey: .threadID)
            )
        case .view:
            self = .view(
                accountID: try container.decode(String.self, forKey: .accountID),
                mailbox: try container.decode(String.self, forKey: .mailbox),
                threadIDs: try container.decode([String].self, forKey: .threadIDs)
            )
        case .search:
            self = .search(
                accountID: try container.decode(String.self, forKey: .accountID),
                query: try container.decode(String.self, forKey: .query),
                threadIDs: try container.decode([String].self, forKey: .threadIDs)
            )
        case .mailboxReadOnly:
            self = .mailboxReadOnly(accountID: try container.decode(String.self, forKey: .accountID))
        case .draftWrite:
            self = .draftWrite(
                accountID: try container.decode(String.self, forKey: .accountID),
                draftIDs: try container.decode([String].self, forKey: .draftIDs)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .thread(let accountID, let threadID):
            try container.encode(Tag.thread.rawValue, forKey: .type)
            try container.encode(accountID, forKey: .accountID)
            try container.encode(threadID, forKey: .threadID)
        case .view(let accountID, let mailbox, let threadIDs):
            try container.encode(Tag.view.rawValue, forKey: .type)
            try container.encode(accountID, forKey: .accountID)
            try container.encode(mailbox, forKey: .mailbox)
            try container.encode(threadIDs, forKey: .threadIDs)
        case .search(let accountID, let query, let threadIDs):
            try container.encode(Tag.search.rawValue, forKey: .type)
            try container.encode(accountID, forKey: .accountID)
            try container.encode(query, forKey: .query)
            try container.encode(threadIDs, forKey: .threadIDs)
        case .mailboxReadOnly(let accountID):
            try container.encode(Tag.mailboxReadOnly.rawValue, forKey: .type)
            try container.encode(accountID, forKey: .accountID)
        case .draftWrite(let accountID, let draftIDs):
            try container.encode(Tag.draftWrite.rawValue, forKey: .type)
            try container.encode(accountID, forKey: .accountID)
            try container.encode(draftIDs, forKey: .draftIDs)
        }
    }
}

struct MailOperationContext: Codable, Equatable, Sendable {
    let accountID: String
    let requestID: UUID
    let actor: MailOperationActor
    let grantedScope: MailOperationScope

    private enum CodingKeys: String, CodingKey {
        case accountID
        case requestID
        case actor
        case grantedScope
    }

    init(accountID: String, requestID: UUID, actor: MailOperationActor, grantedScope: MailOperationScope) {
        self.accountID = accountID
        self.requestID = requestID
        self.actor = actor
        self.grantedScope = grantedScope
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try container.decode(String.self, forKey: .accountID)
        let requestIDString = try container.decode(String.self, forKey: .requestID)
        guard let requestID = UUID(uuidString: requestIDString) else {
            throw DecodingError.dataCorruptedError(
                forKey: .requestID,
                in: container,
                debugDescription: "Invalid UUID string"
            )
        }
        self.requestID = requestID
        actor = try container.decode(MailOperationActor.self, forKey: .actor)
        grantedScope = try container.decode(MailOperationScope.self, forKey: .grantedScope)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accountID, forKey: .accountID)
        try container.encode(requestID.uuidString, forKey: .requestID)
        try container.encode(actor, forKey: .actor)
        try container.encode(grantedScope, forKey: .grantedScope)
    }
}

struct MailOperationDescriptor: Codable, Equatable, Sendable {
    let id: String
    let risk: MailOperationRisk
    let inputSchema: MailOperationSchema
    let outputSchema: MailOperationSchema
    let maximumResultCount: Int?

    private enum CodingKeys: String, CodingKey {
        case id
        case risk
        case inputSchema
        case outputSchema
        case maximumResultCount
    }
}

struct MailOperationSchema: Codable, Equatable, Sendable {
    let name: String
    let version: Int

    private enum CodingKeys: String, CodingKey {
        case name
        case version
    }
}
