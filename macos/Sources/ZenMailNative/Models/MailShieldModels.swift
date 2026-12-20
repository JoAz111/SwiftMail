// SPDX-License-Identifier: MIT
//
// This file defines the Mail Shield Models domain value types used across the native engine and UI. These types describe state and contracts; network and persistence behavior belongs to the surrounding services.

import Foundation

enum MailShieldSeverity: Int, Comparable, Equatable, Sendable {
    case caution = 1
    case high = 2
    case critical = 3

    static func < (lhs: MailShieldSeverity, rhs: MailShieldSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum MailShieldSignalKind: String, Equatable, Sendable {
    case paymentChange
    case credentialRequest
    case giftCardRequest
    case payrollChange
    case sensitiveDataRequest
    case lookalikeDomain
    case brandImpersonation
    case punycodeDomain
    case threadIdentityChanged
    case newlyRegisteredDomain
    case genericTaskFromChangedIdentity
    case urgencyPressure
    case secrecyRequest
    case processBypass
    case deceptiveLink
    case riskyLink
    case externalCredentialLink
    case dangerousAttachment
    case suspiciousAttachment
}

struct MailShieldSignal: Identifiable, Equatable, Sendable {
    let kind: MailShieldSignalKind
    let detail: String

    var id: String { kind.rawValue }
}

struct MailShieldVerdict: Equatable, Sendable {
    let messageID: MailMessage.ID
    let senderDomain: String?
    let severity: MailShieldSeverity
    let signals: [MailShieldSignal]

    var title: String {
        if signals.contains(where: {
            [.paymentChange, .giftCardRequest, .payrollChange].contains($0.kind)
        }) {
            return severity == .critical
                ? "Highly suspicious: possible payment diversion"
                : "Warning: unusual financial request"
        }
        if signals.contains(where: { $0.kind == .credentialRequest }) {
            return severity == .critical
                ? "Highly suspicious: possible credential theft"
                : "Warning: unusual credential request"
        }
        if signals.contains(where: { $0.kind == .sensitiveDataRequest }) {
            return severity == .critical
                ? "Highly suspicious: possible data theft"
                : "Warning: unusual request for sensitive data"
        }
        if signals.contains(where: {
            [.deceptiveLink, .riskyLink, .externalCredentialLink].contains($0.kind)
        }) {
            return severity == .critical
                ? "Highly suspicious: deceptive link"
                : "Warning: suspicious link"
        }
        if signals.contains(where: {
            [.dangerousAttachment, .suspiciousAttachment].contains($0.kind)
        }) {
            return severity == .critical
                ? "Highly suspicious: dangerous attachment"
                : "Warning: suspicious attachment"
        }
        return severity == .critical
            ? "Highly suspicious: possible impersonation"
            : "Warning: possible sender impersonation"
    }

    var recommendation: String {
        "Do not reply, click links, or send money until you verify the request using a phone number you already know — not one provided in this email."
    }
}
