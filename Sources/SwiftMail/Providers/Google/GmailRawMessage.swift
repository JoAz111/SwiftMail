// SPDX-License-Identifier: MIT

// Mirrors the Gmail REST JSON used by native sync, history, send, draft, and MIME parsing.
// Defaults are applied only where Gmail legitimately omits empty collections; mapping into
// app-facing models remains in the parser and sync layers.

import Foundation

struct GmailRawThreadPage: Decodable, Equatable, Sendable {
    let nextPageToken: String?
    let threads: [GmailRawThreadSummary]

    init(nextPageToken: String?, threads: [GmailRawThreadSummary]) {
        self.nextPageToken = nextPageToken
        self.threads = threads
    }

    enum CodingKeys: String, CodingKey {
        case nextPageToken
        case threads
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        threads = try container.decodeIfPresent([GmailRawThreadSummary].self, forKey: .threads) ?? []
    }
}

struct GmailRawThreadSummary: Decodable, Equatable, Sendable {
    let id: String
    let historyId: String?
    let snippet: String?
}

struct GmailRawThread: Decodable, Equatable, Sendable {
    let id: String
    let historyId: String?
    var messages: [GmailRawMessage]
}

struct GmailRawMessage: Decodable, Equatable, Sendable {
    let id: String
    let threadId: String?
    let rawLabelIds: [String]?
    let internalDate: String?
    let snippet: String?
    let payload: GmailRawMessagePart?
    var bodyBytes: Data?

    enum CodingKeys: String, CodingKey {
        case id
        case threadId
        case rawLabelIds = "labelIds"
        case internalDate
        case snippet
        case payload
    }
}

extension GmailRawMessage {
    var labelsForSync: [String] { rawLabelIds ?? [] }
    var labelIds: [String] { labelsForSync }
}

struct GmailRawMessagePart: Decodable, Equatable, Sendable {
    let partId: String?
    let mimeType: String?
    let filename: String?
    let headers: [GmailRawHeader]?
    let body: GmailRawMessageBody?
    let parts: [GmailRawMessagePart]?
}

struct GmailRawHeader: Decodable, Equatable, Sendable {
    let name: String
    let value: String
}

struct GmailRawMessageBody: Decodable, Equatable, Sendable {
    let data: String?
    let attachmentId: String?
    let size: Int?
}

struct GmailRawHistoryPage: Decodable, Equatable, Sendable {
    let historyId: String?
    let nextPageToken: String?
    let history: [GmailRawHistory]

    enum CodingKeys: String, CodingKey {
        case historyId
        case nextPageToken
        case history
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        historyId = try container.decodeIfPresent(String.self, forKey: .historyId)
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        history = try container.decodeIfPresent([GmailRawHistory].self, forKey: .history) ?? []
    }
}

extension GmailRawHistoryPage {
    var changedThreadIDs: [String] {
        var ordered = [String]()
        for history in history {
            for id in history.changedThreadIDs where !ordered.contains(id) {
                ordered.append(id)
            }
        }
        return ordered
    }
}

struct GmailRawHistory: Decodable, Equatable, Sendable {
    let id: String?
    let messages: [GmailRawHistoryMessageRef]?
    let messagesAdded: [GmailRawHistoryMessageContainer]?
    let messagesDeleted: [GmailRawHistoryMessageContainer]?
    let labelsAdded: [GmailRawHistoryMessageContainer]?
    let labelsRemoved: [GmailRawHistoryMessageContainer]?
}

extension GmailRawHistory {
    var changedThreadIDs: [String] {
        let refs = (messages ?? [])
            + (messagesAdded ?? []).compactMap(\.message)
            + (messagesDeleted ?? []).compactMap(\.message)
            + (labelsAdded ?? []).compactMap(\.message)
            + (labelsRemoved ?? []).compactMap(\.message)
        var ordered = [String]()
        for ref in refs {
            guard let threadId = ref.threadId, !ordered.contains(threadId) else { continue }
            ordered.append(threadId)
        }
        return ordered
    }
}

struct GmailRawHistoryMessageContainer: Decodable, Equatable, Sendable {
    let message: GmailRawHistoryMessageRef?
    /// For `labelsAdded`/`labelsRemoved`: the labels this record added or removed.
    let labelIds: [String]?
}

struct GmailRawHistoryMessageRef: Decodable, Equatable, Sendable {
    let id: String
    let threadId: String?
    private let rawLabelIds: [String]?

    enum CodingKeys: String, CodingKey {
        case id
        case threadId
        case rawLabelIds = "labelIds"
    }
}

extension GmailRawHistoryMessageRef {
    var labelsForSync: [String] { rawLabelIds ?? [] }
}

struct GmailSentMessage: Decodable, Equatable, Sendable {
    let id: String
    let threadId: String?
    let labelIds: [String]

    init(id: String, threadId: String?, labelIds: [String]) {
        self.id = id
        self.threadId = threadId
        self.labelIds = labelIds
    }

    enum CodingKeys: String, CodingKey {
        case id
        case threadId
        case labelIds
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        threadId = try container.decodeIfPresent(String.self, forKey: .threadId)
        labelIds = try container.decodeIfPresent([String].self, forKey: .labelIds) ?? []
    }
}

struct GmailDraftEnvelope: Decodable, Equatable, Sendable {
    let id: String
    let message: GmailRawMessage?
}

struct GmailRawDraftPage: Decodable, Equatable, Sendable {
    let nextPageToken: String?
    let drafts: [GmailDraftEnvelope]

    enum CodingKeys: String, CodingKey {
        case nextPageToken
        case drafts
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        drafts = try container.decodeIfPresent([GmailDraftEnvelope].self, forKey: .drafts) ?? []
    }
}
