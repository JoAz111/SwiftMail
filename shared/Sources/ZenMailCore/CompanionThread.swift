import Foundation

public enum MailPriority: String, Codable, CaseIterable, Sendable {
    case high
    case normal
    case lowAttention
}

/// A compact, provider-neutral thread representation suitable for iPhone and
/// Apple Watch companion surfaces.
public struct CompanionThread: Codable, Hashable, Identifiable, Sendable {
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

    public init(
        id: MailThreadID,
        sender: String,
        senderEmail: String? = nil,
        subject: String,
        body: String,
        preview: String,
        recipients: [String] = [],
        priority: MailPriority = .normal,
        category: MailCategory? = nil,
        isUnread: Bool = true,
        isStarred: Bool = false,
        priorityRank: Int? = nil,
        urgencyReason: String? = nil,
        receivedAt: Date,
        replyMessageID: String? = nil
    ) {
        self.id = id
        self.sender = sender
        self.senderEmail = senderEmail
        self.subject = subject
        self.body = body
        self.preview = preview
        self.recipients = recipients
        self.priority = priority
        self.category = category
            ?? (priority == .high ? .priority : .other)
        self.isUnread = isUnread
        self.isStarred = isStarred
        self.priorityRank = priorityRank
        self.urgencyReason = urgencyReason
        self.receivedAt = receivedAt
        self.replyMessageID = replyMessageID
    }

    /// Source-compatible convenience for preview and test call sites that use
    /// a provider ID string directly.
    public init(
        id: String,
        accountID: MailAccountID = .preview,
        sender: String,
        senderEmail: String? = nil,
        subject: String,
        body: String,
        preview: String,
        recipients: [String] = [],
        priority: MailPriority? = nil,
        category: MailCategory? = nil,
        isUnread: Bool = true,
        isStarred: Bool = false,
        priorityRank: Int? = nil,
        urgencyReason: String? = nil,
        receivedAt: Date,
        replyMessageID: String? = nil
    ) {
        let resolvedPriority = priority
            ?? (urgencyReason == nil ? .normal : .high)
        self.init(
            id: MailThreadID(accountID: accountID, providerID: id),
            sender: sender,
            senderEmail: senderEmail,
            subject: subject,
            body: body,
            preview: preview,
            recipients: recipients,
            priority: resolvedPriority,
            category: category,
            isUnread: isUnread,
            isStarred: isStarred,
            priorityRank: priorityRank,
            urgencyReason: urgencyReason,
            receivedAt: receivedAt,
            replyMessageID: replyMessageID
        )
    }

    public var accountID: MailAccountID {
        id.accountID
    }

    public var isUrgent: Bool {
        priority == .high
    }

    public var senderInitials: String {
        let initials = sender
            .split(whereSeparator: \.isWhitespace)
            .prefix(2)
            .compactMap(\.first)

        return initials.isEmpty
            ? "?"
            : initials.map(String.init).joined().uppercased()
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

        self.init(
            id: try container.decode(MailThreadID.self, forKey: .id),
            sender: try container.decode(String.self, forKey: .sender),
            senderEmail: try container.decodeIfPresent(
                String.self,
                forKey: .senderEmail
            ),
            subject: try container.decode(String.self, forKey: .subject),
            body: try container.decode(String.self, forKey: .body),
            preview: try container.decode(String.self, forKey: .preview),
            recipients: try container.decode(
                [String].self,
                forKey: .recipients
            ),
            priority: priority,
            category: try container.decodeIfPresent(
                MailCategory.self,
                forKey: .category
            ),
            isUnread: try container.decodeIfPresent(
                Bool.self,
                forKey: .isUnread
            ) ?? true,
            isStarred: try container.decodeIfPresent(
                Bool.self,
                forKey: .isStarred
            ) ?? false,
            priorityRank: try container.decodeIfPresent(
                Int.self,
                forKey: .priorityRank
            ),
            urgencyReason: try container.decodeIfPresent(
                String.self,
                forKey: .urgencyReason
            ),
            receivedAt: try container.decode(Date.self, forKey: .receivedAt),
            replyMessageID: try container.decodeIfPresent(String.self, forKey: .replyMessageID)
        )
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

public struct MailboxSnapshot: Codable, Equatable, Sendable {
    public let accountID: MailAccountID
    public let inboxThreads: [CompanionThread]
    public let fetchedAt: Date
    public let revision: UInt64
    public let totalCount: Int
    public let nextPageToken: String?
    public let lowAttentionBundle: LowAttentionBundle?

    public init(
        accountID: MailAccountID = .preview,
        inboxThreads: [CompanionThread],
        fetchedAt: Date = Date(),
        revision: UInt64 = 0,
        totalCount: Int? = nil,
        nextPageToken: String? = nil,
        lowAttentionBundle: LowAttentionBundle? = nil
    ) {
        self.accountID = accountID
        self.inboxThreads = inboxThreads
        self.fetchedAt = fetchedAt
        self.revision = revision
        self.totalCount = max(totalCount ?? inboxThreads.count, inboxThreads.count)
        self.nextPageToken = nextPageToken
        self.lowAttentionBundle = lowAttentionBundle
    }

    public var hasConsistentAccountScope: Bool {
        inboxThreads.allSatisfy { $0.accountID == accountID }
            && lowAttentionBundle.map {
                $0.accountID == accountID && $0.hasConsistentAccountScope
            } != false
    }
}
