import Foundation

public enum MailWireError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedVersion(expected: Int, actual: Int)
    case accountMismatch(expected: MailAccountID, actual: MailAccountID)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(expected, actual):
            "Unsupported mail payload version \(actual); expected \(expected)."
        case let .accountMismatch(expected, actual):
            "Mail account \(actual) does not match operation account \(expected)."
        }
    }
}

/// Provider-neutral user intent. The enum deliberately isn't `Codable`; all
/// durable encoding goes through the explicitly versioned `MailOperation`.
public enum MailAction: Equatable, Sendable {
    case done(threadID: MailThreadID)
    case trash(threadID: MailThreadID)
    case later(threadID: MailThreadID, until: Date?)
    case reply(threadID: MailThreadID, messageID: String, body: String)
    case compose(recipients: [String], subject: String, body: String)
    case restoreInbox(threadID: MailThreadID)
    case restoreTrash(threadID: MailThreadID)
    case archiveLowAttentionBundle(bundleID: String)
    case restoreLowAttentionBundle(bundleID: String)
    case unsubscribe(senderEmail: String)

    fileprivate var scopedAccountID: MailAccountID? {
        switch self {
        case let .done(threadID),
             let .trash(threadID),
             let .later(threadID, _),
             let .reply(threadID, _, _),
             let .restoreInbox(threadID),
             let .restoreTrash(threadID):
            threadID.accountID
        case .compose,
             .archiveLowAttentionBundle,
             .restoreLowAttentionBundle,
             .unsubscribe:
            nil
        }
    }
}

/// Compatibility name retained for early companion integrations.
public typealias CompanionAction = MailAction

/// A stable, idempotent command envelope suitable for persistence, retries,
/// App Intents, and phone/Watch delivery.
public struct MailOperation: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let id: UUID
    public let accountID: MailAccountID
    public let createdAt: Date
    public let action: MailAction

    public init(
        id: UUID = UUID(),
        accountID: MailAccountID,
        createdAt: Date = Date(),
        action: MailAction
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.accountID = accountID
        self.createdAt = createdAt
        self.action = action
    }

    public var hasConsistentAccountScope: Bool {
        action.scopedAccountID.map { $0 == accountID } ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case accountID
        case createdAt
        case action
    }

    private enum ActionCodingKeys: String, CodingKey {
        case kind
        case threadID
        case until
        case messageID
        case body
        case recipients
        case subject
        case bundleID
        case senderEmail
    }

    private enum ActionKind: String, Codable {
        case done
        case trash
        case later
        case reply
        case compose
        case restoreInbox = "restore_inbox"
        case restoreTrash = "restore_trash"
        case archiveLowAttentionBundle = "archive_low_attention_bundle"
        case restoreLowAttentionBundle = "restore_low_attention_bundle"
        case unsubscribe
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)

        guard version == Self.currentSchemaVersion else {
            throw MailWireError.unsupportedVersion(
                expected: Self.currentSchemaVersion,
                actual: version
            )
        }

        let id = try container.decode(UUID.self, forKey: .id)
        let accountID = try container.decode(
            MailAccountID.self,
            forKey: .accountID
        )
        let createdAt = try container.decode(Date.self, forKey: .createdAt)
        let actionContainer = try container.nestedContainer(
            keyedBy: ActionCodingKeys.self,
            forKey: .action
        )
        let kind = try actionContainer.decode(ActionKind.self, forKey: .kind)
        let action: MailAction

        switch kind {
        case .done:
            action = .done(
                threadID: try actionContainer.decode(
                    MailThreadID.self,
                    forKey: .threadID
                )
            )
        case .trash:
            action = .trash(
                threadID: try actionContainer.decode(
                    MailThreadID.self,
                    forKey: .threadID
                )
            )
        case .later:
            action = .later(
                threadID: try actionContainer.decode(
                    MailThreadID.self,
                    forKey: .threadID
                ),
                until: try actionContainer.decodeIfPresent(
                    Date.self,
                    forKey: .until
                )
            )
        case .reply:
            action = .reply(
                threadID: try actionContainer.decode(
                    MailThreadID.self,
                    forKey: .threadID
                ),
                messageID: try actionContainer.decode(String.self, forKey: .messageID),
                body: try actionContainer.decode(String.self, forKey: .body)
            )
        case .compose:
            action = .compose(
                recipients: try actionContainer.decode(
                    [String].self,
                    forKey: .recipients
                ),
                subject: try actionContainer.decode(
                    String.self,
                    forKey: .subject
                ),
                body: try actionContainer.decode(
                    String.self,
                    forKey: .body
                )
            )
        case .restoreInbox:
            action = .restoreInbox(
                threadID: try actionContainer.decode(
                    MailThreadID.self,
                    forKey: .threadID
                )
            )
        case .restoreTrash:
            action = .restoreTrash(
                threadID: try actionContainer.decode(
                    MailThreadID.self,
                    forKey: .threadID
                )
            )
        case .archiveLowAttentionBundle:
            action = .archiveLowAttentionBundle(
                bundleID: try actionContainer.decode(
                    String.self,
                    forKey: .bundleID
                )
            )
        case .restoreLowAttentionBundle:
            action = .restoreLowAttentionBundle(
                bundleID: try actionContainer.decode(
                    String.self,
                    forKey: .bundleID
                )
            )
        case .unsubscribe:
            action = .unsubscribe(
                senderEmail: try actionContainer.decode(
                    String.self,
                    forKey: .senderEmail
                )
            )
        }

        if let actualAccountID = action.scopedAccountID,
           actualAccountID != accountID
        {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: actualAccountID
            )
        }

        schemaVersion = version
        self.id = id
        self.accountID = accountID
        self.createdAt = createdAt
        self.action = action
    }

    public func encode(to encoder: any Encoder) throws {
        if let actualAccountID = action.scopedAccountID,
           actualAccountID != accountID
        {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: actualAccountID
            )
        }

        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(accountID, forKey: .accountID)
        try container.encode(createdAt, forKey: .createdAt)
        var actionContainer = container.nestedContainer(
            keyedBy: ActionCodingKeys.self,
            forKey: .action
        )

        switch action {
        case let .done(threadID):
            try actionContainer.encode(ActionKind.done, forKey: .kind)
            try actionContainer.encode(threadID, forKey: .threadID)
        case let .trash(threadID):
            try actionContainer.encode(ActionKind.trash, forKey: .kind)
            try actionContainer.encode(threadID, forKey: .threadID)
        case let .later(threadID, until):
            try actionContainer.encode(ActionKind.later, forKey: .kind)
            try actionContainer.encode(threadID, forKey: .threadID)
            try actionContainer.encodeIfPresent(until, forKey: .until)
        case let .reply(threadID, messageID, body):
            try actionContainer.encode(messageID, forKey: .messageID)
            try actionContainer.encode(ActionKind.reply, forKey: .kind)
            try actionContainer.encode(threadID, forKey: .threadID)
            try actionContainer.encode(body, forKey: .body)
        case let .compose(recipients, subject, body):
            try actionContainer.encode(ActionKind.compose, forKey: .kind)
            try actionContainer.encode(recipients, forKey: .recipients)
            try actionContainer.encode(subject, forKey: .subject)
            try actionContainer.encode(body, forKey: .body)
        case let .restoreInbox(threadID):
            try actionContainer.encode(ActionKind.restoreInbox, forKey: .kind)
            try actionContainer.encode(threadID, forKey: .threadID)
        case let .restoreTrash(threadID):
            try actionContainer.encode(ActionKind.restoreTrash, forKey: .kind)
            try actionContainer.encode(threadID, forKey: .threadID)
        case let .archiveLowAttentionBundle(bundleID):
            try actionContainer.encode(
                ActionKind.archiveLowAttentionBundle,
                forKey: .kind
            )
            try actionContainer.encode(bundleID, forKey: .bundleID)
        case let .restoreLowAttentionBundle(bundleID):
            try actionContainer.encode(
                ActionKind.restoreLowAttentionBundle,
                forKey: .kind
            )
            try actionContainer.encode(bundleID, forKey: .bundleID)
        case let .unsubscribe(senderEmail):
            try actionContainer.encode(ActionKind.unsubscribe, forKey: .kind)
            try actionContainer.encode(senderEmail, forKey: .senderEmail)
        }
    }
}

/// The provider boundary used by companion UI. Gmail, persistence, OAuth, and
/// Watch Connectivity adapters can conform without leaking provider types.
public protocol MailboxServing: Sendable {
    func fetchInbox() async throws -> MailboxSnapshot
    func perform(_ operation: MailOperation) async throws
}

public extension MailboxServing {
    @discardableResult
    func perform(
        _ action: MailAction,
        accountID: MailAccountID,
        operationID: UUID = UUID(),
        createdAt: Date = Date()
    ) async throws -> MailOperation {
        let operation = MailOperation(
            id: operationID,
            accountID: accountID,
            createdAt: createdAt,
            action: action
        )
        try await perform(operation)
        return operation
    }
}
