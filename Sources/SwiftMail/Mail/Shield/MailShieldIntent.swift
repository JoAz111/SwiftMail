// SPDX-License-Identifier: MIT

import Foundation
import SwiftSoup

extension MailShieldAnalyzer {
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

    static func detectIntent(in text: String) -> Intent {
        let lowercased = text.lowercased()
        let paymentSegments = lowercased.components(separatedBy: paymentIntentBoundaries)
        let hasExplicitPaymentPhrase = paymentSegments.contains { segment in
            !paymentSafetyPhrases.contains(where: segment.contains)
                && paymentChangePhrases.contains(where: segment.contains)
        }
        let paymentChange = hasExplicitPaymentPhrase
            || paymentSegments.contains(where: segmentHasPaymentChange)

        let (credentialSecretRequest, credentialPortalRequest) = credentialRequests(in: lowercased)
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
                && containsNonNegatedToken(in: segmentTokens, matching: sensitiveDataDirectives)
        }

        return Intent(
            paymentChange: paymentChange, credentialRequest: credentialRequest,
            credentialSecretRequest: credentialSecretRequest, giftCardRequest: giftCardRequest,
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

    private static func credentialRequests(in lowercased: String) -> (secret: Bool, portal: Bool) {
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
                && containsNonNegatedToken(in: segmentTokens, matching: credentialSecretDirectives)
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
        return (credentialSecretRequest, credentialPortalRequest)
    }
}
