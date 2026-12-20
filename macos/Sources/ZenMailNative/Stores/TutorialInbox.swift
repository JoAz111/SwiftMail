// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    static var now: Date { Date() }

    static var initialTutorialThreads: [MailThread] {
        [
            tutorialThread(
                id: "tut-amazon",
                sender: "Amazon",
                email: "shipment-tracking@amazon.com",
                subject: "Your order has been delivered",
                snippet: "Your package was delivered to your front door.",
                hoursAgo: 4,
                unread: true,
                categories: ["Updates"]
            ),
            tutorialThread(
                id: "tut-sarah",
                sender: "Sarah Chen",
                email: "sarah@example.com",
                subject: "Quick question about this weekend",
                snippet: "Hey! Are we still on for Saturday?",
                hoursAgo: 2,
                unread: true,
                messageCount: 1,
                categories: ["Priority"]
            ),
            tutorialThread(
                id: "tut-uber",
                sender: "Uber Eats",
                email: "receipts@uber.com",
                subject: "Your receipt from last night",
                snippet: "Thanks for your order. Here's your receipt.",
                hoursAgo: 8,
                unread: false,
                categories: ["Updates"]
            ),
            tutorialThread(
                id: "tut-airbnb",
                sender: "Airbnb",
                email: "explore@airbnb.com",
                subject: "Start planning your next trip",
                snippet: "Explore new destinations and places to stay.",
                hoursAgo: 12,
                unread: false,
                categories: ["Promotions"]
            ),
        ]
    }

    static var billThread: MailThread {
        tutorialThread(
            id: "tut-bill",
            sender: "Chase",
            email: "no-reply@chase.com",
            subject: "Your statement is ready",
            snippet: "Minimum payment of $42.18 due May 21.",
            hoursAgo: 0,
            unread: true,
            categories: ["Finance"]
        )
    }

    static var initialTutorialMessages: [MailThread.ID: [MailMessage]] {
        [
            "tut-amazon": [
                tutorialMessage(
                    id: "msg-amazon-1",
                    threadID: "tut-amazon",
                    sender: "Amazon",
                    email: "shipment-tracking@amazon.com",
                    subject: "Your order has been delivered",
                    body: "<p>Your package was delivered to your front door. No action needed.</p>"
                ),
            ],
            "tut-sarah": [
                tutorialMessage(
                    id: "msg-sarah-1",
                    threadID: "tut-sarah",
                    sender: "Sarah Chen",
                    email: "sarah@example.com",
                    subject: "Quick question about this weekend",
                    body: "<p>Hey! Are we still on for Saturday? Let me know if the plan changed.</p>"
                ),
            ],
            "tut-uber": [
                tutorialMessage(
                    id: "msg-uber-1",
                    threadID: "tut-uber",
                    sender: "Uber Eats",
                    email: "receipts@uber.com",
                    subject: "Your receipt from last night",
                    body: "<p>Thanks for your order. Your receipt is ready.</p>"
                ),
            ],
            "tut-airbnb": [
                tutorialMessage(
                    id: "msg-airbnb-1",
                    threadID: "tut-airbnb",
                    sender: "Airbnb",
                    email: "explore@airbnb.com",
                    subject: "Start planning your next trip",
                    body: "<p>Explore new destinations and find the perfect place to stay.</p>"
                ),
            ],
            "tut-bill": [
                tutorialMessage(
                    id: "msg-bill-1",
                    threadID: "tut-bill",
                    sender: "Chase",
                    email: "no-reply@chase.com",
                    subject: "Your statement is ready",
                    body: "<p>Your March statement is now available. Minimum payment of $42.18 is due May 21.</p>"
                ),
            ],
        ]
    }

    static var sarahReply: MailMessage {
        tutorialMessage(
            id: "msg-sarah-2",
            threadID: "tut-sarah",
            sender: "Sarah Chen",
            email: "sarah@example.com",
            subject: "Quick question about this weekend",
            body: "<p>Great, thanks. Alex may join too, so reply-all if that works.</p>"
        )
    }

    private static func tutorialThread(
        id: String,
        sender: String,
        email: String,
        subject: String,
        snippet: String,
        hoursAgo: Int,
        unread: Bool,
        messageCount: Int = 1,
        categories: [String] = []
    ) -> MailThread {
        let date = now.addingTimeInterval(TimeInterval(-hoursAgo * 3_600))
        return MailThread(
            id: id,
            sender: sender,
            senderEmail: email,
            subject: subject,
            snippet: snippet,
            dateLabel: "",
            categories: categories,
            avatarText: String(sender.prefix(1)),
            isUnread: unread,
            bodyPreview: snippet,
            bodyHTML: "",
            date: date,
            messageCount: messageCount
        )
    }

    private static func tutorialMessage(
        id: String,
        threadID: String,
        sender: String,
        email: String,
        subject: String,
        body: String
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadID: threadID,
            senderName: sender,
            senderEmail: email,
            subject: subject,
            timestamp: Int64(Date().timeIntervalSince1970),
            bodyHTML: body,
            bodyText: nil,
            recipients: [MessageRecipient(name: "You", email: "you@swiftmail.example", kind: "to")]
        )
    }

    // MARK: Full-mailbox search
}
