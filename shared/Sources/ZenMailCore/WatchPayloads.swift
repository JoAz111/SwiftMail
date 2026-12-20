import Foundation

/// The compact thread projection transferred to Apple Watch.
public struct WatchThreadSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: MailThreadID
    public let sender: String
    public let senderEmail: String?
    public let subject: String
    public let body: String
    public let preview: String
    public let recipients: [String]
    public let priority: MailPriority
    public let category: MailCategory
    public let isUnread: Bool
    public let isStarred: Bool
    public let priorityRank: Int?
    public let urgencyReason: String?
    public let receivedAt: Date
    public let replyMessageID: String?

    public init(thread: CompanionThread) {
        id = thread.id
        sender = thread.sender
        senderEmail = thread.senderEmail
        subject = thread.subject
        body = thread.body
        preview = thread.preview
        recipients = thread.recipients
        priority = thread.priority
        category = thread.category
        isUnread = thread.isUnread
        isStarred = thread.isStarred
        priorityRank = thread.priorityRank
        urgencyReason = thread.urgencyReason
        receivedAt = thread.receivedAt
        replyMessageID = thread.replyMessageID
    }

    public var companionThread: CompanionThread {
        CompanionThread(
            id: id,
            sender: sender,
            senderEmail: senderEmail,
            subject: subject,
            body: body,
            preview: preview,
            recipients: recipients,
            priority: priority,
            category: category,
            isUnread: isUnread,
            isStarred: isStarred,
            priorityRank: priorityRank,
            urgencyReason: urgencyReason,
            receivedAt: receivedAt,
            replyMessageID: replyMessageID
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sender
        case senderEmail
        case subject
        case body
        case preview
        case recipients
        case priority
        case category
        case isUnread
        case isStarred
        case priorityRank
        case urgencyReason
        case receivedAt
        case replyMessageID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let priority = try container.decode(
            MailPriority.self,
            forKey: .priority
        )

        id = try container.decode(MailThreadID.self, forKey: .id)
        sender = try container.decode(String.self, forKey: .sender)
        senderEmail = try container.decodeIfPresent(
            String.self,
            forKey: .senderEmail
        )
        subject = try container.decode(String.self, forKey: .subject)
        body = try container.decode(String.self, forKey: .body)
        preview = try container.decode(String.self, forKey: .preview)
        recipients = try container.decode([String].self, forKey: .recipients)
        self.priority = priority
        category = try container.decodeIfPresent(
            MailCategory.self,
            forKey: .category
        ) ?? (priority == .high ? .priority : .other)
        isUnread = try container.decodeIfPresent(
            Bool.self,
            forKey: .isUnread
        ) ?? true
        isStarred = try container.decodeIfPresent(
            Bool.self,
            forKey: .isStarred
        ) ?? false
        priorityRank = try container.decodeIfPresent(
            Int.self,
            forKey: .priorityRank
        )
        urgencyReason = try container.decodeIfPresent(
            String.self,
            forKey: .urgencyReason
        )
        receivedAt = try container.decode(Date.self, forKey: .receivedAt)
        replyMessageID = try container.decodeIfPresent(String.self, forKey: .replyMessageID)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sender, forKey: .sender)
        try container.encodeIfPresent(senderEmail, forKey: .senderEmail)
        try container.encode(subject, forKey: .subject)
        try container.encode(body, forKey: .body)
        try container.encode(preview, forKey: .preview)
        try container.encode(recipients, forKey: .recipients)
        try container.encode(priority, forKey: .priority)
        try container.encode(category, forKey: .category)
        try container.encode(isUnread, forKey: .isUnread)
        try container.encode(isStarred, forKey: .isStarred)
        try container.encodeIfPresent(priorityRank, forKey: .priorityRank)
        try container.encodeIfPresent(urgencyReason, forKey: .urgencyReason)
        try container.encode(receivedAt, forKey: .receivedAt)
        try container.encodeIfPresent(replyMessageID, forKey: .replyMessageID)
    }
}

/// Latest-value Watch state. The outer version is independent from
/// `MailOperation` so either phone/Watch contract can evolve separately.
public struct WatchMailboxSnapshotPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let accountID: MailAccountID
    public let revision: UInt64
    public let generatedAt: Date
    public let totalInboxCount: Int
    public let priorityThreads: [WatchThreadSummary]
    public let acknowledgedOperationIDs: [UUID]

    public init(
        accountID: MailAccountID,
        revision: UInt64,
        generatedAt: Date,
        totalInboxCount: Int,
        priorityThreads: [WatchThreadSummary],
        acknowledgedOperationIDs: [UUID] = []
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.accountID = accountID
        self.revision = revision
        self.generatedAt = generatedAt
        self.totalInboxCount = max(totalInboxCount, priorityThreads.count)
        self.priorityThreads = priorityThreads
        self.acknowledgedOperationIDs = acknowledgedOperationIDs
    }

    public init(
        snapshot: MailboxSnapshot,
        acknowledgedOperationIDs: [UUID] = []
    ) {
        self.init(
            accountID: snapshot.accountID,
            revision: snapshot.revision,
            generatedAt: snapshot.fetchedAt,
            totalInboxCount: snapshot.totalCount,
            priorityThreads: snapshot.inboxThreads
                .filter(\.isUrgent)
                .map(WatchThreadSummary.init),
            acknowledgedOperationIDs: acknowledgedOperationIDs
        )
    }

    public var hasConsistentAccountScope: Bool {
        priorityThreads.allSatisfy { $0.id.accountID == accountID }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case accountID
        case revision
        case generatedAt
        case totalInboxCount
        case priorityThreads
        case acknowledgedOperationIDs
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

        let accountID = try container.decode(
            MailAccountID.self,
            forKey: .accountID
        )
        let priorityThreads = try container.decode(
            [WatchThreadSummary].self,
            forKey: .priorityThreads
        )

        if let actualAccountID = priorityThreads
            .map(\.id.accountID)
            .first(where: { $0 != accountID })
        {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: actualAccountID
            )
        }

        schemaVersion = version
        self.accountID = accountID
        revision = try container.decode(UInt64.self, forKey: .revision)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        totalInboxCount = max(
            try container.decode(Int.self, forKey: .totalInboxCount),
            priorityThreads.count
        )
        self.priorityThreads = priorityThreads
        acknowledgedOperationIDs = try container.decode(
            [UUID].self,
            forKey: .acknowledgedOperationIDs
        )
    }

    public func encode(to encoder: any Encoder) throws {
        if let actualAccountID = priorityThreads
            .map(\.id.accountID)
            .first(where: { $0 != accountID })
        {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: actualAccountID
            )
        }

        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(accountID, forKey: .accountID)
        try container.encode(revision, forKey: .revision)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encode(totalInboxCount, forKey: .totalInboxCount)
        try container.encode(priorityThreads, forKey: .priorityThreads)
        try container.encode(
            acknowledgedOperationIDs,
            forKey: .acknowledgedOperationIDs
        )
    }
}

/// Reliable Watch-to-phone action transfer. `MailOperation` supplies the
/// idempotency key and account scope; this payload supplies Watch wire version.
public struct WatchMailActionPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let operation: MailOperation

    public init(operation: MailOperation) {
        schemaVersion = Self.currentSchemaVersion
        self.operation = operation
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case operation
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

        schemaVersion = version
        operation = try container.decode(
            MailOperation.self,
            forKey: .operation
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(operation, forKey: .operation)
    }
}
