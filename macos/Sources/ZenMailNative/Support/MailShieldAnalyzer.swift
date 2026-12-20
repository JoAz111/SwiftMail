// SPDX-License-Identifier: MIT
//
// This file provides shared Mail Shield Analyzer helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation
import SwiftSoup

/// Produces deterministic, explainable phishing-risk signals for a bounded thread projection.
///
/// Mail Shield is advisory: it scores sender identity, links, attachments, pressure language, and
/// sensitive requests, then returns evidence that the UI can explain. It does not open links,
/// contact external reputation services, or replace the HTML sanitizer.
enum MailShieldAnalyzer {
    private struct Intent: Equatable {
        let paymentChange: Bool
        let credentialRequest: Bool
        let credentialSecretRequest: Bool
        let giftCardRequest: Bool
        let payrollChange: Bool
        let sensitiveDataRequest: Bool
        let genericTask: Bool
        let urgency: Bool
        let secrecy: Bool
        let processBypass: Bool
        let attachmentLure: Bool

        var isRiskyAction: Bool {
            paymentChange
                || credentialRequest
                || giftCardRequest
                || payrollChange
                || sensitiveDataRequest
        }

        var hasPressureContext: Bool {
            urgency || secrecy || processBypass
        }
    }

    private struct ScoredEvidence {
        let signal: MailShieldSignal
        let points: Int
    }

    private struct Candidate {
        let timestamp: Int64
        let verdict: MailShieldVerdict
    }

    private struct LinkAssessment {
        var deceptiveDisplayDetail: String?
        var riskyURLDetail: String?
        var lookalikeDestinationDetail: String?
        var externalCredentialDomain: String?

        var hasEvidence: Bool {
            deceptiveDisplayDetail != nil
                || riskyURLDetail != nil
                || lookalikeDestinationDetail != nil
                || externalCredentialDomain != nil
        }
    }

    private struct AttachmentAssessment {
        var dangerousDetail: String?
        var suspiciousDetail: String?

        var hasEvidence: Bool {
            dangerousDetail != nil || suspiciousDetail != nil
        }
    }

    private struct LinkTarget {
        let rawURL: String
        let displayedURL: String?
    }

    static func analyze(
        messages: [MailMessage],
        accountEmail: String?,
        registrationDates: [String: Date] = [:],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:]
    ) -> MailShieldVerdict? {
        let account = normalizedEmail(accountEmail)
        let ordered = messages.sorted {
            if $0.timestamp == $1.timestamp { return $0.id < $1.id }
            return $0.timestamp < $1.timestamp
        }

        // A recipient the user has already written to is useful thread-local
        // identity evidence even when the other party's earlier message is no
        // longer present in the bounded reading-pane projection.
        var knownDomains = Set(
            ordered
                .filter { normalizedEmail($0.senderEmail) == account }
                .flatMap(\.recipients)
                .compactMap { MailShieldDomain.registrableDomain(fromEmail: $0.email) }
        )
        var domainsBySenderName: [String: Set<String>] = [:]
        var best: Candidate?

        for message in ordered {
            guard normalizedEmail(message.senderEmail) != account,
                  let senderDomain = MailShieldDomain.registrableDomain(fromEmail: message.senderEmail)
            else { continue }

            let senderIsEstablished = knownDomains.contains(senderDomain)
            let text = analysisText(for: message)
            let intent = detectIntent(in: text)
            let comparisonDomains = knownDomains.subtracting([senderDomain])
            let lookalike = closestLookalike(to: senderDomain, among: comparisonDomains)
            let normalizedName = normalizeName(message.senderName)
            let priorNameDomains = normalizedName.flatMap { domainsBySenderName[$0] } ?? []
            let knownNameChangedDomain = !priorNameDomains.isEmpty
                && !priorNameDomains.contains(senderDomain)
            let threadIdentityChanged = !comparisonDomains.isEmpty
                && !knownDomains.contains(senderDomain)
            let ageDays = registrationDates[senderDomain].flatMap {
                domainAgeDays(registrationDate: $0, messageTimestamp: message.timestamp)
            }
            let links = inspectLinks(
                in: message,
                intent: intent,
                senderDomain: senderDomain,
                establishedDomains: knownDomains
            )
            let attachments = inspectAttachments(
                attachmentsByMessageID[message.id] ?? [],
                intent: intent
            )
            let claimedBrand = claimedBrandMismatch(
                senderName: normalizedName,
                senderDomain: senderDomain
            )

            var evidenceByKind: [MailShieldSignalKind: ScoredEvidence] = [:]
            func record(_ kind: MailShieldSignalKind, _ detail: String, points: Int) {
                let evidence = ScoredEvidence(
                    signal: MailShieldSignal(kind: kind, detail: detail),
                    points: points
                )
                if let current = evidenceByKind[kind], current.points >= points { return }
                evidenceByKind[kind] = evidence
            }

            if intent.paymentChange {
                record(
                    .paymentChange,
                    "This message asks you to use new or changed payment instructions.",
                    points: 4
                )
            }
            if intent.credentialRequest {
                record(
                    .credentialRequest,
                    intent.credentialSecretRequest
                        ? "This message asks you to provide a password, sign-in code, or other credential."
                        : "This message asks you to sign in or verify an account through an email link.",
                    points: intent.credentialSecretRequest ? 4 : 2
                )
            }
            if intent.giftCardRequest {
                record(
                    .giftCardRequest,
                    "This message asks you to buy gift cards or send their redemption codes.",
                    points: 4
                )
            }
            if intent.payrollChange {
                record(
                    .payrollChange,
                    "This message asks to change payroll or direct-deposit information.",
                    points: 4
                )
            }
            if intent.sensitiveDataRequest {
                record(
                    .sensitiveDataRequest,
                    "This message asks you to send sensitive employee, tax, or identity data.",
                    // Legal, HR, and contractor workflows routinely exchange
                    // identity documents. From an established correspondent,
                    // the request is context rather than a warning by itself;
                    // changed-identity evidence can still raise the verdict.
                    points: senderIsEstablished ? 2 : 4
                )
            }

            if let lookalike {
                record(
                    .lookalikeDomain,
                    "\(senderDomain) resembles \(lookalike), a domain already used in this conversation.",
                    points: 5
                )
            } else if knownNameChangedDomain {
                let established = priorNameDomains.sorted().first ?? "an established domain"
                record(
                    .threadIdentityChanged,
                    "This sender name previously used \(established), not \(senderDomain).",
                    points: 4
                )
            } else if intent.isRiskyAction && threadIdentityChanged {
                record(
                    .threadIdentityChanged,
                    "This sensitive request comes from a domain not previously used in this conversation.",
                    points: 1
                )
            }

            if MailShieldDomain.isPunycode(senderDomain) {
                record(
                    .punycodeDomain,
                    "\(senderDomain) uses an encoded internationalized domain that can conceal lookalike characters.",
                    points: 2
                )
            }
            if let claimedBrand, intent.isRiskyAction || links.hasEvidence {
                record(
                    .brandImpersonation,
                    "The sender claims to be \(claimedBrand.name), but \(senderDomain) is not one of its expected domains.",
                    points: 4
                )
            }

            let hasIdentityEvidence = lookalike != nil
                || knownNameChangedDomain
                || claimedBrand != nil
                || (intent.isRiskyAction && threadIdentityChanged)
            if let ageDays,
               ageDays <= 90,
               intent.isRiskyAction || hasIdentityEvidence || links.hasEvidence
            {
                record(
                    .newlyRegisteredDomain,
                    domainAgeDetail(domain: senderDomain, ageDays: ageDays),
                    points: ageDays <= 30 ? 4 : 2
                )
            }

            if intent.genericTask, lookalike != nil || knownNameChangedDomain || claimedBrand != nil {
                record(
                    .genericTaskFromChangedIdentity,
                    "A familiar person or organization appears to be starting an unusual task from a changed identity.",
                    points: 1
                )
            }
            if intent.urgency, intent.isRiskyAction || intent.genericTask || attachments.hasEvidence {
                record(
                    .urgencyPressure,
                    "The sender pressures you to act unusually quickly.",
                    points: 1
                )
            }
            if intent.secrecy, intent.isRiskyAction || intent.genericTask {
                record(
                    .secrecyRequest,
                    "The sender asks you to keep the request secret or avoid normal verification.",
                    points: 2
                )
            }
            if intent.processBypass, intent.isRiskyAction || intent.genericTask {
                record(
                    .processBypass,
                    "The message asks you to bypass an approval or normal business process.",
                    points: 2
                )
            }

            if let detail = links.deceptiveDisplayDetail {
                record(.deceptiveLink, detail, points: 5)
            }
            if let detail = links.lookalikeDestinationDetail {
                record(.deceptiveLink, detail, points: 5)
            }
            if let detail = links.riskyURLDetail {
                record(.riskyLink, detail, points: 3)
            }
            if let domain = links.externalCredentialDomain {
                record(
                    .externalCredentialLink,
                    "The sign-in request leads to \(domain), which is unrelated to the sender or established conversation domains.",
                    points: 2
                )
            }
            if let detail = attachments.dangerousDetail {
                record(.dangerousAttachment, detail, points: 5)
            }
            if let detail = attachments.suspiciousDetail {
                record(.suspiciousAttachment, detail, points: 4)
            }

            let evidence = evidenceByKind.values.sorted {
                if $0.points == $1.points {
                    return $0.signal.kind.rawValue < $1.signal.kind.rawValue
                }
                return $0.points > $1.points
            }
            let score = evidence.reduce(0) { $0 + $1.points }
            let hasStrongEvidence = evidence.contains { $0.points >= 4 }
            let meetsWarningConfidence = hasStrongEvidence || score >= 5
            let hasSuspiciousBehavior = intent.isRiskyAction
                || intent.genericTask
                || intent.hasPressureContext
                || links.hasEvidence
                || attachments.hasEvidence
            let severity: MailShieldSeverity?
            if hasSuspiciousBehavior, meetsWarningConfidence, score >= 8 {
                severity = .critical
            } else if hasSuspiciousBehavior, meetsWarningConfidence, score >= 4 {
                severity = .high
            } else {
                severity = nil
            }

            if let severity {
                let verdict = MailShieldVerdict(
                    messageID: message.id,
                    senderDomain: senderDomain,
                    severity: severity,
                    signals: evidence.map(\.signal)
                )
                let candidate = Candidate(timestamp: message.timestamp, verdict: verdict)
                if let current = best {
                    if severity > current.verdict.severity
                        || (severity == current.verdict.severity
                            && message.timestamp >= current.timestamp)
                    {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }

            knownDomains.insert(senderDomain)
            if let normalizedName {
                domainsBySenderName[normalizedName, default: []].insert(senderDomain)
            }
        }

        return best?.verdict
    }

    /// RDAP is deliberately gated behind sensitive requests. Ordinary mail
    /// never emits a registration lookup merely because its sender is new.
    static func registrationLookupDomains(
        messages: [MailMessage],
        accountEmail: String?
    ) -> [String] {
        let account = normalizedEmail(accountEmail)
        var seen = Set<String>()
        return messages
            .sorted { $0.timestamp > $1.timestamp }
            .compactMap { message -> String? in
                guard normalizedEmail(message.senderEmail) != account else { return nil }
                let text = analysisText(for: message)
                guard detectIntent(in: text).isRiskyAction,
                      let domain = MailShieldDomain.registrableDomain(fromEmail: message.senderEmail),
                      seen.insert(domain).inserted
                else { return nil }
                return domain
            }
            .prefix(4)
            .map { $0 }
    }

    private static func detectIntent(in text: String) -> Intent {
        let lowercased = text.lowercased()
        let paymentSegments = lowercased.components(separatedBy: paymentIntentBoundaries)
        let hasExplicitPaymentPhrase = paymentSegments.contains { segment in
            !paymentSafetyPhrases.contains(where: segment.contains)
                && paymentChangePhrases.contains(where: segment.contains)
        }
        let paymentChange = hasExplicitPaymentPhrase
            || paymentSegments.contains(where: segmentHasPaymentChange)

        let credentialActionSegments = lowercased
            .components(separatedBy: credentialAdviceBoundaries)
            .filter { segment in
                !credentialSafetyPhrases.contains(where: segment.contains)
            }
        let credentialSecretRequest = credentialActionSegments.contains { segment in
            let segmentTokens = tokenize(segment)
            let hasSecretTerm = segmentTokens.contains(where: credentialSecretTerms.contains)
                || credentialSecretPhrases.contains(where: segment.contains)
            return hasSecretTerm
                && containsNonNegatedToken(
                    in: segmentTokens,
                    matching: credentialSecretDirectives
                )
        }
        let credentialPortalRequest = credentialActionSegments.contains { segment in
            let segmentTokens = tokenize(segment)
            let hasCredentialTerm = segmentTokens.contains(where: credentialTerms.contains)
            let hasCredentialDirective = containsNonNegatedToken(
                in: segmentTokens,
                matching: credentialDirectives
            )
            let hasLinkCue = segment.contains("http://")
                || segment.contains("https://")
                || segmentTokens.contains("link")
                || segmentTokens.contains("click")
                || segmentTokens.contains("button")
                || segmentTokens.contains("portal")
                || attachmentLurePhrases.contains(where: segment.contains)
            return hasCredentialTerm && hasCredentialDirective && hasLinkCue
        }
        let credentialRequest = credentialSecretRequest || credentialPortalRequest

        let requestSegments = lowercased.components(separatedBy: requestIntentBoundaries)
        let giftCardRequest = requestSegments.contains { segment in
            let segmentTokens = tokenize(segment)
            let hasGiftCard = segment.contains("gift card")
                || segment.contains("giftcard")
                || segment.contains("prepaid card")
            return hasGiftCard
                && containsNonNegatedToken(in: segmentTokens, matching: giftCardDirectives)
        }

        let payrollChange = requestSegments.contains { segment in
            let segmentTokens = tokenize(segment)
            return payrollPhrases.contains(where: segment.contains)
                && containsNonNegatedToken(in: segmentTokens, matching: changeTerms)
                && containsNonNegatedToken(in: segmentTokens, matching: payrollDirectives)
        }

        let sensitiveDataRequest = requestSegments.contains { segment in
            let segmentTokens = tokenize(segment)
            return sensitiveDataPhrases.contains(where: segment.contains)
                && containsNonNegatedToken(
                    in: segmentTokens,
                    matching: sensitiveDataDirectives
                )
        }

        return Intent(
            paymentChange: paymentChange,
            credentialRequest: credentialRequest,
            credentialSecretRequest: credentialSecretRequest,
            giftCardRequest: giftCardRequest,
            payrollChange: payrollChange,
            sensitiveDataRequest: sensitiveDataRequest,
            genericTask: genericTaskPhrases.contains(where: lowercased.contains),
            urgency: urgencyPhrases.contains(where: lowercased.contains),
            secrecy: secrecyPhrases.contains(where: lowercased.contains),
            processBypass: processBypassPhrases.contains(where: lowercased.contains),
            attachmentLure: attachmentLurePhrases.contains(where: lowercased.contains)
        )
    }

    private static func segmentHasPaymentChange(_ segment: String) -> Bool {
        let tokens = tokenize(segment)
        let paymentIndices = tokens.indices.filter { paymentTerms.contains(tokens[$0]) }
        let changeIndices = tokens.indices.filter {
            changeTerms.contains(tokens[$0]) && !isNegated(index: $0, tokens: tokens)
        }
        let directiveIndices = tokens.indices.filter { paymentDirectives.contains(tokens[$0]) }
        return changeIndices.contains { changeIndex in
            paymentIndices.contains { paymentIndex in
                abs(changeIndex - paymentIndex) <= 8
                    && directiveIndices.contains {
                        abs(changeIndex - $0) <= 8 || abs(paymentIndex - $0) <= 8
                    }
            }
        }
    }

    /// Security requests are normally introduced near the top of a message.
    /// Bounding the projection prevents newsletters or quoted histories from
    /// turning a deterministic open-time check into body-sized work.
    static func analysisText(for message: MailMessage) -> String {
        let body: String
        if let bodyText = message.bodyText {
            body = bodyText
        } else if let parsed = try? SwiftSoup.parseBodyFragment(
            String(message.bodyHTML.prefix(8_192))
        ).text() {
            body = parsed
        } else {
            body = message.bodyHTML
        }
        return message.subject + "\n" + String(unquotedPrefix(of: body).prefix(4_096))
    }

    private static func unquotedPrefix(of text: String) -> Substring {
        guard let expression = quotedHistoryExpression else { return text[...] }
        let bounded = String(text.prefix(8_192))
        let range = NSRange(bounded.startIndex..<bounded.endIndex, in: bounded)
        guard let match = expression.firstMatch(in: bounded, range: range),
              let swiftRange = Range(match.range, in: bounded)
        else { return text[...] }
        let offset = bounded.distance(from: bounded.startIndex, to: swiftRange.lowerBound)
        return text[..<text.index(text.startIndex, offsetBy: offset)]
    }

    private static func inspectLinks(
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

    private static func inspectAttachments(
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

    private static func claimedBrandMismatch(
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

    private static func tokenize(_ text: String) -> [String] {
        text
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .split(separator: " ")
            .map { String($0) }
    }

    private static func isNegated(index: Int, tokens: [String]) -> Bool {
        let lowerBound = max(tokens.startIndex, index - 2)
        return tokens[lowerBound..<index].contains { negations.contains($0) }
    }

    private static func containsNonNegatedToken(
        in tokens: [String],
        matching candidates: Set<String>
    ) -> Bool {
        tokens.indices.contains {
            candidates.contains(tokens[$0]) && !isNegated(index: $0, tokens: tokens)
        }
    }

    private static func closestLookalike(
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

    private static func domainAgeDays(
        registrationDate: Date,
        messageTimestamp: Int64
    ) -> Int? {
        let receivedAt = Date(timeIntervalSince1970: TimeInterval(messageTimestamp))
        let interval = receivedAt.timeIntervalSince(registrationDate)
        guard interval >= -86_400 else { return nil }
        return max(0, Int(interval / 86_400))
    }

    private static func domainAgeDetail(domain: String, ageDays: Int) -> String {
        switch ageDays {
        case 0:
            "\(domain) was registered the same day this message arrived."
        case 1:
            "\(domain) was registered only one day before this message arrived."
        default:
            "\(domain) was only \(ageDays) days old when this message arrived."
        }
    }

    private static func normalizedEmail(_ email: String?) -> String? {
        email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizeName(_ name: String?) -> String? {
        guard let name else { return nil }
        let normalized = name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return normalized.isEmpty ? nil : normalized
    }

    private static let paymentTerms: Set<String> = [
        "ach", "account", "bank", "banking", "beneficiary", "check", "deposit",
        "electronic", "iban", "payment", "payments", "remit",
        "remittance", "routing", "swift", "transfer", "transfers", "wire",
    ]
    private static let changeTerms: Set<String> = [
        "alternate", "change", "changed", "changing", "different", "future",
        "instead", "new", "now", "prioritize", "prioritized", "prioritizing",
        "replace", "replaced", "revised", "switch", "switched", "update", "updated",
    ]
    private static let paymentDirectives: Set<String> = [
        "direct", "pay", "redirect", "remit", "send", "transfer", "use",
    ]
    private static let paymentChangePhrases = [
        "bank account has changed",
        "change the beneficiary",
        "different bank account",
        "new bank account",
        "new banking details",
        "new payment instructions",
        "new routing number",
        "payment method has changed",
        "prioritizing electronic transfers",
        "revised remittance instructions",
        "redirect the payment",
        "send electronically instead",
        "updated banking details",
        "updated payment instructions",
        "wire instructions have changed",
    ]
    private static let paymentSafetyPhrases = [
        "are unchanged", "do not use", "don't use", "have not changed",
        "never ask", "remain unchanged",
    ]
    private static let credentialTerms: Set<String> = [
        "account", "credentials", "login", "mfa", "password", "signin",
        "verification", "verify",
    ]
    private static let credentialDirectives: Set<String> = [
        "authenticate", "confirm", "enter", "login", "provide", "reset", "signin",
        "unlock", "update", "validate", "verify",
    ]
    private static let credentialSecretTerms: Set<String> = [
        "code", "credentials", "mfa", "otp", "passcode", "password", "pin",
    ]
    private static let credentialSecretPhrases = [
        "one time code", "one-time code", "security code", "verification code",
    ]
    private static let credentialSafetyPhrases = [
        "do not provide", "do not send", "do not share", "don't provide",
        "don't send", "don't share", "never ask you to", "never provide",
        "never send", "never share", "will not ask you to", "won't ask you to",
    ]
    private static let credentialSecretDirectives: Set<String> = [
        "provide", "reply", "send", "share",
    ]
    private static let giftCardDirectives: Set<String> = [
        "buy", "email", "get", "pick", "purchase", "scratch", "send", "share",
    ]
    private static let payrollPhrases = [
        "direct deposit", "paycheck", "payroll", "salary payment",
    ]
    private static let payrollDirectives: Set<String> = [
        "change", "direct", "move", "redirect", "replace", "send", "switch", "update",
    ]
    private static let sensitiveDataPhrases = [
        "employee data", "employee records", "passport", "social security",
        "ssn", "tax forms", "tax records", "w 2", "w-2",
    ]
    private static let sensitiveDataDirectives: Set<String> = [
        "attach", "email", "export", "provide", "reply", "send", "share", "upload",
    ]
    private static let genericTaskPhrases = [
        "are you at your desk",
        "are you available",
        "can you handle something",
        "i need a quick favor",
        "i need you to handle something",
        "quick task for you",
        "take care of something for me",
    ]
    private static let urgencyPhrases = [
        "act now", "as soon as possible", "asap", "before close", "before end of day",
        "immediately", "right away", "time sensitive", "today", "urgent",
        "within the hour",
    ]
    private static let secrecyPhrases = [
        "between us", "do not call", "do not discuss", "don t tell", "don't tell",
        "keep confidential", "keep this private", "no need to check",
        "only communicate by email", "please be discreet",
    ]
    private static let processBypassPhrases = [
        "approve later", "bypass approval", "exception to the process",
        "ignore the policy", "skip approval", "skip the usual process",
        "without approval", "without the usual paperwork",
    ]
    private static let attachmentLurePhrases = [
        "enable content", "enable editing", "listen to the voicemail",
        "open the attached", "review the attached", "secure document",
        "view the document",
    ]
    private static let negations: Set<String> = ["never", "no", "not", "without"]
    private static let paymentIntentBoundaries = CharacterSet(charactersIn: ".!?;\n\r")
    private static let credentialAdviceBoundaries = CharacterSet(
        charactersIn: ".,:;!?\n\r"
    )
    private static let requestIntentBoundaries = CharacterSet(
        charactersIn: ".;!?\n\r"
    )
    private static let comboSquatQualifiers = [
        "account", "auth", "billing", "invoice", "login", "mail", "pay", "payment",
        "portal", "secure", "security", "support", "verify",
    ]
    private static let shortenedLinkDomains: Set<String> = [
        "bit.ly", "buff.ly", "cutt.ly", "is.gd", "ow.ly", "rebrand.ly", "t.co",
        "tiny.cc", "tinyurl.com",
    ]
    private static let trustedIdentityDomains: Set<String> = [
        "apple.com", "duosecurity.com", "google.com", "microsoftonline.com",
        "okta.com",
    ]
    private static let dangerousAttachmentExtensions: Set<String> = [
        "app", "bat", "cmd", "command", "com", "exe", "jar", "js", "jse", "lnk",
        "msi", "pkg", "ps1", "scr", "vbs", "vbe", "wsf",
    ]
    private static let macroAttachmentExtensions: Set<String> = [
        "docm", "pptm", "xlsm", "xltm",
    ]
    private static let webOrArchiveAttachmentExtensions: Set<String> = [
        "7z", "gz", "htm", "html", "img", "iso", "rar", "zip",
    ]
    private static let activeOrWebAttachmentExtensions = dangerousAttachmentExtensions
        .union(webOrArchiveAttachmentExtensions)
        .union(macroAttachmentExtensions)
    private static let documentLikeExtensions: Set<String> = [
        "csv", "doc", "docx", "jpg", "pdf", "png", "ppt", "pptx", "txt", "xls", "xlsx",
    ]
    private static let protectedBrands: [
        (phrase: String, name: String, expectedDomains: Set<String>)
    ] = [
        ("adobe", "Adobe", ["adobe.com"]),
        ("amazon", "Amazon", ["amazon.com"]),
        ("apple", "Apple", ["apple.com"]),
        ("bank of america", "Bank of America", ["bankofamerica.com"]),
        ("chase", "Chase", ["chase.com"]),
        ("docusign", "DocuSign", ["docusign.com", "docusign.net"]),
        ("dropbox", "Dropbox", ["dropbox.com"]),
        ("google", "Google", ["google.com"]),
        ("microsoft", "Microsoft", ["microsoft.com", "microsoftonline.com"]),
        ("okta", "Okta", ["okta.com"]),
        ("paypal", "PayPal", ["paypal.com"]),
        ("quickbooks", "QuickBooks", ["intuit.com", "quickbooks.com"]),
    ]
    private static let urlExpression = try? NSRegularExpression(
        pattern: #"https?://[^\s<>"']+"#,
        options: [.caseInsensitive]
    )
    private static let quotedHistoryExpression = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:from:\s|on\s.{0,160}\swrote:\s|-----original message-----)"#,
        options: [.caseInsensitive]
    )
}

enum MailShieldDomain {
    private static let commonMultiLabelSuffixes: Set<String> = [
        "ac.uk", "co.jp", "co.nz", "co.uk", "com.au", "com.br", "com.mx",
        "gov.uk", "net.au", "org.au", "org.uk",
    ]

    static func registrableDomain(fromEmail email: String?) -> String? {
        guard let email else { return nil }
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.lastIndex(of: "@") else { return nil }
        return registrableDomain(String(trimmed[trimmed.index(after: at)...]))
    }

    static func registrableDomain(fromURL value: String) -> String? {
        guard let host = URLComponents(string: value)?.host,
              !isIPAddress(host)
        else { return nil }
        return registrableDomain(host)
    }

    static func registrableDomain(_ rawDomain: String) -> String? {
        let cleaned = rawDomain
            .trimmingCharacters(in: CharacterSet(charactersIn: " <>\"'[]()"))
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !cleaned.isEmpty,
              cleaned.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "."
              })
        else { return nil }

        let labels = cleaned.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return nil }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if commonMultiLabelSuffixes.contains(lastTwo), labels.count >= 3 {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    static func identityLabel(_ domain: String) -> String? {
        guard let registrable = registrableDomain(domain) else { return nil }
        let labels = registrable.split(separator: ".")
        if labels.count >= 3,
           commonMultiLabelSuffixes.contains(labels.suffix(2).joined(separator: "."))
        {
            return labels.dropLast(2).last.map(String.init)
        }
        return labels.dropLast().last.map(String.init)
    }

    static func isPunycode(_ domain: String) -> Bool {
        domain.split(separator: ".").contains { $0.hasPrefix("xn--") }
    }

    static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        return octets.allSatisfy {
            guard let value = Int($0) else { return false }
            return (0...255).contains(value)
        }
    }

    static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var matrix = Array(
            repeating: Array(repeating: 0, count: right.count + 1),
            count: left.count + 1
        )
        for index in 0...left.count { matrix[index][0] = index }
        for index in 0...right.count { matrix[0][index] = index }

        for leftIndex in 1...left.count {
            for rightIndex in 1...right.count {
                let substitutionCost = left[leftIndex - 1] == right[rightIndex - 1] ? 0 : 1
                matrix[leftIndex][rightIndex] = min(
                    min(
                        matrix[leftIndex - 1][rightIndex] + 1,
                        matrix[leftIndex][rightIndex - 1] + 1
                    ),
                    matrix[leftIndex - 1][rightIndex - 1] + substitutionCost
                )
                if leftIndex > 1,
                   rightIndex > 1,
                   left[leftIndex - 1] == right[rightIndex - 2],
                   left[leftIndex - 2] == right[rightIndex - 1]
                {
                    matrix[leftIndex][rightIndex] = min(
                        matrix[leftIndex][rightIndex],
                        matrix[leftIndex - 2][rightIndex - 2] + 1
                    )
                }
            }
        }
        return matrix[left.count][right.count]
    }
}
