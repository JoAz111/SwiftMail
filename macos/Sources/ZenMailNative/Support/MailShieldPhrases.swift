// SPDX-License-Identifier: MIT

import Foundation

extension MailShieldAnalyzer {
    static let paymentChangePhrases = [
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
    static let paymentSafetyPhrases = [
        "are unchanged", "do not use", "don't use", "have not changed",
        "never ask", "remain unchanged",
    ]
    static let credentialTerms: Set<String> = [
        "account", "credentials", "login", "mfa", "password", "signin",
        "verification", "verify",
    ]
    static let credentialDirectives: Set<String> = [
        "authenticate", "confirm", "enter", "login", "provide", "reset", "signin",
        "unlock", "update", "validate", "verify",
    ]
    static let credentialSecretTerms: Set<String> = [
        "code", "credentials", "mfa", "otp", "passcode", "password", "pin",
    ]
    static let credentialSecretPhrases = [
        "one time code", "one-time code", "security code", "verification code",
    ]
    static let credentialSafetyPhrases = [
        "do not provide", "do not send", "do not share", "don't provide",
        "don't send", "don't share", "never ask you to", "never provide",
        "never send", "never share", "will not ask you to", "won't ask you to",
    ]
    static let credentialSecretDirectives: Set<String> = [
        "provide", "reply", "send", "share",
    ]
    static let giftCardDirectives: Set<String> = [
        "buy", "email", "get", "pick", "purchase", "scratch", "send", "share",
    ]
    static let payrollPhrases = [
        "direct deposit", "paycheck", "payroll", "salary payment",
    ]
    static let payrollDirectives: Set<String> = [
        "change", "direct", "move", "redirect", "replace", "send", "switch", "update",
    ]
    static let sensitiveDataPhrases = [
        "employee data", "employee records", "passport", "social security",
        "ssn", "tax forms", "tax records", "w 2", "w-2",
    ]
    static let sensitiveDataDirectives: Set<String> = [
        "attach", "email", "export", "provide", "reply", "send", "share", "upload",
    ]
    static let genericTaskPhrases = [
        "are you at your desk",
        "are you available",
        "can you handle something",
        "i need a quick favor",
        "i need you to handle something",
        "quick task for you",
        "take care of something for me",
    ]
    static let urgencyPhrases = [
        "act now", "as soon as possible", "asap", "before close", "before end of day",
        "immediately", "right away", "time sensitive", "today", "urgent",
        "within the hour",
    ]
    static let secrecyPhrases = [
        "between us", "do not call", "do not discuss", "don t tell", "don't tell",
        "keep confidential", "keep this private", "no need to check",
        "only communicate by email", "please be discreet",
    ]
    static let processBypassPhrases = [
        "approve later", "bypass approval", "exception to the process",
        "ignore the policy", "skip approval", "skip the usual process",
        "without approval", "without the usual paperwork",
    ]
    static let attachmentLurePhrases = [
        "enable content", "enable editing", "listen to the voicemail",
        "open the attached", "review the attached", "secure document",
        "view the document",
    ]
    static let negations: Set<String> = ["never", "no", "not", "without"]
    static let paymentIntentBoundaries = CharacterSet(charactersIn: ".!?;\n\r")
    static let credentialAdviceBoundaries = CharacterSet(
        charactersIn: ".,:;!?\n\r"
    )
    static let requestIntentBoundaries = CharacterSet(
        charactersIn: ".;!?\n\r"
    )
    static let comboSquatQualifiers = [
        "account", "auth", "billing", "invoice", "login", "mail", "pay", "payment",
        "portal", "secure", "security", "support", "verify",
    ]
    static let shortenedLinkDomains: Set<String> = [
        "bit.ly", "buff.ly", "cutt.ly", "is.gd", "ow.ly", "rebrand.ly", "t.co",
        "tiny.cc", "tinyurl.com",
    ]
    static let trustedIdentityDomains: Set<String> = [
        "apple.com", "duosecurity.com", "google.com", "microsoftonline.com",
        "okta.com",
    ]
    static let dangerousAttachmentExtensions: Set<String> = [
        "app", "bat", "cmd", "command", "com", "exe", "jar", "js", "jse", "lnk",
        "msi", "pkg", "ps1", "scr", "vbs", "vbe", "wsf",
    ]
    static let macroAttachmentExtensions: Set<String> = [
        "docm", "pptm", "xlsm", "xltm",
    ]
    static let webOrArchiveAttachmentExtensions: Set<String> = [
        "7z", "gz", "htm", "html", "img", "iso", "rar", "zip",
    ]
    static let activeOrWebAttachmentExtensions = dangerousAttachmentExtensions
        .union(webOrArchiveAttachmentExtensions)
        .union(macroAttachmentExtensions)
    static let documentLikeExtensions: Set<String> = [
        "csv", "doc", "docx", "jpg", "pdf", "png", "ppt", "pptx", "txt", "xls", "xlsx",
    ]
    static let protectedBrands: [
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
    static let urlExpression = try? NSRegularExpression(
        pattern: #"https?://[^\s<>"']+"#,
        options: [.caseInsensitive]
    )
    static let quotedHistoryExpression = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:from:\s|on\s.{0,160}\swrote:\s|-----original message-----)"#,
        options: [.caseInsensitive]
    )
}
