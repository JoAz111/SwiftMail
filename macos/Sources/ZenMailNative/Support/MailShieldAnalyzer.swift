// SPDX-License-Identifier: MIT

import Foundation

/// Produces deterministic, explainable phishing-risk signals for a bounded thread projection.
///
/// Mail Shield is advisory: it scores sender identity, links, attachments, pressure language, and
/// sensitive requests, then returns evidence that the UI can explain. It does not open links,
/// contact external reputation services, or replace the HTML sanitizer.
enum MailShieldAnalyzer {
    struct Intent: Equatable {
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

        func outranks(_ other: Candidate?) -> Bool {
            guard let other else { return true }
            if verdict.severity != other.verdict.severity {
                return verdict.severity > other.verdict.severity
            }
            return timestamp >= other.timestamp
        }
    }

    struct LinkAssessment {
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

    struct AttachmentAssessment {
        var dangerousDetail: String?
        var suspiciousDetail: String?

        var hasEvidence: Bool {
            dangerousDetail != nil || suspiciousDetail != nil
        }
    }

    struct LinkTarget {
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

            let normalizedName = normalizeName(message.senderName)
            let priorNameDomains = normalizedName.flatMap { domainsBySenderName[$0] } ?? []
            let intent = detectIntent(in: analysisText(for: message))
            let links = inspectLinks(
                in: message, intent: intent, senderDomain: senderDomain, establishedDomains: knownDomains
            )
            let attachments = inspectAttachments(attachmentsByMessageID[message.id] ?? [], intent: intent)
            var assessment = Assessment(intent: intent, links: links, attachments: attachments)
            assessment.recordRequests(senderIsEstablished: knownDomains.contains(senderDomain))
            assessment.recordIdentity(
                senderDomain: senderDomain, knownDomains: knownDomains, priorNameDomains: priorNameDomains,
                senderName: normalizedName, ageDays: registrationDates[senderDomain].flatMap {
                    domainAgeDays(registrationDate: $0, messageTimestamp: message.timestamp)
                }
            )
            assessment.recordPressure()
            assessment.recordResources()
            if let verdict = assessment.verdict(for: message, senderDomain: senderDomain) {
                let candidate = Candidate(timestamp: message.timestamp, verdict: verdict)
                if candidate.outranks(best) { best = candidate }
            }
            knownDomains.insert(senderDomain)
            if let normalizedName {
                domainsBySenderName[normalizedName, default: []].insert(senderDomain)
            }
        }

        return best?.verdict
    }

    private struct Assessment {
        let intent: Intent
        let links: LinkAssessment
        let attachments: AttachmentAssessment
        var evidenceByKind: [MailShieldSignalKind: ScoredEvidence] = [:]

        mutating func record(_ kind: MailShieldSignalKind, _ detail: String, points: Int) {
            let evidence = ScoredEvidence(
                signal: MailShieldSignal(kind: kind, detail: detail),
                points: points
            )
            if let current = evidenceByKind[kind], current.points >= points { return }
            evidenceByKind[kind] = evidence
        }

        mutating func recordRequests(senderIsEstablished: Bool) {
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
        }

        mutating func recordIdentity(
            senderDomain: String, knownDomains: Set<String>, priorNameDomains: Set<String>,
            senderName: String?, ageDays: Int?
        ) {
            let comparisonDomains = knownDomains.subtracting([senderDomain])
            let lookalike = MailShieldAnalyzer.closestLookalike(to: senderDomain, among: comparisonDomains)
            let knownNameChangedDomain = !priorNameDomains.isEmpty && !priorNameDomains.contains(senderDomain)
            let threadIdentityChanged = !comparisonDomains.isEmpty && !knownDomains.contains(senderDomain)
            let claimedBrand = MailShieldAnalyzer.claimedBrandMismatch(senderName: senderName, senderDomain: senderDomain)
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
                    MailShieldAnalyzer.domainAgeDetail(domain: senderDomain, ageDays: ageDays),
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
        }

        mutating func recordPressure() {
            if intent.urgency, intent.isRiskyAction || intent.genericTask || attachments.hasEvidence {
                record(.urgencyPressure, "The sender pressures you to act unusually quickly.", points: 1)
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
        }

        mutating func recordResources() {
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
        }

        func verdict(for message: MailMessage, senderDomain: String) -> MailShieldVerdict? {
            let evidence = evidenceByKind.values.sorted {
                if $0.points == $1.points { return $0.signal.kind.rawValue < $1.signal.kind.rawValue }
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
            guard let severity else { return nil }
            return MailShieldVerdict(
                messageID: message.id, senderDomain: senderDomain, severity: severity,
                signals: evidence.map(\.signal)
            )
        }
    }
}
