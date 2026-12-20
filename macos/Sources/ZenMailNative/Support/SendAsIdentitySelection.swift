// SPDX-License-Identifier: MIT
//
// This file provides shared Send As Identity Selection helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

/// Deterministic identity selection shared by compose and reply. A reply uses
/// the alias that received the message when known; new mail falls back to the
/// account's primary identity.
enum SendAsIdentitySelection {
    /// Gmail Send-As rows are account scoped. The OAuth account address is
    /// independently authenticated and remains a valid primary sender even
    /// while the Send-As cache is still warming.
    static func authenticatedIdentities(
        gmailIdentities: [SendAsIdentity],
        accountEmail: String?
    ) -> [SendAsIdentity] {
        var result: [SendAsIdentity] = []
        var seen = Set<String>()

        if let accountEmail = normalized(accountEmail),
           !gmailIdentities.contains(where: {
               normalized($0.email) == accountEmail
           }) {
            result.append(SendAsIdentity(
                email: accountEmail,
                displayName: nil,
                signatureHTML: "",
                isPrimary: true
            ))
            seen.insert(accountEmail)
        }

        for identity in gmailIdentities {
            guard let email = normalized(identity.email),
                  seen.insert(email).inserted else { continue }
            result.append(identity)
        }
        return result
    }

    /// A view-owned or restored selection is untrusted until it resolves to
    /// the current account's authenticated identity list.
    static func canonicalSelection(
        _ selection: SendAsIdentity?,
        in authenticatedIdentities: [SendAsIdentity]
    ) -> SendAsIdentity? {
        guard let selectedEmail = normalized(selection?.email) else { return nil }
        return authenticatedIdentities.first {
            normalized($0.email) == selectedEmail
        }
    }

    static func defaultIdentity(
        in identities: [SendAsIdentity],
        addressedRecipients: [String] = []
    ) -> SendAsIdentity? {
        for recipient in addressedRecipients {
            if let match = identities.first(where: {
                $0.email.caseInsensitiveCompare(recipient) == .orderedSame
            }) {
                return match
            }
        }
        return identities.first(where: \.isPrimary) ?? identities.first
    }

    private static func normalized(_ email: String?) -> String? {
        guard let email else { return nil }
        let value = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty ? nil : value
    }
}
