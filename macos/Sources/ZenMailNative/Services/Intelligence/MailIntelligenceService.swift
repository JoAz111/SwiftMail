// SPDX-License-Identifier: MIT
//
// This file defines the Mail Intelligence Service service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

enum MailIntelligenceAvailability: Equatable, Sendable {
    case available
    case appleIntelligenceDisabled
    case modelNotReady
    case unavailable
}

enum MailIntelligenceCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case priority
    case personal
    case transactions
    case newsletters
    case promotions
    case notifications
    case other

    var displayName: String {
        switch self {
        case .priority: "Priority"
        case .personal: "Personal"
        case .transactions: "Transactions"
        case .newsletters: "Newsletters"
        case .promotions: "Promotions"
        case .notifications: "Notifications"
        case .other: "Other"
        }
    }
}

/// Versioned local classification record. Versioning makes the new taxonomy
/// apply only to mail classified by the current incoming-mail pipeline; legacy
/// categories remain harmless cache data and never leak into Smart tabs.
struct MailIntelligenceClassification: Codable, Equatable, Sendable {
    static let currentVersion = 2

    let version: Int
    let sourceMessageID: String
    let category: MailIntelligenceCategory

    init(sourceMessageID: String, category: MailIntelligenceCategory) {
        version = Self.currentVersion
        self.sourceMessageID = sourceMessageID
        self.category = category
    }

    init?(storedValue: String) {
        guard let data = storedValue.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.version == Self.currentVersion,
              !decoded.sourceMessageID.isEmpty
        else { return nil }
        self = decoded
    }

    func storedValue() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let value = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return value
    }
}

/// A bounded, plain-text projection of hostile email content. Keeping the
/// bounds here makes every intelligence provider consume the same minimal
/// input and prevents prompts from accidentally receiving full messages.
struct MailIntelligenceInput: Equatable, Sendable {
    static let maximumSubjectCharacters = 256
    static let maximumClassificationBodyCharacters = 400
    static let maximumSummaryBodyCharacters = 3_000

    let subject: String
    let bodyText: String
    let gmailImportant: Bool

    static func classification(
        subject: String,
        bodyText: String?,
        gmailImportant: Bool
    ) -> Self {
        return Self(
            subject: boundedSubject(subject),
            bodyText: String((bodyText ?? "").prefix(maximumClassificationBodyCharacters)),
            gmailImportant: gmailImportant
        )
    }

    static func summary(subject: String, bodyText: String) -> Self {
        Self(
            subject: boundedSubject(subject),
            bodyText: String(bodyText.prefix(maximumSummaryBodyCharacters)),
            gmailImportant: false
        )
    }

    private static func boundedSubject(_ subject: String) -> String {
        let normalized = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((normalized.isEmpty ? "(No subject)" : normalized)
            .prefix(maximumSubjectCharacters))
    }
}

protocol MailIntelligenceProviding: Sendable {
    var availability: MailIntelligenceAvailability { get }

    func classify(
        subject: String,
        bodyText: String?,
        gmailImportant: Bool
    ) async throws -> MailIntelligenceCategory

    func summarize(
        subject: String,
        bodyText: String,
        languageCode: String?
    ) -> AsyncThrowingStream<String, Error>
}

struct MailIntelligenceCandidate: Equatable, Sendable {
    let accountID: String
    let threadID: String
    let messageID: String
    let subject: String
    let bodyText: String?
    let gmailImportant: Bool
}
