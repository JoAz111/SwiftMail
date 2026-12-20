// SPDX-License-Identifier: MIT
//
// This file resolves company-domain favicons through memory, Core Data, and Google's favicon
// endpoint. It deliberately excludes personal senders and does not own UI image rendering.

import Foundation

actor DomainAvatarService {
    private let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 128
        cache.totalCostLimit = 2 * 1_024 * 1_024
        return cache
    }()

    private func remember(_ value: String, domain: String) {
        cache.setObject(value as NSString, forKey: domain as NSString, cost: value.utf8.count)
    }
    private let persistence: MailPersistenceController?

    init(persistence: MailPersistenceController? = nil, session _: URLSession = .shared) {
        self.persistence = persistence
    }

    func avatar(email: String, senderName: String?) async throws -> String {
        guard let candidate = Self.candidate(email: email, senderName: senderName) else {
            return ""
        }
        if let cached = cache.object(forKey: candidate.domain as NSString) {
            return cached as String
        }
        if let persistence, let persisted = try? persistence.domainAvatar(domain: candidate.domain) {
            switch persisted {
            case .image(let data):
                let uri = Self.avatarDataURI(data)
                remember(uri, domain: candidate.domain)
                return uri
            case .fallback:
                remember("", domain: candidate.domain)
                return ""
            case .missing:
                break
            }
        }

        // Never disclose a sender domain to a favicon service. Existing
        // local thumbnails remain usable until the user clears their cache.
        remember("", domain: candidate.domain)
        return ""
    }

    nonisolated static func candidate(email: String, senderName: String?) -> DomainAvatarCandidate? {
        guard let (localPart, rawDomain) = parseEmailParts(email) else {
            return nil
        }
        guard !personalEmailDomains.contains(rawDomain) else {
            return nil
        }
        guard shouldFetchFavicon(localPart: localPart, domain: rawDomain, senderName: senderName) else {
            return nil
        }
        return DomainAvatarCandidate(domain: rootDomain(rawDomain))
    }

    nonisolated static func avatarDataURI(_ data: Data) -> String {
        "data:image/png;base64,\(data.base64EncodedString())"
    }

    nonisolated static func hasMeaningfulFavicon(_ data: Data) -> Bool {
        data.count > 100
    }

    private nonisolated static func parseEmailParts(_ email: String) -> (String, String)? {
        let parts = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        return (String(parts[0]), String(parts[1]))
    }

    private nonisolated static func rootDomain(_ domain: String) -> String {
        let parts = domain.split(separator: ".").map(String.init)
        guard parts.count > 2 else { return domain }
        let secondLevel = parts[parts.count - 2]
        let keep = ["co", "com", "org", "net", "ac", "gov", "edu"].contains(secondLevel) ? 3 : 2
        guard parts.count > keep else { return domain }
        return parts.suffix(keep).joined(separator: ".")
    }

    private nonisolated static func shouldFetchFavicon(localPart: String, domain: String, senderName: String?) -> Bool {
        if automatedLocalParts.contains(localPart) {
            return true
        }

        guard let name = senderName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return true
        }
        if SenderIdentityHeuristics.isLikelyPerson(
            name: name,
            email: "\(localPart)@\(domain)"
        ), looksLikePersonEmail(localPart) {
            return false
        }
        return true
    }

    private nonisolated static func looksLikePersonEmail(_ localPart: String) -> Bool {
        if localPart.contains(".") || localPart.contains("_") || localPart.contains("-") {
            return true
        }
        if localPart.count > 2, localPart.last?.isASCII == true, localPart.last?.isNumber == true {
            return true
        }
        return localPart.count <= 12 && localPart.allSatisfy { $0.isASCII && $0.isLowercase }
    }

    private nonisolated static let personalEmailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "msn.com",
        "yahoo.com", "yahoo.co.uk", "yahoo.co.jp", "yahoo.fr", "icloud.com", "me.com",
        "mac.com", "aol.com", "protonmail.com", "proton.me", "protonmail.ch", "zoho.com",
        "zohomail.com", "mail.com", "email.com", "gmx.com", "gmx.net", "gmx.de",
        "fastmail.com", "fastmail.fm", "tutanota.com", "tutanota.de", "tuta.io",
        "yandex.com", "yandex.ru", "hey.com", "pm.me", "cock.li", "riseup.net",
        "mailbox.org", "disroot.org", "posteo.de",
    ]

    private nonisolated static let automatedLocalParts: Set<String> = [
        "noreply", "no-reply", "do-not-reply", "donotreply", "no_reply", "notifications",
        "notification", "notify", "alerts", "alert", "digest", "weekly", "daily",
        "billing", "invoices", "invoice", "receipts", "receipt", "orders", "order",
        "shipping", "tracking", "payments", "payment", "support", "help", "helpdesk",
        "service", "services", "customercare", "info", "hello", "hi", "hey", "team",
        "teams", "staff", "newsletter", "newsletters", "news", "marketing", "sales",
        "admin", "administrator", "webmaster", "postmaster", "contact", "feedback",
        "survey", "press", "security", "legal", "compliance", "privacy", "mailer",
        "email", "system", "ops", "devops", "ci", "automated", "automation", "auto",
        "bot", "invite", "invitation", "confirm", "verification", "welcome", "events",
        "event", "calendar", "account", "signup", "signin", "auth", "careers", "jobs",
        "hiring", "partner", "partners",
    ]

}

struct DomainAvatarCandidate: Equatable, Sendable {
    let domain: String
}
