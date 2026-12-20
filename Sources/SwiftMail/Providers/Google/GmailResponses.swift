// SPDX-License-Identifier: MIT

import MailFormats
import Foundation
import Security

struct EmptyGmailResponse: Decodable {}

struct GmailVacationSettingsResponse: Decodable {
    let enableAutoReply: Bool?
    let responseSubject: String?
    let responseBodyHtml: String?
    let restrictToContacts: Bool?
    let restrictToDomain: Bool?
    let startTime: Int64?
    let endTime: Int64?

    var settings: VacationSettings {
        VacationSettings(
            enabled: enableAutoReply ?? false,
            subject: responseSubject ?? "",
            bodyHTML: responseBodyHtml ?? "",
            contactsOnly: restrictToContacts ?? false,
            domainOnly: restrictToDomain ?? false,
            startDate: startTime.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) },
            endDate: endTime.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) }
        )
    }
}

struct GmailSendAsListResponse: Decodable {
    let sendAs: [GmailSendAsResponse]
}

struct GmailSendAsResponse: Decodable {
    let sendAsEmail: String
    let displayName: String?
    let signature: String?
    let isPrimary: Bool?
    let verificationStatus: String?

    /// Gmail returns custom aliases before their owner verifies them. Those
    /// pending aliases cannot send mail, so they must not surface in the From
    /// picker or the local identity cache. Primary addresses omit this field.
    var isReadyToSend: Bool {
        verificationStatus != "pending"
    }

    var identity: SendAsIdentity {
        SendAsIdentity(
            email: sendAsEmail,
            displayName: displayName?.isEmpty == true ? nil : displayName,
            signatureHTML: signature ?? "",
            isPrimary: isPrimary ?? false
        )
    }
}

struct GmailAttachmentResponse: Decodable {
    let data: String

    var decodedData: Data? {
        Base64URL.decode(data)
    }
}

extension VacationSettings {
    var gmailBody: [String: Any] {
        var body: [String: Any] = [
            "enableAutoReply": enabled,
            "restrictToContacts": contactsOnly,
            "restrictToDomain": domainOnly,
        ]
        if !subject.isEmpty {
            body["responseSubject"] = subject
        }
        if !bodyHTML.isEmpty {
            body["responseBodyHtml"] = bodyHTML
        }
        if let startDate {
            body["startTime"] = Int64(startDate.timeIntervalSince1970 * 1_000)
        }
        if let endDate {
            body["endTime"] = Int64(endDate.timeIntervalSince1970 * 1_000)
        }
        return body
    }
}

struct GmailRequestFailure: Equatable, Sendable {
    let outcome: GmailRequestOutcome
    let statusCode: Int
    let summary: String
}

enum GmailServiceError: Error, Equatable, Sendable {
    case missingAccount
    case missingTokens(String)
    case tokenLookupFailed(OSStatus)
    case invalidMaxResults(Int)
    case invalidBatchModifyMessageCount(Int)
    case invalidRequest(String)
    case invalidPayload(String)
    case requestFailed(GmailRequestFailure)
    case transportFailed(String)
    case reauthRequired(String)

    var engineStatus: SyncStatus? {
        switch self {
        case .requestFailed(let failure) where failure.outcome == .authFailed:
            return .loginFailed
        case .reauthRequired:
            return .loginFailed
        case .requestFailed(let failure) where failure.outcome == .clockMismatch:
            return .clockMismatch
        default:
            return nil
        }
    }
}

extension GmailServiceError: LocalizedError, CustomStringConvertible {
    var description: String {
        errorDescription ?? "Gmail service error."
    }

    var errorDescription: String? {
        switch self {
        case .missingAccount:
            "Missing Gmail account."
        case .missingTokens(let email):
            "Missing Gmail tokens for \(email)."
        case .tokenLookupFailed(let status):
            "Gmail token lookup failed with status \(status)."
        case .invalidMaxResults(let value):
            "Invalid maxResults value: \(value)."
        case .invalidBatchModifyMessageCount:
            "invalidBatchModifyMessageCount"
        case .invalidRequest(let reason):
            "Invalid Gmail request: \(reason)."
        case .invalidPayload(let reason):
            "Invalid Gmail payload: \(reason)."
        case .requestFailed(let failure):
            "Gmail request failed: \(failure.summary)"
        case .transportFailed(let context):
            "Gmail transport failed before a response was received (\(context))."
        case .reauthRequired:
            "Google authorization must be renewed."
        }
    }
}
