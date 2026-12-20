// SPDX-License-Identifier: MIT

import Foundation
import SwiftSoup

extension MailShieldAnalyzer {
    static func inspectLinks(
        in message: MailMessage,
        intent: Intent,
        senderDomain: String,
        establishedDomains: Set<String>
    ) -> LinkAssessment {
        var assessment = LinkAssessment()
        let trustedDomains = establishedDomains.union([senderDomain])

        for target in linkTargets(in: message).prefix(24) {
            guard let components = URLComponents(string: target.rawURL),
                  let scheme = components.scheme?.lowercased(),
                  ["http", "https"].contains(scheme),
                  let host = components.host?.lowercased(),
                  !host.isEmpty
            else { continue }

            let isIPAddress = MailShieldDomain.isIPAddress(host)
            let destinationDomain = isIPAddress
                ? nil
                : MailShieldDomain.registrableDomain(host)

            if assessment.riskyURLDetail == nil {
                if components.user != nil {
                    assessment.riskyURLDetail = "A link uses an @-style username trick that can hide its real destination."
                } else if isIPAddress {
                    assessment.riskyURLDetail = "A link goes directly to the numeric address \(host) instead of a normal website name."
                } else if let destinationDomain, shortenedLinkDomains.contains(destinationDomain) {
                    assessment.riskyURLDetail = "A shortened link hides the final website destination."
                } else if let destinationDomain, MailShieldDomain.isPunycode(destinationDomain) {
                    assessment.riskyURLDetail = "\(destinationDomain) uses encoded characters that can conceal a lookalike website."
                } else if scheme == "http", intent.credentialRequest {
                    assessment.riskyURLDetail = "A sign-in link uses unencrypted HTTP."
                }
            }

            if assessment.deceptiveDisplayDetail == nil,
               intent.isRiskyAction,
               let displayedURL = target.displayedURL,
               let displayedDomain = MailShieldDomain.registrableDomain(fromURL: displayedURL),
               let destinationDomain,
               displayedDomain != destinationDomain
            {
                assessment.deceptiveDisplayDetail =
                    "The visible link says \(displayedDomain), but it actually opens \(destinationDomain)."
            }

            if assessment.lookalikeDestinationDetail == nil,
               let destinationDomain,
               let established = closestLookalike(
                   to: destinationDomain,
                   among: trustedDomains.subtracting([destinationDomain])
               )
            {
                assessment.lookalikeDestinationDetail =
                    "A link opens \(destinationDomain), which resembles the established domain \(established)."
            }

            if assessment.externalCredentialDomain == nil,
               intent.credentialRequest,
               let destinationDomain,
               !trustedDomains.contains(destinationDomain),
               !trustedIdentityDomains.contains(destinationDomain)
            {
                assessment.externalCredentialDomain = destinationDomain
            }
        }

        return assessment
    }

    private static func linkTargets(in message: MailMessage) -> [LinkTarget] {
        var targets: [LinkTarget] = []
        var seen = Set<String>()

        if let document = try? SwiftSoup.parseBodyFragment(
            String(message.bodyHTML.prefix(16_384))
        ), let anchors = try? document.select("a[href]").array() {
            for anchor in anchors.prefix(24) {
                guard let href = try? anchor.attr("href")
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !href.isEmpty,
                    seen.insert(href).inserted
                else { continue }
                let visibleText = (try? anchor.text()) ?? ""
                targets.append(LinkTarget(
                    rawURL: href,
                    displayedURL: firstURL(in: visibleText)
                ))
            }
        }

        let text = message.subject + "\n" + (message.bodyText ?? "")
        for url in urls(in: String(text.prefix(8_192))) where seen.insert(url).inserted {
            targets.append(LinkTarget(rawURL: url, displayedURL: nil))
        }
        return targets
    }

    private static func urls(in text: String) -> [String] {
        guard let expression = urlExpression else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: text) else { return nil }
            return String(text[swiftRange])
                .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}"))
        }
    }

    private static func firstURL(in text: String) -> String? {
        urls(in: text).first
    }

    static func inspectAttachments(
        _ attachments: [MessageAttachment],
        intent: Intent
    ) -> AttachmentAssessment {
        var assessment = AttachmentAssessment()

        for attachment in attachments where !attachment.inline {
            let filename = attachment.filename.lowercased()
            let components = filename.split(separator: ".").map(String.init)
            let suffix = components.last ?? ""
            let priorSuffix = components.dropLast().last

            if dangerousAttachmentExtensions.contains(suffix) {
                assessment.dangerousDetail =
                    "\(attachment.filename) is an active-content file type that can run code."
                break
            }
            if let priorSuffix,
               documentLikeExtensions.contains(priorSuffix),
               activeOrWebAttachmentExtensions.contains(suffix)
            {
                assessment.dangerousDetail =
                    "\(attachment.filename) uses a misleading double extension that disguises its real file type."
                break
            }
            if macroAttachmentExtensions.contains(suffix) {
                assessment.dangerousDetail =
                    "\(attachment.filename) can contain executable Office macros."
                break
            }
            if assessment.suspiciousDetail == nil,
               webOrArchiveAttachmentExtensions.contains(suffix),
               intent.attachmentLure || intent.isRiskyAction || intent.hasPressureContext
            {
                assessment.suspiciousDetail =
                    "\(attachment.filename) is an unexpected web page or archive paired with a sensitive request."
            }
        }

        return assessment
    }

    static func claimedBrandMismatch(
        senderName: String?,
        senderDomain: String
    ) -> (name: String, expectedDomains: Set<String>)? {
        guard let senderName else { return nil }
        for brand in protectedBrands where senderName.contains(brand.phrase) {
            if !brand.expectedDomains.contains(senderDomain) {
                return (brand.name, brand.expectedDomains)
            }
        }
        return nil
    }

    static func tokenize(_ text: String) -> [String] {
        text
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .split(separator: " ")
            .map { String($0) }
    }

    static func isNegated(index: Int, tokens: [String]) -> Bool {
        let lowerBound = max(tokens.startIndex, index - 2)
        return tokens[lowerBound..<index].contains { negations.contains($0) }
    }

    static func containsNonNegatedToken(
        in tokens: [String],
        matching candidates: Set<String>
    ) -> Bool {
        tokens.indices.contains {
            candidates.contains(tokens[$0]) && !isNegated(index: $0, tokens: tokens)
        }
    }

    static func closestLookalike(
        to candidate: String,
        among established: Set<String>
    ) -> String? {
        let scored: [(domain: String, distance: Int)] = established
            .filter { $0 != candidate && min($0.count, candidate.count) >= 6 }
            .compactMap { establishedDomain in
                guard let distance = domainSimilarity(
                    candidate,
                    establishedDomain
                ) else { return nil }
                return (domain: establishedDomain, distance: distance)
            }
        return scored
            .sorted {
                if $0.distance == $1.distance { return $0.domain < $1.domain }
                return $0.distance < $1.distance
            }
            .first?
            .domain
    }

    private static func domainSimilarity(
        _ candidate: String,
        _ established: String
    ) -> Int? {
        let literalDistance = MailShieldDomain.damerauLevenshteinDistance(
            candidate,
            established
        )
        let visualDistance = MailShieldDomain.damerauLevenshteinDistance(
            visualSkeleton(candidate),
            visualSkeleton(established)
        )
        if min(literalDistance, visualDistance) <= 1 {
            return min(literalDistance, visualDistance)
        }

        guard let candidateLabel = MailShieldDomain.identityLabel(candidate),
              let establishedLabel = MailShieldDomain.identityLabel(established)
        else { return nil }

        if candidateLabel == establishedLabel {
            return 0
        }

        let candidateLabelDistance = MailShieldDomain.damerauLevenshteinDistance(
            visualSkeleton(candidateLabel),
            visualSkeleton(establishedLabel)
        )
        if candidateLabelDistance <= 1 {
            return candidateLabelDistance
        }

        if candidateLabel.contains(establishedLabel),
           comboSquatQualifiers.contains(where: candidateLabel.contains)
        {
            return 1
        }
        return nil
    }

    private static func visualSkeleton(_ domain: String) -> String {
        domain
            .replacingOccurrences(of: "rn", with: "m")
            .replacingOccurrences(of: "vv", with: "w")
            .replacingOccurrences(of: "0", with: "o")
            .replacingOccurrences(of: "1", with: "l")
    }

    static func domainAgeDays(
        registrationDate: Date,
        messageTimestamp: Int64
    ) -> Int? {
        let receivedAt = Date(timeIntervalSince1970: TimeInterval(messageTimestamp))
        let interval = receivedAt.timeIntervalSince(registrationDate)
        guard interval >= -86_400 else { return nil }
        return max(0, Int(interval / 86_400))
    }

    static func domainAgeDetail(domain: String, ageDays: Int) -> String {
        switch ageDays {
        case 0:
            "\(domain) was registered the same day this message arrived."
        case 1:
            "\(domain) was registered only one day before this message arrived."
        default:
            "\(domain) was only \(ageDays) days old when this message arrived."
        }
    }

    static func normalizedEmail(_ email: String?) -> String? {
        email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizeName(_ name: String?) -> String? {
        guard let name else { return nil }
        let normalized = name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return normalized.isEmpty ? nil : normalized
    }

    static let paymentTerms: Set<String> = [
        "ach", "account", "bank", "banking", "beneficiary", "check", "deposit",
        "electronic", "iban", "payment", "payments", "remit",
        "remittance", "routing", "swift", "transfer", "transfers", "wire",
    ]
    static let changeTerms: Set<String> = [
        "alternate", "change", "changed", "changing", "different", "future",
        "instead", "new", "now", "prioritize", "prioritized", "prioritizing",
        "replace", "replaced", "revised", "switch", "switched", "update", "updated",
    ]
    static let paymentDirectives: Set<String> = [
        "direct", "pay", "redirect", "remit", "send", "transfer", "use",
    ]
}
