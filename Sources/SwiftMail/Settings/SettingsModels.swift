// SPDX-License-Identifier: MIT


import Foundation

struct AISettings: Equatable, Sendable {
    var classificationEnabled: Bool
    var summariesEnabled: Bool
}

enum SplitInboxMode: String, CaseIterable, Identifiable, Sendable {
    case gmail
    case ai
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gmail: "Gmail"
        case .ai: "AI"
        case .off: "Off"
        }
    }
}

struct SplitInboxSettings: Equatable, Sendable {
    static let defaultAICategories = Set(
        MailIntelligenceCategory.allCases.filter { $0 != .other }
    )

    var mode: SplitInboxMode = .gmail
    var aiCategories = defaultAICategories
}

/// A Gmail send-as identity with its signature.
struct SendAsIdentity: Codable, Identifiable, Equatable, Sendable {
    var email: String
    var displayName: String?
    var signatureHTML: String
    var isPrimary: Bool

    var id: String { email }

    var label: String {
        guard let displayName, !displayName.isEmpty else { return email }
        return "\(displayName) <\(email)>"
    }
}

struct VacationSettings: Equatable, Sendable {
    var enabled = false
    var subject = ""
    var bodyHTML = ""
    var contactsOnly = false
    var domainOnly = false
    var startDate: Date?
    var endDate: Date?
}
