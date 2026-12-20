// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Shield Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ZenMailNative

@Suite("ZenMail Shield")
struct MailShieldAnalyzerTests {
    @Test func surfsideLookalikeAndPaymentChangeAreCriticalWithoutAModel() throws {
        let messages = [
            message(
                id: "legitimate",
                senderName: "Wildcat Project Manager",
                senderEmail: "manager@wildcatcontractors.com",
                timestamp: 1_773_054_600,
                body: "The check is expected next week."
            ),
            message(
                id: "attacker",
                senderName: "Wildcat Project Manager",
                senderEmail: "manager@wiidcatcontractors.com",
                timestamp: 1_773_059_000,
                body: "We are prioritizing electronic transfers. Please send this payment by ACH instead."
            ),
        ]

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: messages,
            accountEmail: "finance@surfsidebeach.org"
        ))

        #expect(verdict.severity == .critical)
        #expect(verdict.messageID == "attacker")
        #expect(verdict.signals.map(\.kind).contains(.lookalikeDomain))
        #expect(verdict.signals.map(\.kind).contains(.paymentChange))
        #expect(verdict.title == "Highly suspicious: possible payment diversion")
    }

    @Test func registrationAgeIsMeasuredAtReceiptNotWhenTheMailboxIsOpened() throws {
        let receivedAt = date("2026-03-09T18:55:00Z")
        let registeredAt = date("2026-03-09T18:48:31Z")
        let suspicious = message(
            id: "single-message",
            senderName: "Surfside Beach",
            senderEmail: "finance@surfsidesbeach.org",
            timestamp: Int64(receivedAt.timeIntervalSince1970),
            body: "Please use the updated banking details for all future payments."
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [suspicious],
            accountEmail: "recipient@example.com",
            registrationDates: ["surfsidesbeach.org": registeredAt]
        ))

        #expect(verdict.severity == .critical)
        #expect(verdict.signals.contains {
            $0.kind == .newlyRegisteredDomain
                && $0.detail.contains("same day")
        })
    }

    @Test func ordinaryInvoiceAndNegatedBankChangeDoNotCreateAlertFatigue() {
        let invoice = message(
            id: "invoice",
            senderName: "Known Vendor",
            senderEmail: "billing@vendor.example",
            timestamp: 1_773_059_000,
            body: "Invoice attached. Payment is due net 30. We have not changed our banking details."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [invoice],
            accountEmail: "finance@example.com"
        ) == nil)
    }

    @Test func domainAgeAloneNeverClaimsAnOrdinaryMessageIsDangerous() {
        let ordinary = message(
            id: "hello",
            senderName: "New Business",
            senderEmail: "hello@new-business.example",
            timestamp: 1_773_059_000,
            body: "Thanks for meeting us yesterday."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [ordinary],
            accountEmail: "recipient@example.com",
            registrationDates: [
                "new-business.example": Date(timeIntervalSince1970: 1_773_058_000)
            ]
        ) == nil)
    }

    @Test func legitimateKnownSenderChangingPaymentStillRequiresVerification() throws {
        let outgoing = message(
            id: "outgoing",
            senderName: "Finance",
            senderEmail: "finance@example.com",
            timestamp: 1_773_050_000,
            body: "We will send the check Friday.",
            recipients: [MessageRecipient(name: "Vendor", email: "pay@vendor.example", kind: "to")]
        )
        let request = message(
            id: "request",
            senderName: "Vendor",
            senderEmail: "pay@vendor.example",
            timestamp: 1_773_059_000,
            body: "Please use our updated payment instructions for all future payments."
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [outgoing, request],
            accountEmail: "finance@example.com"
        ))

        #expect(verdict.severity == .high)
        #expect(verdict.signals.map(\.kind) == [.paymentChange])
    }

    @Test func genericTaskFromKnownNameAtChangedDomainIsHighRisk() throws {
        let established = message(
            id: "known",
            senderName: "Jordan Lee",
            senderEmail: "jordan@company.example",
            timestamp: 1_773_050_000,
            body: "Quarterly planning notes."
        )
        let impersonator = message(
            id: "impostor",
            senderName: "Jordan Lee",
            senderEmail: "jordan@cornpany.example",
            timestamp: 1_773_059_000,
            body: "Are you at your desk? I need a quick favor."
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [established, impersonator],
            accountEmail: "assistant@example.com"
        ))

        #expect(verdict.severity == .high)
        #expect(verdict.signals.map(\.kind).contains(.lookalikeDomain))
        #expect(verdict.signals.map(\.kind).contains(.genericTaskFromChangedIdentity))
    }

    @Test func registrableDomainHandlesCommonMultiLabelSuffixes() {
        #expect(MailShieldDomain.registrableDomain("mail.accounts.example.co.uk") == "example.co.uk")
        #expect(MailShieldDomain.registrableDomain(fromEmail: "A <user@alerts.example.com>") == "example.com")
    }

    @Test func oneCharacterSubstitutionAndTranspositionRemainCheapAndDeterministic() {
        #expect(MailShieldDomain.damerauLevenshteinDistance(
            "wiidcatcontractors.com",
            "wildcatcontractors.com"
        ) == 1)
        #expect(MailShieldDomain.damerauLevenshteinDistance("examlpe.com", "example.com") == 1)
        #expect(MailShieldDomain.damerauLevenshteinDistance("vendor.com", "different.com") > 1)
    }

    @Test func safetyAdviceDoesNotHideALaterCredentialRequest() throws {
        let suspicious = message(
            id: "mixed-advice",
            senderName: "Support",
            senderEmail: "support@outside.example",
            timestamp: 1_773_059_000,
            body: "Never share this code with anyone else; send the verification code to me."
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [suspicious],
            accountEmail: "recipient@example.com"
        ))

        #expect(verdict.signals.map(\.kind).contains(.credentialRequest))
    }

    @Test func verificationCodeDeliveryIsNotCredentialExfiltration() {
        let deliveries = [
            message(
                id: "account-code",
                senderName: "Account Service",
                senderEmail: "hello@notifications.example",
                timestamp: 1_773_059_000,
                body: "Please enter this code to verify your email and finish creating your account: 214040. This code expires after 15 minutes."
            ),
            message(
                id: "link-code",
                senderName: "Link",
                senderEmail: "notifications@link.com",
                timestamp: 1_773_059_001,
                body: "Your verification code is 459110. This code expires in 10 minutes. Never share this code with anyone."
            ),
        ]

        for delivery in deliveries {
            #expect(MailShieldAnalyzer.analyze(
                messages: [delivery],
                accountEmail: "recipient@example.com"
            ) == nil)
        }
    }

    @Test func newsReportingCredentialTheftDoesNotBecomeARequest() {
        let newsletter = message(
            id: "economist-newsletter",
            senderName: "The Economist",
            senderEmail: "noreply@e.economist.com",
            timestamp: 1_773_059_000,
            body: "Today’s top stories. A model escaped its testing environment and stole login credentials for an AI platform. The share of people affected by hunger fell this year."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [newsletter],
            accountEmail: "recipient@example.com"
        ) == nil)
    }

    @Test func ordinarySecurityAdvisoryDoesNotWarnAboutBrandedRedirects() {
        let advisory = MailMessage(
            id: "oracle-advisory",
            threadID: "thread-oracle",
            senderName: "Oracle Security",
            senderEmail: "replies@oracle-mail.com",
            subject: "Oracle Critical Patch Update for July 2026",
            timestamp: 1_773_059_000,
            bodyHTML: #"<p>The security update is available at <a href="https://oracle-mail.com/click/123">https://www.oracle.com/security-alerts/</a>.</p>"#,
            bodyText: "Oracle released its quarterly security update. Customers should plan and apply security patches."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [advisory],
            accountEmail: "recipient@example.com"
        ) == nil)
    }

    @Test func ordinaryAccountNewsQuotedHistoryAndLoginCodesStayQuiet() {
        let ordinaryMessages = [
            message(
                id: "bank-transition",
                senderName: "Bank",
                senderEmail: "no-reply@bank.example",
                timestamp: 1_773_059_000,
                body: "Your account is now a bank account with deposit protection. Our new entity is operational. Your payment details have not changed."
            ),
            message(
                id: "political-newsletter",
                senderName: "Newsletter",
                senderEmail: "writer@newsletter.example",
                timestamp: 1_773_059_001,
                body: "A new round of escalation would deposit infrastructure in the target bank. This is political analysis, not a payment request."
            ),
            message(
                id: "quoted-passport",
                senderName: "Law Office",
                senderEmail: "assistant@law.example",
                timestamp: 1_773_059_002,
                body: "Please find attached the invoice and payment receipt. Best regards. From: Client Services. If you can, please also send your passport."
            ),
            message(
                id: "account-code",
                senderName: "Account Service",
                senderEmail: "support@account.example",
                timestamp: 1_773_059_003,
                body: "Please enter this code on the Verify your email page. If you need a new code, go back to your account and try logging in again."
            ),
        ]

        for ordinary in ordinaryMessages {
            #expect(MailShieldAnalyzer.analyze(
                messages: [ordinary],
                accountEmail: "recipient@example.com"
            ) == nil)
        }
    }

    @Test func ordinaryCrossDomainMagicLinkNeedsMoreEvidenceToWarn() {
        let magicLink = MailMessage(
            id: "magic-link",
            threadID: "thread-magic",
            senderName: "Product Pass",
            senderEmail: "support@newsletter.example",
            subject: "Magic link to claim your products",
            timestamp: 1_773_059_000,
            bodyHTML: #"<a href="https://product-pass.example/auth/callback">Claim your offers</a>"#,
            bodyText: "Click the button below to verify your subscription and claim your offers."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [magicLink],
            accountEmail: "recipient@example.com"
        ) == nil)
    }

    @Test func establishedSenderSensitiveDocumentRequestStaysQuiet() {
        let outgoing = message(
            id: "lawyer-outgoing",
            senderName: "Client",
            senderEmail: "client@example.com",
            timestamp: 1_773_050_000,
            body: "Thank you for handling this matter.",
            recipients: [
                MessageRecipient(
                    name: "Law Office",
                    email: "assistant@law.example",
                    kind: "to"
                ),
            ]
        )
        let request = message(
            id: "lawyer-request",
            senderName: "Law Office",
            senderEmail: "assistant@law.example",
            timestamp: 1_773_059_000,
            body: "If you can, please also send your mom's passport and ID card."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [outgoing, request],
            accountEmail: "client@example.com"
        ) == nil)
    }

    @Test func newSenderSensitiveDocumentRequestStillWarns() throws {
        let request = message(
            id: "unknown-passport-request",
            senderName: "Document Services",
            senderEmail: "upload@outside.example",
            timestamp: 1_773_059_000,
            body: "Please send your passport and ID card."
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [request],
            accountEmail: "client@example.com"
        ))

        #expect(verdict.severity == .high)
        #expect(verdict.signals.map(\.kind) == [.sensitiveDataRequest])
    }

    @Test func negatedPaymentInstructionsRemainQuiet() {
        let advice = message(
            id: "payment-advice",
            senderName: "Vendor",
            senderEmail: "billing@vendor.example",
            timestamp: 1_773_059_000,
            body: "Do not use new banking details received by email. Our details remain unchanged."
        )

        #expect(MailShieldAnalyzer.analyze(
            messages: [advice],
            accountEmail: "recipient@example.com"
        ) == nil)
    }

    @Test func visibleLinkDestinationMismatchIsExplained() throws {
        let suspicious = MailMessage(
            id: "deceptive-link",
            threadID: "thread-1",
            senderName: "Vendor",
            senderEmail: "billing@vendor.example",
            subject: "Verify account",
            timestamp: 1_773_059_000,
            bodyHTML: #"<a href="https://capture.example/login">https://vendor.example/login</a>"#,
            bodyText: "Click the link to verify your account."
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [suspicious],
            accountEmail: "recipient@example.com"
        ))

        #expect(verdict.severity == .critical)
        #expect(verdict.signals.map(\.kind).contains(.deceptiveLink))
    }

    @Test func executableAttachmentWarnsWithoutReadingItsBytes() throws {
        let suspicious = message(
            id: "executable",
            senderName: "Unknown",
            senderEmail: "files@outside.example",
            timestamp: 1_773_059_000,
            body: "See attached."
        )
        let attachment = MessageAttachment(
            id: "attachment",
            messageID: suspicious.id,
            filename: "invoice.pdf.exe",
            mimeType: "application/octet-stream",
            sizeBytes: 128
        )

        let verdict = try #require(MailShieldAnalyzer.analyze(
            messages: [suspicious],
            accountEmail: "recipient@example.com",
            attachmentsByMessageID: [suspicious.id: [attachment]]
        ))

        #expect(verdict.signals.map(\.kind).contains(.dangerousAttachment))
    }

    @Test func lookalikeDomainsStayQuietWithoutALure() {
        let ordinary = [
            message(
                id: "known",
                senderName: "Jordan Lee",
                senderEmail: "jordan@company.example",
                timestamp: 1_773_050_000,
                body: "Planning notes."
            ),
            message(
                id: "changed",
                senderName: "Jordan Lee",
                senderEmail: "jordan@cornpany.example",
                timestamp: 1_773_059_000,
                body: "Quarterly planning notes are below."
            ),
        ]

        #expect(MailShieldAnalyzer.analyze(
            messages: ordinary,
            accountEmail: "recipient@example.com"
        ) == nil)
    }

    private func message(
        id: String,
        senderName: String,
        senderEmail: String,
        timestamp: Int64,
        body: String,
        recipients: [MessageRecipient] = []
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadID: "thread-1",
            senderName: senderName,
            senderEmail: senderEmail,
            subject: "Payment update",
            timestamp: timestamp,
            bodyHTML: "<p>\(body)</p>",
            bodyText: body,
            recipients: recipients
        )
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}

@Suite("ZenMail Shield warning")
struct MailShieldWarningRenderingTests {
    @Test func warningUsesItsRoundedOutlineWithoutADecorativeLeadingStrip() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/ZenMailNative/Views/MailShieldWarningView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(source.contains("RoundedRectangle(cornerRadius: 10)"))
        #expect(!source.contains(".overlay(alignment: .leading)"))
    }

    @MainActor
    @Test func criticalWarningRendersAtReadingPaneWidth() throws {
        let verdict = MailShieldVerdict(
            messageID: "attacker",
            senderDomain: "wiidcatcontractors.com",
            severity: .critical,
            signals: [
                MailShieldSignal(
                    kind: .lookalikeDomain,
                    detail: "wiidcatcontractors.com closely resembles wildcatcontractors.com, a domain already used in this conversation."
                ),
                MailShieldSignal(
                    kind: .newlyRegisteredDomain,
                    detail: "wiidcatcontractors.com was registered the same day this message arrived."
                ),
                MailShieldSignal(
                    kind: .paymentChange,
                    detail: "This message asks you to use new or changed payment instructions."
                ),
            ]
        )
        let renderer = ImageRenderer(
            content: MailShieldWarningView(verdict: verdict)
                .frame(width: 620)
                .padding(24)
                .background(Color(nsColor: .windowBackgroundColor))
        )
        renderer.scale = 2
        let image = try #require(renderer.nsImage)

        #expect(image.size.width >= 620)
        #expect(image.size.height > 100)

        if let capturePath = ProcessInfo.processInfo.environment["ZENMAIL_SHIELD_CAPTURE_PATH"],
           let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:])
        {
            try png.write(to: URL(fileURLWithPath: capturePath), options: .atomic)
        }
    }
}

@Suite("ZenMail Shield domain intelligence")
struct DomainRegistrationServiceTests {
    @Test func bootstrapSelectsAuthoritativeEndpointForTLD() {
        let data = Data(#"""
        {
          "services": [
            [["com", "net"], ["https://rdap.example.test/v1/"]],
            [["org"], ["https://rdap.example.test/org/"]]
          ]
        }
        """#.utf8)

        let endpoints = DomainRegistrationService.endpoints(fromBootstrap: data)

        #expect(endpoints["com"]?.absoluteString == "https://rdap.example.test/v1/")
        #expect(endpoints["org"]?.absoluteString == "https://rdap.example.test/org/")
    }

    @Test func rdapRegistrationEventParsesFractionalTimestamp() throws {
        let data = Data(#"""
        {
          "events": [
            {"eventAction":"last changed","eventDate":"2026-03-10T00:00:00Z"},
            {"eventAction":"registration","eventDate":"2026-03-09T18:48:31.200Z"}
          ]
        }
        """#.utf8)

        let parsed = try #require(DomainRegistrationService.registrationDate(fromRDAP: data))

        #expect(parsed == ISO8601DateFormatter.fractional.date(from: "2026-03-09T18:48:31.200Z"))
    }
}

@Suite("ZenMail Shield store")
struct MailShieldStoreTests {
    @MainActor
    @Test func rdapEnrichmentPromotesSinglePaymentChangeToCritical() async throws {
        let receivedAt = ISO8601DateFormatter().date(from: "2026-03-09T18:55:00Z")!
        let registration = ISO8601DateFormatter().date(from: "2026-03-09T18:48:31Z")!
        let provider = FixedDomainRegistrationProvider(
            dates: ["surfsidesbeach.org": registration]
        )
        let reviewer = RecordingMailShieldSemanticReviewer(
            result: .confirmedRequest
        )
        let store = MailShieldStore(
            domainRegistration: provider,
            semanticReviewer: reviewer
        )
        let suspicious = MailMessage(
            id: "message",
            threadID: "thread",
            senderName: "Surfside Beach",
            senderEmail: "finance@surfsidesbeach.org",
            subject: "Updated payment instructions",
            timestamp: Int64(receivedAt.timeIntervalSince1970),
            bodyHTML: "",
            bodyText: "Please use the updated banking details for all future payments."
        )

        await store.analyze(
            threadID: "thread",
            messages: [suspicious],
            accountEmail: "recipient@example.com"
        )

        #expect(store.verdict(for: "thread", accountEmail: "recipient@example.com")?.severity == .critical)
        #expect(store.verdict(for: "another-thread", accountEmail: "recipient@example.com") == nil)
        #expect(await reviewer.callCount == 1)
    }

    @MainActor
    @Test func newsletterHeadlinesAreHiddenWhenSemanticReviewDeniesTheRequest() async {
        let reviewer = RecordingMailShieldSemanticReviewer(result: .benignContext)
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: reviewer
        )
        let newsletter = MailMessage(
            id: "wsj-july-24",
            threadID: "wsj-thread",
            senderName: "WSJ Editors",
            senderEmail: "access@interactive.wsj.com",
            subject: "In Today's Paper: July 24, 2026",
            timestamp: 1_774_500_000,
            bodyHTML: "",
            bodyText: """
                Paycheck Boost Gives Low-Income Workers a Breather A2 \
                Tensions Grow Between Justice Department and New Jersey A3 \
                House Lawmakers Introduce Bipartisan AI ‘Kill Switch’ Bill.
                """
        )

        await store.analyze(
            threadID: newsletter.threadID,
            messages: [newsletter],
            accountEmail: "recipient@example.com"
        )

        #expect(store.verdict(for: newsletter.threadID, accountEmail: "recipient@example.com") == nil)
        #expect(await reviewer.callCount == 1)
    }

    @MainActor
    @Test func confirmedSemanticRequestStillShowsTheHeuristicWarning() async {
        let reviewer = RecordingMailShieldSemanticReviewer(
            result: .confirmedRequest
        )
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: reviewer
        )
        let request = MailMessage(
            id: "confirmed-payroll",
            threadID: "confirmed-thread",
            senderName: "Employee",
            senderEmail: "employee@outside.example",
            subject: "Direct deposit",
            timestamp: 1_774_500_000,
            bodyHTML: "",
            bodyText: "Please update my direct deposit and move payroll to this account."
        )

        await store.analyze(
            threadID: request.threadID,
            messages: [request],
            accountEmail: "recipient@example.com"
        )

        #expect(store.verdict(for: request.threadID, accountEmail: "recipient@example.com") != nil)
        #expect(await reviewer.callCount == 1)
    }

    @MainActor
    @Test func unavailableSemanticReviewFailsClosedWithoutCallingTheModel() async {
        let reviewer = RecordingMailShieldSemanticReviewer(
            availability: .modelNotReady,
            result: .benignContext
        )
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: reviewer
        )
        let request = MailMessage(
            id: "unavailable-review",
            threadID: "unavailable-thread",
            senderName: "Employee",
            senderEmail: "employee@outside.example",
            subject: "Direct deposit",
            timestamp: 1_774_500_000,
            bodyHTML: "",
            bodyText: "Please update my direct deposit and move payroll to this account."
        )

        await store.analyze(
            threadID: request.threadID,
            messages: [request],
            accountEmail: "recipient@example.com"
        )

        #expect(store.verdict(for: request.threadID, accountEmail: "recipient@example.com") != nil)
        #expect(await reviewer.callCount == 0)
    }

    @MainActor
    @Test func concreteAttachmentEvidenceBypassesSemanticReview() async {
        let reviewer = RecordingMailShieldSemanticReviewer(result: .benignContext)
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: reviewer
        )
        let message = MailMessage(
            id: "executable-message",
            threadID: "attachment-thread",
            senderName: "Unknown",
            senderEmail: "files@outside.example",
            subject: "File",
            timestamp: 1_774_500_000,
            bodyHTML: "",
            bodyText: "See attached."
        )
        let attachment = MessageAttachment(
            id: "attachment",
            messageID: message.id,
            filename: "document.pdf.exe",
            mimeType: "application/octet-stream",
            sizeBytes: 128
        )

        await store.analyze(
            threadID: message.threadID,
            messages: [message],
            accountEmail: "recipient@example.com",
            attachmentsByMessageID: [message.id: [attachment]]
        )

        #expect(store.verdict(for: message.threadID, accountEmail: "recipient@example.com") != nil)
        #expect(await reviewer.callCount == 0)
    }

    @MainActor
    @Test func failedSemanticReviewFailsClosed() async {
        let reviewer = RecordingMailShieldSemanticReviewer(
            result: .confirmedRequest,
            shouldThrow: true
        )
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: reviewer
        )
        let request = MailMessage(
            id: "failed-review",
            threadID: "failed-thread",
            senderName: "Employee",
            senderEmail: "employee@outside.example",
            subject: "Direct deposit",
            timestamp: 1_774_500_000,
            bodyHTML: "",
            bodyText: "Please update my direct deposit and move payroll to this account."
        )

        await store.analyze(
            threadID: request.threadID,
            messages: [request],
            accountEmail: "recipient@example.com"
        )

        #expect(store.verdict(for: request.threadID, accountEmail: "recipient@example.com") != nil)
        #expect(await reviewer.callCount == 1)
    }

    /// SwiftSoup parses every message body during analysis; on the main actor
    /// that blocks the keypress that opened the thread.
    @MainActor
    @Test func deterministicAnalysisRunsOffTheMainThread() async {
        let ranOnMain = LockedFlags()
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: RecordingMailShieldSemanticReviewer(result: .confirmedRequest),
            analysis: { messages, accountEmail, dates, attachments in
                ranOnMain.record(Thread.isMainThread)
                return MailShieldAnalyzer.analyze(
                    messages: messages,
                    accountEmail: accountEmail,
                    registrationDates: dates,
                    attachmentsByMessageID: attachments
                )
            }
        )
        let (message, attachment) = Self.executableMessage(id: "off-main", threadID: "off-main-thread")

        await store.analyze(
            threadID: message.threadID,
            messages: [message],
            accountEmail: "recipient@example.com",
            attachmentsByMessageID: [message.id: [attachment]]
        )

        #expect(!ranOnMain.values.isEmpty)
        #expect(ranOnMain.values.allSatisfy { !$0 }, "Shield analysis ran on the main thread")
        #expect(store.verdict(for: message.threadID, accountEmail: "recipient@example.com") != nil)
    }

    /// The same Gmail thread id can exist under two signed-in accounts.
    @MainActor
    @Test func verdictIsScopedToTheAccountItWasComputedFor() async {
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: RecordingMailShieldSemanticReviewer(result: .confirmedRequest)
        )
        let (message, attachment) = Self.executableMessage(id: "scoped", threadID: "shared-thread")

        await store.analyze(
            threadID: message.threadID,
            messages: [message],
            accountEmail: "first@example.com",
            attachmentsByMessageID: [message.id: [attachment]]
        )

        #expect(store.verdict(for: "shared-thread", accountEmail: "first@example.com") != nil)
        #expect(store.verdict(for: "shared-thread", accountEmail: "second@example.com") == nil)
    }

    /// Analysis is now asynchronous, so an older thread's result can arrive
    /// after the next thread opened. It must never replace the newer verdict.
    @MainActor
    @Test func staleAnalysisFromThePreviousThreadIsDropped() async {
        let gate = DispatchSemaphore(value: 0)
        let started = LockedFlags()
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: RecordingMailShieldSemanticReviewer(result: .confirmedRequest),
            analysis: { messages, accountEmail, dates, attachments in
                if messages.first?.threadID == "stale-thread" {
                    started.record(true)
                    _ = gate.wait(timeout: .now() + 5)
                }
                return MailShieldAnalyzer.analyze(
                    messages: messages,
                    accountEmail: accountEmail,
                    registrationDates: dates,
                    attachmentsByMessageID: attachments
                )
            }
        )
        let (stale, staleAttachment) = Self.executableMessage(id: "stale", threadID: "stale-thread")
        let (current, currentAttachment) = Self.executableMessage(id: "current", threadID: "current-thread")

        let staleTask = Task { @MainActor in
            await store.analyze(
                threadID: stale.threadID,
                messages: [stale],
                accountEmail: "recipient@example.com",
                attachmentsByMessageID: [stale.id: [staleAttachment]]
            )
        }
        for _ in 0..<1_000 where started.values.isEmpty {
            await Task.yield()
        }
        await store.analyze(
            threadID: current.threadID,
            messages: [current],
            accountEmail: "recipient@example.com",
            attachmentsByMessageID: [current.id: [currentAttachment]]
        )
        gate.signal()
        await staleTask.value

        #expect(store.verdict(for: stale.threadID, accountEmail: "recipient@example.com") == nil)
        #expect(
            store.verdict(for: current.threadID, accountEmail: "recipient@example.com")?.messageID
                == current.id
        )
    }

    /// Metadata revisions (attachments, avatars) re-run analysis for the
    /// open thread. Clearing the banner meanwhile removes and reinserts it,
    /// shifting the email body twice.
    @MainActor
    @Test func reanalysingTheOpenThreadKeepsTheBannerUntilTheNewVerdict() async {
        let reviewer = GatedMailShieldSemanticReviewer()
        let store = MailShieldStore(
            domainRegistration: FixedDomainRegistrationProvider(dates: [:]),
            semanticReviewer: reviewer
        )
        func payroll(_ id: String) -> MailMessage {
            MailMessage(
                id: id,
                threadID: "payroll-thread",
                senderName: "Employee",
                senderEmail: "employee@outside.example",
                subject: "Direct deposit",
                timestamp: 1_774_500_000,
                bodyHTML: "",
                bodyText: "Please update my direct deposit and move payroll to this account."
            )
        }

        await store.analyze(
            threadID: "payroll-thread",
            messages: [payroll("first")],
            accountEmail: "recipient@example.com"
        )
        #expect(store.verdict(for: "payroll-thread", accountEmail: "recipient@example.com") != nil)

        await reviewer.closeGate()
        let revision = Task { @MainActor in
            await store.analyze(
                threadID: "payroll-thread",
                messages: [payroll("second")],
                accountEmail: "recipient@example.com"
            )
        }
        for _ in 0..<1_000 {
            if await reviewer.isWaiting { break }
            await Task.yield()
        }

        #expect(await reviewer.isWaiting)
        #expect(
            store.verdict(for: "payroll-thread", accountEmail: "recipient@example.com") != nil,
            "Banner was cleared while the open thread was re-analysed"
        )
        await reviewer.release()
        await revision.value
        #expect(store.verdict(for: "payroll-thread", accountEmail: "recipient@example.com")?.messageID == "second")
    }

    private static func executableMessage(
        id: String,
        threadID: String
    ) -> (MailMessage, MessageAttachment) {
        let message = MailMessage(
            id: id,
            threadID: threadID,
            senderName: "Unknown",
            senderEmail: "files@outside.example",
            subject: "File",
            timestamp: 1_774_500_000,
            bodyHTML: "",
            bodyText: "See attached."
        )
        let attachment = MessageAttachment(
            id: "\(id)-attachment",
            messageID: message.id,
            filename: "document.pdf.exe",
            mimeType: "application/octet-stream",
            sizeBytes: 128
        )
        return (message, attachment)
    }
}

private final class LockedFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Bool] = []

    func record(_ value: Bool) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private actor GatedMailShieldSemanticReviewer: MailShieldSemanticReviewProviding {
    nonisolated let availability: MailIntelligenceAvailability = .available
    private var gated = false
    private var waiter: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { waiter != nil }

    func closeGate() { gated = true }

    func release() {
        gated = false
        waiter?.resume()
        waiter = nil
    }

    func review(
        _ request: MailShieldSemanticReviewRequest
    ) async throws -> MailShieldSemanticReview {
        if gated {
            await withCheckedContinuation { waiter = $0 }
        }
        return .confirmedRequest
    }
}

private struct FixedDomainRegistrationProvider: DomainRegistrationProviding {
    let dates: [String: Date]

    func registrationDate(for domain: String) async -> Date? {
        dates[domain]
    }
}

private enum MailShieldSemanticReviewTestError: Error {
    case failed
}

private actor RecordingMailShieldSemanticReviewer: MailShieldSemanticReviewProviding {
    nonisolated let availability: MailIntelligenceAvailability
    private let result: MailShieldSemanticReview
    private let shouldThrow: Bool
    private(set) var callCount = 0

    init(
        availability: MailIntelligenceAvailability = .available,
        result: MailShieldSemanticReview,
        shouldThrow: Bool = false
    ) {
        self.availability = availability
        self.result = result
        self.shouldThrow = shouldThrow
    }

    func review(
        _ request: MailShieldSemanticReviewRequest
    ) async throws -> MailShieldSemanticReview {
        callCount += 1
        if shouldThrow {
            throw MailShieldSemanticReviewTestError.failed
        }
        return result
    }
}

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}
