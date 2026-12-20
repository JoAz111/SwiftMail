// SPDX-License-Identifier: MIT
//
// Provides one deterministic person-versus-organization policy for sender
// presentation. Inbox categories never participate in identity decisions.

import Foundation

enum SenderIdentityHeuristics {
    static func isLikelyPerson(name: String, email: String) -> Bool {
        let addressParts = email
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let localPart = addressParts.first.map(String.init)
        let domain = addressParts.count == 2 ? String(addressParts[1]) : nil

        if let localPart, bulkSenderLocalParts.contains(where: localPart.contains) {
            return false
        }
        if let domain,
           publicationDomains.contains(domain)
            || domain.split(separator: ".").contains(where: publicationDomainLabels.contains)
        {
            return false
        }
        return !looksLikeOrganizationName(name, domain: domain)
            && looksLikePersonName(name)
    }

    static func isLikelyPersonName(_ name: String) -> Bool {
        !looksLikeOrganizationName(name) && looksLikePersonName(name)
    }

    static func looksLikeOrganizationName(_ name: String, domain: String? = nil) -> Bool {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return false }
        if words.count == 1 {
            return true
        }

        let lower = name.lowercased()
        for indicator in organizationIndicators {
            if lower.split(whereSeparator: \.isWhitespace).contains(where: {
                $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) == indicator
            }) {
                return true
            }
        }
        if words.first == "The", words.count >= 2 {
            return true
        }
        let letters = name.filter(\.isLetter)
        if !letters.isEmpty, letters.allSatisfy(\.isUppercase) {
            return true
        }
        guard let domain else { return false }
        let domainBase = domain.split(separator: ".").first.map(String.init)?.lowercased() ?? ""
        return domainBase.count >= 3 && lower.contains(domainBase)
    }

    static func looksLikePersonName(_ name: String) -> Bool {
        if let openParen = name.firstIndex(of: "(") {
            let suffix = name[openParen...]
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "()").union(.whitespacesAndNewlines)
                )
                .lowercased()
            if roleWords.contains(where: { suffix.contains($0) }) {
                return true
            }
        }

        let clean = name.split(separator: "(", maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? name
        let words = clean.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...4).contains(words.count) else { return false }
        return words.allSatisfy(isPersonNameWord)
    }

    private static func isPersonNameWord(_ word: String) -> Bool {
        if word.count <= 2, word.hasSuffix(".") {
            return true
        }
        let components = word.split(
            omittingEmptySubsequences: false,
            whereSeparator: { $0 == "-" || $0 == "'" }
        )
        guard !components.isEmpty,
              !components.contains(where: { $0.isEmpty }) else {
            return false
        }
        let minimumLength = components.count > 1 ? 1 : 2
        return components.allSatisfy { component in
            guard component.count >= minimumLength,
                  component.first?.isUppercase == true else {
                return false
            }
            return component.dropFirst().allSatisfy { character in
                character.isLowercase || character == "."
            }
        }
    }

    private static let organizationIndicators: Set<String> = [
        "team", "teams", "bot", "bots", "newsletter", "digest", "weekly", "daily",
        "support", "service", "services", "platform", "cloud", "inc", "llc", "ltd",
        "corp", "gmbh", "app", "hq", "notifications", "billing", "security", "system",
        "actions", "calendar", "analytics", "metrics", "airlines", "airways", "insurance",
        "bank", "financial",
    ]

    private static let roleWords: [String] = [
        "ceo", "cto", "cfo", "coo", "vp", "svp", "evp", "founder", "co-founder",
        "cofounder", "director", "manager", "lead", "head", "engineer", "designer", "pm",
    ]

    private static let publicationDomains: Set<String> = [
        "substack.com",
        "beehiiv.com",
        "buttondown.email",
    ]

    private static let publicationDomainLabels: Set<Substring> = [
        "newsletter",
        "newsletters",
    ]

    private static let bulkSenderLocalParts = [
        "no-reply",
        "noreply",
        "newsletter",
        "digest",
    ]
}
