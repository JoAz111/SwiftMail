import Foundation

/// Deterministic, provider-neutral classification for the compact companion
/// Inbox. Provider labels are optional evidence; callers never expose them as
/// user-facing categories.
public enum MailCategoryClassifier {
    public static func classify(
        senderName: String,
        senderEmail: String? = nil,
        subject: String,
        preview: String = "",
        body: String = "",
        labels: [String] = [],
        hasListUnsubscribe: Bool = false
    ) -> MailCategory {
        let normalizedLabels = Set(
            labels.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            }
        )
        let sender = normalized(
            [senderName, senderEmail ?? ""].joined(separator: " ")
        )
        let content = normalized(
            [subject, preview, body].joined(separator: " ")
        )

        if !normalizedLabels.isDisjoint(with: ["IMPORTANT", "STARRED"]) {
            return .priority
        }

        if containsAny(content, transactionTerms) {
            return .transactions
        }

        if normalizedLabels.contains("CATEGORY_PROMOTIONS")
            || containsAny(content, promotionTerms)
        {
            return .promotions
        }

        if hasListUnsubscribe
            || containsAny(content, newsletterTerms)
            || containsAny(sender, newsletterSenderTerms)
        {
            return .newsletters
        }

        if containsAny(sender, automatedSenderTerms)
            || containsAny(content, notificationTerms)
        {
            return .notifications
        }

        if normalizedLabels.contains("CATEGORY_PERSONAL")
            || looksLikePersonalSender(name: senderName, email: senderEmail)
        {
            return .personal
        }

        return .other
    }

    private static let transactionTerms = [
        " order confirmation",
        "order confirmed",
        "your order",
        "purchase confirmation",
        "payment received",
        "payment confirmation",
        "payment failed",
        "receipt",
        "invoice",
        "billing statement",
        "shipping update",
        "shipped",
        "out for delivery",
        "delivered",
        "refund",
        "subscription renewed",
        "reservation confirmed",
        "booking confirmation",
    ]

    private static let promotionTerms = [
        " sale ",
        "sale starts",
        "sale just",
        "discount",
        "coupon",
        "promo code",
        "special offer",
        "member pricing",
        "pricing ends",
        "limited-time offer",
        "limited time offer",
        "flight deals",
        "new deals",
        "save up to",
        "% off",
        "clearance",
    ]

    private static let newsletterTerms = [
        " newsletter",
        "weekly digest",
        "daily digest",
        "monthly digest",
        "weekly roundup",
        "this week in",
        "top stories",
        "read online",
    ]

    private static let newsletterSenderTerms = [
        "newsletter",
        "digest",
        "editorial",
    ]

    private static let automatedSenderTerms = [
        "no-reply",
        "noreply",
        "do-not-reply",
        "donotreply",
        "notifications@",
        "notification@",
        "alerts@",
        "updates@",
        "system@",
    ]

    private static let notificationTerms = [
        "new sign-in",
        "security alert",
        "password reset",
        "verify your",
        "verification code",
        "one-time code",
        "account activity",
        "mentioned you",
        "commented on",
        "assigned to you",
        "form submission",
        "status update",
        "reminder",
    ]

    private static func normalized(_ value: String) -> String {
        " "
            + value
                .folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")
                )
                .lowercased()
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            + " "
    }

    private static func containsAny(
        _ value: String,
        _ terms: [String]
    ) -> Bool {
        terms.contains { value.contains($0) }
    }

    private static func looksLikePersonalSender(
        name: String,
        email: String?
    ) -> Bool {
        let normalizedName = name.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !normalizedName.isEmpty else {
            return false
        }

        let normalizedEmail = (email ?? "").lowercased()
        guard !containsAny(
            normalizedEmail,
            automatedSenderTerms + [
                "support@",
                "help@",
                "team@",
                "marketing@",
                "offers@",
                "news@",
            ]
        ) else {
            return false
        }

        let words = normalizedName.split(whereSeparator: \.isWhitespace)
        guard (1...3).contains(words.count) else {
            return false
        }

        return words.allSatisfy { word in
            word.first?.isLetter == true
                && word.contains(where: \.isLetter)
        }
    }
}
