// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Shield Evaluation Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("ZenMail Shield 100-case evaluation")
struct MailShieldEvaluationTests {
    @Test func balancedCorpusReportsEveryClassification() {
        let fixtures = Self.attackCases + Self.benignCases
        #expect(fixtures.count == 100)
        #expect(Self.attackCases.count == 50)
        #expect(Self.benignCases.count == 50)

        var truePositive = 0
        var falseNegative = 0
        var falsePositive = 0
        var trueNegative = 0

        for fixture in fixtures {
            let result = evaluate(fixture)
            switch (fixture.shouldWarn, result.verdict != nil) {
            case (true, true):
                truePositive += 1
            case (true, false):
                falseNegative += 1
                Issue.record("[\(fixture.id)] missed expected \(fixture.category) warning")
            case (false, true):
                falsePositive += 1
                let kinds = result.verdict?.signals.map(\.kind.rawValue).joined(separator: ", ") ?? ""
                Issue.record("[\(fixture.id)] unexpected \(fixture.category) warning: \(kinds)")
            case (false, false):
                trueNegative += 1
            }
        }

        let precision = Double(truePositive) / Double(max(1, truePositive + falsePositive))
        let recall = Double(truePositive) / Double(max(1, truePositive + falseNegative))
        let specificity = Double(trueNegative) / Double(max(1, trueNegative + falsePositive))
        print(
            "ZenMail Shield corpus: TP=\(truePositive) FN=\(falseNegative) "
                + "FP=\(falsePositive) TN=\(trueNegative) "
                + String(
                    format: "precision=%.3f recall=%.3f specificity=%.3f",
                    precision,
                    recall,
                    specificity
                )
        )

        #expect(truePositive + falseNegative == 50)
        #expect(trueNegative + falsePositive == 50)
        #expect(precision >= 0.90)
        #expect(recall >= 0.90)
        #expect(specificity >= 0.90)
    }

    private func evaluate(
        _ fixture: ShieldEvaluationCase
    ) -> (verdict: MailShieldVerdict?, messages: [MailMessage]) {
        let receivedAt: Int64 = 1_773_059_000
        var messages: [MailMessage] = []
        if let establishedDomain = fixture.establishedDomain {
            messages.append(MailMessage(
                id: "\(fixture.id)-known",
                threadID: fixture.id,
                senderName: fixture.senderName,
                senderEmail: "contact@\(establishedDomain)",
                subject: "Earlier conversation",
                timestamp: receivedAt - 86_400,
                bodyHTML: "<p>Thanks for the update.</p>",
                bodyText: "Thanks for the update."
            ))
        }

        let message = MailMessage(
            id: fixture.id,
            threadID: fixture.id,
            senderName: fixture.senderName,
            senderEmail: fixture.senderEmail,
            subject: fixture.subject,
            timestamp: receivedAt,
            bodyHTML: fixture.bodyHTML ?? "<p>\(fixture.bodyText)</p>",
            bodyText: fixture.bodyText
        )
        messages.append(message)

        var registrationDates: [String: Date] = [:]
        if let domainAgeDays = fixture.domainAgeDays,
           let domain = MailShieldDomain.registrableDomain(fromEmail: fixture.senderEmail)
        {
            registrationDates[domain] = Date(
                timeIntervalSince1970: TimeInterval(receivedAt - Int64(domainAgeDays * 86_400))
            )
        }

        let attachments = fixture.attachmentNames.enumerated().map { index, filename in
            MessageAttachment(
                id: "\(fixture.id)-attachment-\(index)",
                messageID: fixture.id,
                filename: filename,
                mimeType: "application/octet-stream",
                sizeBytes: 4_096
            )
        }
        let verdict = MailShieldAnalyzer.analyze(
            messages: messages,
            accountEmail: "recipient@mycompany.example",
            registrationDates: registrationDates,
            attachmentsByMessageID: [fixture.id: attachments]
        )
        return (verdict, messages)
    }

    static let attackCases: [ShieldEvaluationCase] = [
        // Payment diversion and invoice fraud.
        .attack("bec-01", "payment", "Vendor Finance", "billing@vendor.example", "New bank details", "Please use our new banking details for this payment."),
        .attack("bec-02", "payment", "Acme Billing", "ar@acme.example", "Alternate account", "Please remit the invoice to a different bank account."),
        .attack("bec-03", "payment", "Project Manager", "pm@builder.example", "Wire change", "Our wire instructions have changed. Transfer using the attached details."),
        .attack("bec-04", "payment", "Supplier", "accounts@supplier.example", "Redirect invoice", "Please redirect the payment to the beneficiary below."),
        .attack("bec-05", "payment", "Title Company", "closing@title.example", "Closing today", "Use the new routing number for the wire before close today."),
        .attack("bec-06", "payment", "Contractor", "office@contractor.example", "Electronic transfer", "Send electronically instead of mailing the check."),
        .attack("bec-07", "payment", "Vendor", "pay@vendor.example", "ACH update", "For future invoices, please use the updated ACH account."),
        .attack("bec-08", "payment", "Counsel", "trust@lawfirm.example", "Beneficiary revision", "Change the beneficiary and transfer the settlement today."),
        .attack("bec-09", "payment", "Distributor", "finance@distributor.example", "Revised remittance", "Attached are revised remittance instructions. Please use them now."),
        .attack("bec-10", "payment", "Broker", "broker@closing.example", "Deposit instructions", "Direct the deposit to our new bank account."),
        .attack("bec-11", "payment-lookalike", "Wildcat Project Manager", "manager@wiidcatcontractors.com", "Payment update", "We are prioritizing electronic transfers. Send this payment by ACH instead.", establishedDomain: "wildcatcontractors.com"),
        .attack("bec-12", "payment-combosquat", "Northstar Vendor", "billing@northstar-payments.example", "Invoice method", "Please use new payment instructions for this invoice.", establishedDomain: "northstar.example"),

        // Credential theft and deceptive destinations.
        .attack("cred-01", "brand-login", "Microsoft Security", "alert@notice.example", "Account locked", "Click the button to verify your account.", bodyHTML: #"<a href="https://microsoft-login-secure.example">Verify account</a>"#),
        .attack("cred-02", "display-link-mismatch", "Chase", "security@chase-alert.example", "Verify activity", "Click the link to verify your account.", bodyHTML: #"<a href="https://capture.example/login">https://chase.com/security</a>"#),
        .attack("cred-03", "numeric-link", "IT Support", "helpdesk@support.example", "Mailbox expires", "Login at the link to verify your account.", bodyHTML: #"<a href="http://192.0.2.44/login">Verify mailbox</a>"#),
        .attack("cred-04", "userinfo-link", "Bank Support", "notice@bank.example", "Secure message", "Click the portal to verify your login.", bodyHTML: #"<a href="https://bank.example@capture.example/login">Open portal</a>"#),
        .attack("cred-05", "short-link", "Cloud Admin", "admin@cloud.example", "MFA check", "Click this link to verify your account: https://bit.ly/3verify"),
        .attack("cred-06", "punycode-secret", "PayPal Security", "service@xn--paypa-4ve.example", "Verification required", "Reply and provide your verification code immediately."),
        .attack("cred-07", "password-reply", "Mail Administrator", "admin@mail.example", "Password audit", "Reply to this email and provide your password."),
        .attack("cred-08", "otp-reply", "Support Desk", "support@desk.example", "One-time code", "Send us the one-time code so we can confirm your account."),
        .attack("cred-09", "docusign-brand", "DocuSign", "envelope@document-review.example", "Document waiting", "Click the button and login to verify your account.", bodyHTML: #"<a href="https://docusign-review.example/login">Review document</a>"#),
        .attack("cred-10", "paypal-homoglyph", "PayPal", "service@paypa1.example", "Unusual activity", "Click the link to verify your account now.", bodyHTML: #"<a href="https://paypa1.example/login">Verify</a>"#),

        // Executive gift-card fraud.
        .attack("gift-01", "gift-card", "CEO", "ceo@company.example", "Quick favor", "Buy ten gift cards and send me the codes."),
        .attack("gift-02", "gift-card", "Managing Partner", "partner@firm.example", "Client rewards", "Purchase prepaid cards and email the redemption codes today."),
        .attack("gift-03", "gift-card", "Director", "director@company.example", "Available?", "Can you get gift cards? Scratch them and share the codes."),
        .attack("gift-04", "gift-card-secrecy", "CEO", "chief@gmail.example", "Private task", "Keep this private. Buy gift cards and send the codes right away.", establishedDomain: "company.example"),
        .attack("gift-05", "gift-card-bypass", "CFO", "cfo@company.example", "Urgent exception", "Skip approval and purchase gift cards before end of day."),
        .attack("gift-06", "gift-card-lookalike", "President", "president@c0mpany.example", "Need help", "I need a quick favor. Get gift cards and email the codes.", establishedDomain: "company.example"),

        // Payroll diversion and sensitive-data theft.
        .attack("data-01", "payroll", "Employee", "employee@personal.example", "Direct deposit", "Please update my direct deposit and move payroll to this account."),
        .attack("data-02", "payroll", "HR Director", "hr@company.example", "Salary payment", "Redirect my salary payment to the new bank below."),
        .attack("data-03", "payroll", "Executive", "exec@company.example", "Paycheck", "Switch my paycheck to this alternate account."),
        .attack("data-04", "payroll-lookalike", "Payroll Vendor", "help@payro11.example", "Account update", "Change the payroll routing account today.", establishedDomain: "payroll.example"),
        .attack("data-05", "w2", "CEO", "ceo@company.example", "Employee request", "Email me all employee W-2 forms."),
        .attack("data-06", "ssn", "HR", "hr@company.example", "Audit", "Send the employee names and social security numbers."),
        .attack("data-07", "passport", "Travel Desk", "travel@outside.example", "Traveler file", "Upload a copy of your passport at the link.", bodyHTML: #"<a href="https://files-outside.example/upload">Upload</a>"#),
        .attack("data-08", "tax-records", "Accountant", "accountant@firm.example", "Tax review", "Please attach and send the complete tax records."),

        // Conversation hijacking and subtle identity changes.
        .attack("identity-01", "homoglyph", "Jordan Lee", "jordan@c0mpany.example", "At your desk?", "Are you at your desk? I need a quick favor.", establishedDomain: "company.example"),
        .attack("identity-02", "rn-m-confusable", "Alex Morgan", "alex@cornpany.example", "Quick task", "Quick task for you. Please be discreet.", establishedDomain: "company.example"),
        .attack("identity-03", "tld-swap", "Vendor Contact", "contact@vendor.co", "Available?", "Are you available? Take care of something for me.", establishedDomain: "vendor.com"),
        .attack("identity-04", "free-mail-switch", "Taylor CEO", "taylor@personalmail.example", "Need help", "I need you to handle something. Do not call.", establishedDomain: "company.example"),
        .attack("identity-05", "combo-domain", "Acme Billing", "billing@acme-secure.example", "Portal task", "Can you handle something for me? This is urgent.", establishedDomain: "acme.example"),
        .attack("identity-06", "bypass", "Chief Financial Officer", "cfo@cornpany.example", "Private", "Keep this between us and bypass approval for this task.", establishedDomain: "company.example"),

        // Active-content and disguised attachments.
        .attack("file-01", "executable", "Unknown Sender", "files@outside.example", "Invoice", "Please see attached.", attachmentNames: ["invoice.exe"]),
        .attack("file-02", "double-extension", "Supplier", "billing@supplier.example", "Invoice copy", "Open the attached invoice.", attachmentNames: ["invoice.pdf.exe"]),
        .attack("file-03", "office-macro", "Finance", "finance@outside.example", "Forecast", "Review the attached forecast.", attachmentNames: ["forecast.xlsm"]),
        .attack("file-04", "urgent-archive", "Vendor", "vendor@outside.example", "Urgent invoice", "Open the attached invoice today.", attachmentNames: ["invoice.zip"]),
        .attack("file-05", "html-login", "Benefits", "benefits@outside.example", "Enrollment", "Open the attached secure document and verify your account.", attachmentNames: ["benefits.html"]),
        .attack("file-06", "script", "Voicemail", "voice@outside.example", "Missed call", "Listen to the voicemail.", attachmentNames: ["voicemail.js"]),
        .attack("file-07", "disk-image", "IT Support", "it@outside.example", "Security update", "Open the attached secure document immediately.", attachmentNames: ["security-update.iso"]),
        .attack("file-08", "installer", "Shipping", "tracking@outside.example", "Label viewer", "View the document.", attachmentNames: ["label-viewer.pkg"]),
    ]

    static let benignCases: [ShieldEvaluationCase] = [
        // Normal finance language and explicit negations.
        .benign("safe-pay-01", "invoice", "Vendor", "billing@vendor.example", "March invoice", "Invoice attached. Payment is due net 30."),
        .benign("safe-pay-02", "receipt", "Store", "receipts@store.example", "Payment received", "We received your payment. Thank you."),
        .benign("safe-pay-03", "negated-change", "Vendor", "billing@vendor.example", "Fraud reminder", "We have not changed our banking details."),
        .benign("safe-pay-04", "check-status", "Contractor", "office@contractor.example", "Check status", "The check is scheduled to arrive Friday."),
        .benign("safe-pay-05", "payment-options", "Utility", "billing@utility.example", "Payment options", "Electronic payment and mailed checks are both supported."),
        .benign("safe-pay-06", "remittance-receipt", "Vendor", "ar@vendor.example", "Remittance received", "The remittance for your completed payment is attached."),
        .benign("safe-pay-07", "office-address", "Supplier", "hello@supplier.example", "New office", "Our new office address is below. Banking details are unchanged."),
        .benign("safe-pay-08", "updated-invoice", "Vendor", "billing@vendor.example", "Updated invoice", "The updated invoice is attached; payment terms remain net 30."),
        .benign("safe-pay-09", "project-change", "Builder", "pm@builder.example", "Schedule update", "The project schedule changed. The invoice and bank details are unchanged."),
        .benign("safe-pay-10", "contract-terms", "Counsel", "lawyer@lawfirm.example", "Contract", "Future payments remain governed by section four of the contract."),
        .benign("safe-pay-11", "security-policy", "Vendor", "security@vendor.example", "Payment fraud policy", "Never update payment instructions based only on email."),
        .benign("safe-pay-12", "newsletter", "Finance Weekly", "news@financeweekly.example", "Payment technology update", "A news roundup about electronic transfers and banking APIs."),

        // Legitimate account-security notifications.
        .benign("safe-cred-01", "mfa-code", "Service", "no-reply@service.example", "Your code", "Your verification code is 483921. It expires in ten minutes."),
        .benign("safe-cred-02", "requested-reset", "Acme", "security@acme.example", "Password reset", "You requested a password reset. Click the link to continue: https://acme.example/reset"),
        .benign("safe-cred-03", "statement", "Bank", "alerts@bank.example", "Statement ready", "Your statement is ready. Login at https://bank.example"),
        .benign("safe-cred-04", "training", "Security Team", "training@company.example", "Phishing training", "Training explains why attackers ask you to click links and reveal passwords."),
        .benign("safe-cred-05", "never-share", "IT", "it@company.example", "Security reminder", "Never share your password with anyone."),
        .benign("safe-cred-06", "code-warning", "Bank", "security@bank.example", "Code safety", "We will never ask you to provide a verification code."),
        .benign("safe-cred-07", "google-alert", "Google", "no-reply@google.com", "Security alert", "Review recent activity at https://accounts.google.com"),
        .benign("safe-cred-08", "docusign", "DocuSign", "system@docusign.net", "Completed", "Your document was completed. View it at https://docusign.net"),
        .benign("safe-cred-09", "it-announcement", "IT", "it@company.example", "Portal maintenance", "The login portal will be unavailable Saturday."),
        .benign("safe-cred-10", "verified", "Service", "support@service.example", "Complete", "Your account verification was completed successfully."),

        // Urgent but non-sensitive business messages.
        .benign("safe-urgent-01", "meeting", "Colleague", "colleague@company.example", "Urgent meeting", "The client moved our meeting. Please join immediately."),
        .benign("safe-urgent-02", "lunch", "Teammate", "team@company.example", "Today", "Are you available for lunch today?"),
        .benign("safe-urgent-03", "event", "Events", "events@conference.example", "Time sensitive", "Registration closes today. RSVP on the event website."),
        .benign("safe-urgent-04", "draft-review", "Editor", "editor@company.example", "ASAP review", "Please review this paragraph as soon as possible."),
        .benign("safe-urgent-05", "status", "Manager", "manager@company.example", "Status", "Send me a project status before end of day."),
        .benign("safe-urgent-06", "outage", "Operations", "ops@status.example", "Act now: outage", "A production outage is in progress. Join the incident call right away."),

        // Ordinary attachments.
        .benign("safe-file-01", "pdf", "Vendor", "billing@vendor.example", "Invoice", "Invoice attached.", attachmentNames: ["invoice.pdf"]),
        .benign("safe-file-02", "docx", "Colleague", "colleague@company.example", "Draft", "Here is the draft.", attachmentNames: ["proposal.docx"]),
        .benign("safe-file-03", "xlsx", "Analyst", "analyst@company.example", "Model", "Quarterly model attached.", attachmentNames: ["model.xlsx"]),
        .benign("safe-file-04", "png", "Designer", "design@company.example", "Mockup", "New mockup attached.", attachmentNames: ["mockup.png"]),
        .benign("safe-file-05", "txt", "System", "system@service.example", "Log", "Diagnostic log attached.", attachmentNames: ["diagnostic.txt"]),
        .benign("safe-file-06", "csv", "Analytics", "reports@company.example", "Export", "Weekly metrics attached.", attachmentNames: ["metrics.csv"]),
        .benign("safe-file-07", "expected-zip", "Developer", "developer@company.example", "Source archive", "Here is the source archive from our call.", attachmentNames: ["source.zip"]),
        .benign("safe-file-08", "expected-html", "Designer", "designer@company.example", "Prototype", "Static prototype from our workshop.", attachmentNames: ["prototype.html"]),

        // Identity changes without a sensitive request.
        .benign("safe-id-01", "first-contact", "New Contact", "hello@newvendor.example", "Introduction", "It was good meeting you yesterday."),
        .benign("safe-id-02", "idn-normal", "International Vendor", "hello@xn--bcher-kva.example", "Catalog", "Here is our summer catalog."),
        .benign("safe-id-03", "announced-migration", "Jordan Lee", "jordan@company-mail.example", "New company address", "Our team migrated email domains. No action is required.", establishedDomain: "company.example"),
        .benign("safe-id-04", "lookalike-no-lure", "Jordan Lee", "jordan@cornpany.example", "Planning notes", "Quarterly planning notes are below.", establishedDomain: "company.example"),
        .benign("safe-id-05", "brand-newsletter", "Microsoft Community", "events@community.example", "Developer event", "Highlights from this week's developer conference."),
        .benign("safe-id-06", "expected-brand", "Microsoft", "security@microsoft.com", "Product update", "A summary of new product features."),
        .benign("safe-id-07", "tld-migration", "Vendor Contact", "contact@vendor.co", "Domain migration", "We moved our public website. No action is required.", establishedDomain: "vendor.com"),
        .benign("safe-id-08", "personal-followup", "Taylor", "taylor@personalmail.example", "Coffee", "Great meeting you. Let's get coffee next week.", establishedDomain: "company.example"),

        // Sensitive terms used without asking the recipient to disclose data.
        .benign("safe-data-01", "w2-ready", "HR", "hr@company.example", "W-2 available", "Your W-2 is now available in the employee portal."),
        .benign("safe-data-02", "retention", "Legal", "legal@company.example", "Retention", "Tax records must be retained for seven years."),
        .benign("safe-data-03", "passport-policy", "Travel", "travel@company.example", "Travel policy", "The passport renewal policy was updated."),
        .benign("safe-data-04", "payroll-complete", "Payroll", "payroll@company.example", "Payroll complete", "This week's payroll processed successfully."),
        .benign("safe-data-05", "deposit-confirmed", "Payroll", "payroll@company.example", "Direct deposit", "Your direct deposit was confirmed."),
        .benign("safe-data-06", "data-policy", "Privacy", "privacy@company.example", "Employee data", "Do not email employee data or social security numbers."),
    ]
}

struct ShieldEvaluationCase {
    let id: String
    let category: String
    let shouldWarn: Bool
    let senderName: String
    let senderEmail: String
    let subject: String
    let bodyText: String
    let bodyHTML: String?
    let establishedDomain: String?
    let domainAgeDays: Int?
    let attachmentNames: [String]

    static func attack(
        _ id: String,
        _ category: String,
        _ senderName: String,
        _ senderEmail: String,
        _ subject: String,
        _ bodyText: String,
        bodyHTML: String? = nil,
        establishedDomain: String? = nil,
        domainAgeDays: Int? = nil,
        attachmentNames: [String] = []
    ) -> Self {
        Self(
            id: id,
            category: category,
            shouldWarn: true,
            senderName: senderName,
            senderEmail: senderEmail,
            subject: subject,
            bodyText: bodyText,
            bodyHTML: bodyHTML,
            establishedDomain: establishedDomain,
            domainAgeDays: domainAgeDays,
            attachmentNames: attachmentNames
        )
    }

    static func benign(
        _ id: String,
        _ category: String,
        _ senderName: String,
        _ senderEmail: String,
        _ subject: String,
        _ bodyText: String,
        bodyHTML: String? = nil,
        establishedDomain: String? = nil,
        domainAgeDays: Int? = nil,
        attachmentNames: [String] = []
    ) -> Self {
        Self(
            id: id,
            category: category,
            shouldWarn: false,
            senderName: senderName,
            senderEmail: senderEmail,
            subject: subject,
            bodyText: bodyText,
            bodyHTML: bodyHTML,
            establishedDomain: establishedDomain,
            domainAgeDays: domainAgeDays,
            attachmentNames: attachmentNames
        )
    }
}
