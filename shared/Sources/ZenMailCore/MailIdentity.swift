import Foundation

/// A provider-neutral account identifier. Provider resource IDs are only
/// unique within one account, so every durable mail identity includes this ID.
public struct MailAccountID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public static let preview = MailAccountID("preview@swiftmail.example")
}

extension MailAccountID: CustomStringConvertible {
    public var description: String {
        rawValue
    }
}

/// A thread identity scoped to the account that owns the provider resource.
public struct MailThreadID: Codable, Hashable, Sendable {
    public let accountID: MailAccountID
    public let providerID: String

    public init(accountID: MailAccountID, providerID: String) {
        self.accountID = accountID
        self.providerID = providerID
    }
}

extension MailThreadID: CustomStringConvertible {
    public var description: String {
        "\(accountID.rawValue):\(providerID)"
    }
}
