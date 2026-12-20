#if DEBUG
// SPDX-License-Identifier: MIT

// Supplies deterministic, in-memory mailbox fixtures for debug preview mode and SwiftUI
// development. Production engine selection never falls back to these values silently;
// no network, persistence, or account state is accessed here.

import Foundation

/// Groups realistic sample threads used by `PreviewSwiftMailEngine` and presentation tests.
///
/// Static fixtures keep visual development repeatable and exercise newsletters, priority
/// mail, Sent, Snoozed, Drafts, Spam, and empty-mailbox states without Gmail credentials.

enum PreviewData {
    static let userLabels: [GmailLabel] = [
        GmailLabel(id: "Label_Projects", name: "Projects", colorHex: "#efa093", unreadThreadCount: 3),
        GmailLabel(id: "Label_Receipts", name: "Receipts", colorHex: "#ffbc6b", unreadThreadCount: 25),
        GmailLabel(id: "Label_UserFeedback", name: "User feedback", colorHex: "#a4c2f4", unreadThreadCount: 36),
        GmailLabel(id: "Label_Legal", name: "Legal", colorHex: "#68dfa9", unreadThreadCount: 3),
        GmailLabel(id: "Label_Team", name: "Team", colorHex: "#d0bcf1", unreadThreadCount: 16),
        GmailLabel(id: "Label_Wedding", name: "Wedding", colorHex: "#89d3b2", unreadThreadCount: 1),
        GmailLabel(id: "Label_Notifications", name: "Notifications", colorHex: "#c2c2c2", unreadThreadCount: 0),
        GmailLabel(id: "Label_Newsletters", name: "Newsletters", colorHex: "#f2c960", unreadThreadCount: 0),
        GmailLabel(id: "Label_Calendar", name: "Calendar", colorHex: "#98d7e4", unreadThreadCount: 0),
    ]

    static let htmlStressThreads: [MailThread] = [
        htmlStressThread(
            id: "html-newsletter",
            sender: "HTML Lab",
            senderEmail: "editorial@html-lab.test",
            subject: "HTML Lab · Responsive editorial newsletter",
            snippet: "Nested presentation tables, fluid cards, media queries, gradients, and dark-mode overrides.",
            minutesAgo: 2,
            bodyHTML: responsiveNewsletterHTML,
            userLabelIDs: ["Label_Newsletters"]
        ),
        htmlStressThread(
            id: "html-receipt",
            sender: "HTML Lab",
            senderEmail: "receipts@html-lab.test",
            subject: "HTML Lab · Dense receipt and fulfillment timeline",
            snippet: "A transactional layout with nested totals, long identifiers, progress states, and responsive columns.",
            minutesAgo: 4,
            bodyHTML: transactionalReceiptHTML,
            attachmentNames: ["invoice-9481.pdf"],
            userLabelIDs: ["Label_Receipts"]
        ),
        htmlStressThread(
            id: "html-dashboard",
            sender: "HTML Lab",
            senderEmail: "metrics@html-lab.test",
            subject: "HTML Lab · CSS grid dashboard",
            snippet: "Modern Grid and Flexbox, custom properties, clamp typography, badges, and wide data tables.",
            minutesAgo: 6,
            bodyHTML: dashboardHTML,
            userLabelIDs: ["Label_UserFeedback"]
        ),
        htmlStressThread(
            id: "html-international",
            sender: "HTML Lab",
            senderEmail: "world@html-lab.test",
            subject: "HTML Lab · RTL, CJK, emoji, and overflow",
            snippet: "Mixed writing directions, multilingual typography, code blocks, emoji, and hostile-width content.",
            minutesAgo: 8,
            bodyHTML: internationalHTML,
            userLabelIDs: ["Label_Team"]
        ),
        htmlStressThread(
            id: "html-quote-chain",
            sender: "Rowan Ellis",
            senderEmail: "rowan@html-lab.test",
            subject: "HTML Lab · Deep quoted conversation",
            snippet: "Three real thread messages plus Gmail, Outlook, and forwarded-message quote structures.",
            minutesAgo: 10,
            bodyHTML: quoteChainLatestHTML,
            messageCount: 4,
            participantNames: ["Rowan Ellis", "me", "Mina Park"],
            userLabelIDs: ["Label_UserFeedback", "Label_Team", "Label_Legal"]
        ),
        htmlStressThread(
            id: "html-layout-stress",
            sender: "HTML Lab",
            senderEmail: "layout@html-lab.test",
            subject: "HTML Lab · Oversized campaign layout",
            snippet: "A fixed-width campaign, tall sections, local data images, logical CSS, and aggressive edge geometry.",
            minutesAgo: 12,
            bodyHTML: oversizedCampaignHTML,
            userLabelIDs: ["Label_Legal"]
        ),
    ]

    static let htmlStressThreadIDs = htmlStressThreads.map(\.id)

    static let conversationStressThreadID = "launch-room-marathon"

    static let conversationStressThreads: [MailThread] = [
        MailThread(
            id: conversationStressThreadID,
            sender: longConversationMessages.last?.senderName ?? "Launch room",
            senderEmail: longConversationMessages.last?.senderEmail ?? "maya@northstar.example",
            subject: "Launch room · Final week coordination",
            snippet: "Thirty-six messages, eight people, rich formatting, quotes, and files spread across the conversation.",
            dateLabel: "",
            categories: ["Priority"],
            avatarText: "L",
            isUnread: true,
            bodyPreview: "Thirty-six messages, eight people, rich formatting, quotes, and files spread across the conversation.",
            bodyHTML: longConversationMessages.last?.bodyHTML ?? "",
            date: longConversationMessages.last.map {
                Date(timeIntervalSince1970: TimeInterval($0.timestamp))
            },
            messageCount: longConversationMessages.count,
            participantNames: ["Maya", "me", "Jonah", "Priya", "Sophie", "Clara", "Sarah", "Daniel"],
            attachmentNames: longConversationAttachmentSpecs.map(\.filename),
            labelIDs: ["IMPORTANT"]
        ),
    ]

    #if SWIFTMAIL_GOLDENS
    static let referenceDate = Date(timeIntervalSince1970: 1_735_732_800)
    #else
    static let referenceDate = Date()
    #endif

    static func thread(id: MailThread.ID) -> MailThread? {
        for mailbox in Mailbox.allCases {
            if let thread = threads(for: mailbox).first(where: { $0.id == id }) {
                return thread
            }
        }
        return nil
    }

    static func messages(for threadID: MailThread.ID) -> [MailMessage] {
        guard let thread = thread(id: threadID) else { return [] }
        if threadID == "html-quote-chain" {
            return quoteChainMessages
        }
        if threadID == conversationStressThreadID {
            return longConversationMessages
        }
        return [
            MailMessage(
                id: thread.id,
                threadID: thread.id,
                senderName: thread.sender,
                senderEmail: thread.senderEmail,
                subject: thread.subject,
                timestamp: Int64((thread.date ?? referenceDate).timeIntervalSince1970),
                bodyHTML: thread.bodyHTML,
                bodyText: thread.bodyPreview,
                rfcMessageID: "<\(thread.id)@html-lab.test>",
                recipients: [
                        MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                ]
            )
        ]
    }

    static func attachments(for messageID: MailMessage.ID) -> [MessageAttachment] {
        longConversationAttachmentSpecs
            .filter { $0.messageID == messageID }
            .map(\.attachment)
    }

    static func attachmentData(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID
    ) -> Data? {
        longConversationAttachmentSpecs.first {
            $0.messageID == messageID && $0.id == attachmentID
        }?.data
    }

    private static func htmlStressThread(
        id: String,
        sender: String,
        senderEmail: String,
        subject: String,
        snippet: String,
        minutesAgo: TimeInterval,
        bodyHTML: String,
        attachmentNames: [String] = [],
        messageCount: Int = 1,
        participantNames: [String] = [],
        userLabelIDs: [GmailLabel.ID] = []
    ) -> MailThread {
        MailThread(
            id: id,
            sender: sender,
            senderEmail: senderEmail,
            subject: subject,
            snippet: snippet,
            dateLabel: "",
            categories: ["Updates"],
            avatarText: String(sender.prefix(1)),
            isUnread: true,
            bodyPreview: snippet,
            bodyHTML: MailHTMLSanitizer.sanitize(bodyHTML),
            date: referenceDate.addingTimeInterval(-minutesAgo * 60),
            messageCount: messageCount,
            participantNames: participantNames,
            attachmentNames: attachmentNames,
            labelIDs: gmailLabelIDs(for: ["Updates"]) + userLabelIDs
        )
    }

    static func heroThread(
        id: String,
        sender: String,
        senderEmail: String,
        subject: String,
        snippet: String,
        hoursAgo: TimeInterval,
        categories: [String],
        isUnread: Bool,
        messageCount: Int = 1,
        attachmentNames: [String] = [],
        userLabelIDs: [GmailLabel.ID] = []
    ) -> MailThread {
        MailThread(
            id: id,
            sender: sender,
            senderEmail: senderEmail,
            subject: subject,
            snippet: snippet,
            dateLabel: "",
            categories: categories,
            avatarText: String(sender.prefix(1)),
            isUnread: isUnread,
            bodyPreview: snippet,
            bodyHTML: """
            <article>
              <p>\(snippet)</p>
              \(id == "hero-1" ? """
              <p>Can you take a look at the two items below before the team meets tomorrow?</p>
              <ul><li><strong>Timing.</strong> We can open the waitlist at 9 AM or wait for the announcement at noon.</li>
              <li><strong>Artwork.</strong> I’d use the dark version on the homepage and the light one in the newsletter.</li></ul>
              <p>I’ll send the final copy to Priya once we’ve decided.</p>
              <p>Thanks,<br>Maya</p>
              """ : "")
              <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
            </article>
            """,
            date: referenceDate.addingTimeInterval(-hoursAgo * 60 * 60),
            messageCount: messageCount,
            attachmentNames: attachmentNames,
            labelIDs: gmailLabelIDs(for: categories) + userLabelIDs
        )
    }

    private static func gmailLabelIDs(for categories: [String]) -> [String] {
        categories.compactMap { category in
            switch category {
            case "Priority": "IMPORTANT"
            case "Social": "CATEGORY_SOCIAL"
            case "Promotions": "CATEGORY_PROMOTIONS"
            case "Updates": "CATEGORY_UPDATES"
            case "Forums": "CATEGORY_FORUMS"
            default: nil
            }
        }
    }
}
#endif
