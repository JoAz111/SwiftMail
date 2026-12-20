import Foundation

/// A bounded projection of mail that ZenMail has grouped as low attention.
/// `totalCount` may exceed `visibleThreads.count` when a compact surface only
/// receives the first few rows.
public struct LowAttentionBundle: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let accountID: MailAccountID
    public let visibleThreads: [CompanionThread]
    public let totalCount: Int
    public let explanation: String

    public init(
        id: String,
        accountID: MailAccountID,
        visibleThreads: [CompanionThread],
        totalCount: Int,
        explanation: String
    ) {
        self.id = id
        self.accountID = accountID
        self.visibleThreads = visibleThreads
        self.totalCount = max(totalCount, visibleThreads.count)
        self.explanation = explanation
    }

    public var isBoundedProjection: Bool {
        totalCount > visibleThreads.count
    }

    public var hasConsistentAccountScope: Bool {
        visibleThreads.allSatisfy {
            $0.accountID == accountID && $0.priority == .lowAttention
        }
    }

    public var senderEmails: [String] {
        var seen = Set<String>()

        return visibleThreads.compactMap(\.senderEmail).filter {
            seen.insert($0).inserted
        }
    }
}
