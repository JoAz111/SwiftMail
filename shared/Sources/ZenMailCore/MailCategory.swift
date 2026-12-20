import Foundation

/// The single ZenMail category stored on a thread. Categories are
/// provider-neutral and mutually exclusive.
public enum MailCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case priority
    case personal
    case transactions
    case newsletters
    case promotions
    case notifications
    case other

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .priority:
            "Priority"
        case .personal:
            "Personal"
        case .transactions:
            "Transactions"
        case .newsletters:
            "Newsletters"
        case .promotions:
            "Promotions"
        case .notifications:
            "Notifications"
        case .other:
            "Other"
        }
    }
}

/// A selectable Inbox projection. `all` is a view over every stored category,
/// not a category assigned to a thread.
public enum InboxSplit: String, Codable, CaseIterable, Identifiable, Sendable {
    case priority
    case personal
    case transactions
    case newsletters
    case promotions
    case notifications
    case other
    case all

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .priority:
            "Priority"
        case .personal:
            "Personal"
        case .transactions:
            "Transactions"
        case .newsletters:
            "Newsletters"
        case .promotions:
            "Promotions"
        case .notifications:
            "Notifications"
        case .other:
            "Other"
        case .all:
            "All"
        }
    }

    public var category: MailCategory? {
        MailCategory(rawValue: rawValue)
    }
}
