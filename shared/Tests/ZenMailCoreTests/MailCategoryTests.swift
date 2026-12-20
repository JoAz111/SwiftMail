import Foundation
import Testing
@testable import ZenMailCore

@Suite("ZenMail split classification")
struct MailCategoryTests {
    @Test("Category and split titles round trip through Codable")
    func categoryWireRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for category in MailCategory.allCases {
            #expect(
                try decoder.decode(
                    MailCategory.self,
                    from: encoder.encode(category)
                ) == category
            )
            #expect(!category.title.isEmpty)
        }

        for split in InboxSplit.allCases {
            #expect(
                try decoder.decode(
                    InboxSplit.self,
                    from: encoder.encode(split)
                ) == split
            )
            #expect(!split.title.isEmpty)
        }
    }

    @Test("Priority evidence wins every lower-attention rule")
    func priorityWins() {
        let result = MailCategoryClassifier.classify(
            senderName: "North Coast Goods",
            senderEmail: "members@northcoast.example",
            subject: "Your invoice and a limited-time sale",
            labels: ["CATEGORY_PROMOTIONS", "important"],
            hasListUnsubscribe: true
        )

        #expect(result == .priority)
    }

    @Test("Transactional intent wins over promotional evidence")
    func transactionWinsPromotion() {
        let result = MailCategoryClassifier.classify(
            senderName: "ParcelPost",
            senderEmail: "tracking@parcelpost.example",
            subject: "Your order confirmation",
            labels: ["CATEGORY_PROMOTIONS"]
        )

        #expect(result == .transactions)
    }

    @Test(
        "Promotion, newsletter, notification, personal, and other rules are exclusive",
        arguments: [
            (
                "A note for you",
                "offers@shop.example",
                false,
                ["CATEGORY_PROMOTIONS"],
                MailCategory.promotions
            ),
            (
                "Member pricing ends tonight",
                "offers@shop.example",
                false,
                [String](),
                MailCategory.promotions
            ),
            (
                "The weekly roundup",
                "editor@example.com",
                true,
                [String](),
                MailCategory.newsletters
            ),
            (
                "New sign-in to your account",
                "no-reply@service.example",
                false,
                [String](),
                MailCategory.notifications
            ),
            (
                "Dinner next Thursday?",
                "jordan@example.com",
                false,
                ["CATEGORY_PERSONAL"],
                MailCategory.personal
            ),
            (
                "Notes from the courtyard",
                "hello@cedar.example",
                false,
                ["CATEGORY_UPDATES"],
                MailCategory.other
            ),
        ]
    )
    func lowerAttentionRules(
        subject: String,
        senderEmail: String,
        hasListUnsubscribe: Bool,
        labels: [String],
        expected: MailCategory
    ) {
        let result = MailCategoryClassifier.classify(
            senderName: "The Cedar House Association",
            senderEmail: senderEmail,
            subject: subject,
            labels: labels,
            hasListUnsubscribe: hasListUnsubscribe
        )

        #expect(result == expected)
    }
}
