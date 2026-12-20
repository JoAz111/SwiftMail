#if DEBUG
// SPDX-License-Identifier: MIT

// Supplies deterministic, in-memory mailbox fixtures for debug preview mode and SwiftUI
// development. Production engine selection never falls back to these values silently;
// no network, persistence, or account state is accessed here.

import Foundation

/// Groups realistic sample threads used by `PreviewZenMailEngine` and presentation tests.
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

    static let threads: [MailThread] = htmlStressThreads + conversationStressThreads + [
        heroThread(
            id: "hero-1",
            sender: "Maya Chen",
            senderEmail: "maya@northstar.example",
            subject: "The launch plan is ready for Friday",
            snippet: "I tightened the final checklist and added the hero screenshots. Two decisions are highlighted for you.",
            hoursAgo: 0.35,
            categories: ["Priority"],
            isUnread: true,
            attachmentNames: ["SwiftMail launch plan.pdf"],
            userLabelIDs: ["Label_Projects"]
        ),
        heroThread(
            id: "hero-2",
            sender: "Linear",
            senderEmail: "notifications@linear.app",
            subject: "ZEN-247 moved to Ready for launch",
            snippet: "Maya moved Polish native onboarding layout from In Progress to Ready.",
            hoursAgo: 0.8,
            categories: ["Updates"],
            isUnread: true,
            userLabelIDs: ["Label_Notifications"]
        ),
        heroThread(
            id: "hero-3",
            sender: "Figma",
            senderEmail: "notifications@figma.com",
            subject: "Maya commented on Hero / Desktop",
            snippet: "“This framing feels much calmer. I’d ship this version.”",
            hoursAgo: 1.2,
            categories: ["Updates"],
            isUnread: true,
            messageCount: 2,
            userLabelIDs: ["Label_UserFeedback"]
        ),
        heroThread(
            id: "hero-4",
            sender: "Stripe",
            senderEmail: "support@stripe.com",
            subject: "Your June payout is on the way",
            snippet: "$8,420.16 is expected to arrive in your bank account tomorrow.",
            hoursAgo: 2.25,
            categories: ["Updates"],
            isUnread: false,
            userLabelIDs: ["Label_Receipts"]
        ),
        heroThread(
            id: "hero-5",
            sender: "Jonah Williams",
            senderEmail: "jonah@fieldwork.example",
            subject: "A cleaner pass on the onboarding motion",
            snippet: "Kept the rhythm, removed the visual noise, and exported the final desktop sequence.",
            hoursAgo: 3.1,
            categories: ["Priority"],
            isUnread: true,
            attachmentNames: ["onboarding-motion-v6.mov"],
            userLabelIDs: ["Label_Team"]
        ),
        heroThread(
            id: "hero-6",
            sender: "Daniel Brooks",
            senderEmail: "daniel@brooks.example",
            subject: "The new build feels dramatically faster",
            snippet: "The inbox is immediate now. I left two tiny notes on the keyboard flow.",
            hoursAgo: 3.8,
            categories: ["Priority"],
            isUnread: false
        ),
        heroThread(
            id: "hero-7",
            sender: "GitHub",
            senderEmail: "notifications@github.com",
            subject: "Review requested: polish native onboarding layout",
            snippet: "Maya requested your review on 3 files in example/swiftmail.",
            hoursAgo: 4.2,
            categories: ["Updates"],
            isUnread: false,
            messageCount: 3
        ),
        heroThread(
            id: "hero-8",
            sender: "Notion",
            senderEmail: "team@notion.so",
            subject: "Q3 launch room — 6 updates",
            snippet: "The launch checklist, press notes, and customer FAQ were updated.",
            hoursAgo: 5,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-9",
            sender: "Wise",
            senderEmail: "updates@wise.com",
            subject: "Your transfer arrived",
            snippet: "Your transfer of £2,400 has arrived in the recipient’s account.",
            hoursAgo: 6.4,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-10",
            sender: "Priya Raman",
            senderEmail: "priya@raman.example",
            subject: "Quick thought on the hero headline",
            snippet: "The shorter version reads faster and makes the product feel more confident.",
            hoursAgo: 8.2,
            categories: ["Priority"],
            isUnread: true
        ),
        heroThread(
            id: "hero-11",
            sender: "Airbnb",
            senderEmail: "reservations@airbnb.com",
            subject: "Your Lisbon stay is confirmed",
            snippet: "You’re all set for September 14–19. Your host Ana sent a welcome note.",
            hoursAgo: 9.5,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-12",
            sender: "Dropbox",
            senderEmail: "no-reply@dropbox.com",
            subject: "Maya shared “Launch Assets” with you",
            snippet: "The folder contains the final app screenshots, wordmark, and press kit.",
            hoursAgo: 11.7,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-13",
            sender: "Slack",
            senderEmail: "team@slack.com",
            subject: "3 new messages in #launch",
            snippet: "Jonah: Final assets are in. Priya: Copy is approved. Maya: Ship it.",
            hoursAgo: 13.5,
            categories: ["Updates"],
            isUnread: true,
            messageCount: 4
        ),
        heroThread(
            id: "hero-14",
            sender: "Sophie Laurent",
            senderEmail: "sophie@atelier-lune.example",
            subject: "Friday dinner?",
            snippet: "I found a quiet place near the canal. Does 8:00 work for you?",
            hoursAgo: 25,
            categories: [],
            isUnread: true
        ),
        heroThread(
            id: "hero-15",
            sender: "The Economist",
            senderEmail: "newsletters@economist.com",
            subject: "The world this week",
            snippet: "Our editors’ selection of the stories that shaped the past seven days.",
            hoursAgo: 27,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-16",
            sender: "Studio Newsletter",
            senderEmail: "studio@notes.example",
            subject: "The new shape of product work",
            snippet: "How small teams are using agents to tighten the loop from idea to shipped product.",
            hoursAgo: 29,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-17",
            sender: "Spotify",
            senderEmail: "no-reply@spotify.com",
            subject: "Your Release Radar is ready",
            snippet: "Fresh music from artists you follow, selected for your Friday.",
            hoursAgo: 31,
            categories: ["Promotions"],
            isUnread: false
        ),
        heroThread(
            id: "hero-18",
            sender: "Cal.com",
            senderEmail: "notifications@cal.com",
            subject: "New booking: Leo Martin — product walkthrough",
            snippet: "Thursday at 4:30 PM · 30 minutes · Google Meet",
            hoursAgo: 34,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-19",
            sender: "Vercel",
            senderEmail: "ship@vercel.com",
            subject: "Production deployment is ready",
            snippet: "example.com deployed successfully from main in 38 seconds.",
            hoursAgo: 38,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-20",
            sender: "Clara Silva",
            senderEmail: "clara@silva.example",
            subject: "The new portraits are ready",
            snippet: "I included the natural-light selects and a tighter crop for the team page.",
            hoursAgo: 42,
            categories: ["Priority"],
            isUnread: true,
            attachmentNames: ["portrait-selects.zip", "contact-sheet.pdf"]
        ),
        heroThread(
            id: "hero-21",
            sender: "Shopify",
            senderEmail: "no-reply@shopify.com",
            subject: "You made a sale",
            snippet: "Order #1048 is paid and ready to fulfill.",
            hoursAgo: 47,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-22",
            sender: "OpenAI",
            senderEmail: "team@openai.com",
            subject: "Your weekly Codex activity",
            snippet: "A concise summary of the tasks completed across your repositories this week.",
            hoursAgo: 51,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-23",
            sender: "Apple Developer",
            senderEmail: "developer@insideapple.apple.com",
            subject: "Your notarization succeeded",
            snippet: "SwiftMail 0.9.8 was accepted and is ready for distribution.",
            hoursAgo: 55,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-24",
            sender: "Flighty",
            senderEmail: "team@flighty.app",
            subject: "Your flight to London is on time",
            snippet: "BA164 departs at 4:20 PM from Terminal 3. Boarding begins at 3:35 PM.",
            hoursAgo: 62,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-25",
            sender: "Arc",
            senderEmail: "hello@arc.net",
            subject: "A calmer way to browse",
            snippet: "A few small improvements to spaces, tabs, and the command bar.",
            hoursAgo: 69,
            categories: ["Promotions"],
            isUnread: false
        ),
        heroThread(
            id: "hero-26",
            sender: "City Library",
            senderEmail: "holds@library.example",
            subject: "Your book is ready for pickup",
            snippet: "The library will hold your book at the front desk through next Friday.",
            hoursAgo: 76,
            categories: ["Updates"],
            isUnread: false
        ),
        heroThread(
            id: "hero-27",
            sender: "Fathom",
            senderEmail: "no-reply@fathom.video",
            subject: "Meeting summary: launch readiness",
            snippet: "Decisions, action items, and the two moments you marked during the call.",
            hoursAgo: 82,
            categories: ["Updates"],
            isUnread: false,
            attachmentNames: ["launch-readiness-summary.pdf"]
        ),
        heroThread(
            id: "hero-28",
            sender: "Sarah Chen",
            senderEmail: "sarah@chen.example",
            subject: "Sunday at 11?",
            snippet: "Coffee first, then the market? I’ll bring the book I mentioned.",
            hoursAgo: 91,
            categories: [],
            isUnread: false
        ),
        heroThread(
            id: "hero-29",
            sender: "Monocle",
            senderEmail: "newsletters@monocle.com",
            subject: "The Monocle Minute",
            snippet: "Design, business, and culture stories worth carrying into the weekend.",
            hoursAgo: 100,
            categories: ["Updates"],
            isUnread: false
        )
    ] + denseInboxThreads

    #if ZENMAIL_GOLDENS
    static let referenceDate = Date(timeIntervalSince1970: 1_735_732_800)
    #else
    private static let referenceDate = Date()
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

    private static func heroThread(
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
              <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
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

    private struct ConversationParticipant {
        let name: String
        let firstName: String
        let email: String
    }

    private struct PreviewAttachmentSpec {
        let messageID: MailMessage.ID
        let id: MessageAttachment.ID
        let filename: String
        let mimeType: String
        let data: Data

        var attachment: MessageAttachment {
            MessageAttachment(
                id: id,
                messageID: messageID,
                filename: filename,
                mimeType: mimeType,
                sizeBytes: Int64(data.count)
            )
        }
    }

    private struct DenseInboxSeed {
        let sender: String
        let email: String
        let subject: String
        let snippet: String
        let categories: [String]
        let labelID: String?
        let attachment: String?
    }

    private static let longConversationParticipants: [ConversationParticipant] = [
        .init(name: "Maya Chen", firstName: "Maya", email: "maya@northstar.example"),
        .init(name: "Demo User", firstName: "me", email: PreviewMailState.accountEmail),
        .init(name: "Jonah Williams", firstName: "Jonah", email: "jonah@fieldwork.example"),
        .init(name: "Priya Raman", firstName: "Priya", email: "priya@raman.example"),
        .init(name: "Sophie Laurent", firstName: "Sophie", email: "sophie@atelier-lune.example"),
        .init(name: "Clara Silva", firstName: "Clara", email: "clara@silva.example"),
        .init(name: "Sarah Chen", firstName: "Sarah", email: "sarah@chen.example"),
        .init(name: "Daniel Brooks", firstName: "Daniel", email: "daniel@brooks.example"),
    ]

    private static let longConversationMessages: [MailMessage] = (0..<36).map { index in
        let participant = longConversationParticipants[index % longConversationParticipants.count]
        let messageID = "\(conversationStressThreadID)-\(index + 1)"
        let previousID = index > 0
            ? "<\(conversationStressThreadID)-\(index)@preview.swiftmail.example>"
            : nil
        let recipients: [MessageRecipient]
        if participant.email == PreviewMailState.accountEmail {
            recipients = [
                MessageRecipient(name: "Maya Chen", email: "maya@northstar.example", kind: "to"),
                MessageRecipient(name: "Priya Raman", email: "priya@raman.example", kind: "cc"),
                MessageRecipient(name: "Jonah Williams", email: "jonah@fieldwork.example", kind: "cc"),
            ]
        } else {
            let firstCC = longConversationParticipants[(index + 2) % longConversationParticipants.count]
            let secondCC = longConversationParticipants[(index + 5) % longConversationParticipants.count]
            recipients = [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: firstCC.name, email: firstCC.email, kind: "cc"),
                MessageRecipient(name: secondCC.name, email: secondCC.email, kind: "cc"),
            ].filter { $0.email != participant.email }
        }
        let content = longConversationContent(index: index, participant: participant)
        return MailMessage(
            id: messageID,
            threadID: conversationStressThreadID,
            senderName: participant.name,
            senderEmail: participant.email,
            subject: index == 0
                ? "Launch room · Final week coordination"
                : "Re: Launch room · Final week coordination",
            timestamp: Int64(
                referenceDate.addingTimeInterval(
                    -TimeInterval(20 + ((35 - index) * 52)) * 60
                ).timeIntervalSince1970
            ),
            bodyHTML: MailHTMLSanitizer.sanitize(content.html),
            bodyText: content.text,
            rfcMessageID: "<\(messageID)@preview.swiftmail.example>",
            inReplyTo: previousID,
            references: (0..<index).map {
                "<\(conversationStressThreadID)-\($0 + 1)@preview.swiftmail.example>"
            },
            gmailMessageID: messageID,
            recipients: recipients
        )
    }

    private static let longConversationAttachmentSpecs: [PreviewAttachmentSpec] = [
        previewAttachment(2, "launch-brief-v12.pdf", "application/pdf", "%PDF-1.4\nPreview launch brief\n%%EOF"),
        previewAttachment(5, "copy-matrix.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "Preview workbook: surface, owner, status"),
        previewAttachment(8, "onboarding-cut-v8.mov", "video/quicktime", "Preview movie placeholder"),
        previewAttachment(11, "hero-desktop@2x.png", "image/png", "Preview image placeholder"),
        previewAttachment(11, "hero-mobile@2x.png", "image/png", "Preview image placeholder"),
        previewAttachment(14, "design-source.fig", "application/octet-stream", "Preview design source"),
        previewAttachment(17, "press-assets-final.zip", "application/zip", "Preview archive placeholder"),
        previewAttachment(20, "launch-readiness.ics", "text/calendar", previewCalendarSource),
        previewAttachment(23, "localization-status.csv", "text/csv", "locale,status,owner\nen-GB,ready,Maya\nhe,review,Sarah\nja,ready,Priya\n"),
        previewAttachment(26, "performance-snapshot.json", "application/json", "{\"coldOpenMs\":18,\"cachedOpenMs\":7,\"droppedFrames\":0}"),
        previewAttachment(29, "release-checklist.md", "text/markdown", "# Release checklist\n- [x] Screenshots\n- [x] Copy\n- [ ] Final sign-off\n"),
        previewAttachment(31, "notarization-output.log", "text/plain", "status: accepted\nstaple: pending\n"),
        previewAttachment(33, "partner-brief.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "Preview document placeholder"),
        previewAttachment(34, "launch-deck.key", "application/vnd.apple.keynote", "Preview presentation placeholder"),
        previewAttachment(35, "final-approvals.txt", "text/plain", "Maya: approved\nJonah: approved\nPriya: approved\n"),
    ]

    private static func previewAttachment(
        _ messageNumber: Int,
        _ filename: String,
        _ mimeType: String,
        _ contents: String
    ) -> PreviewAttachmentSpec {
        let messageID = "\(conversationStressThreadID)-\(messageNumber)"
        return PreviewAttachmentSpec(
            messageID: messageID,
            id: "\(messageID)-attachment-\(filename)",
            filename: filename,
            mimeType: mimeType,
            data: Data(contents.utf8)
        )
    }

    private static func longConversationContent(
        index: Int,
        participant: ConversationParticipant
    ) -> (html: String, text: String) {
        let number = index + 1
        if number == 36 {
            return ("""
            <p>Hi everyone,</p>
            <p>We’re all set for Friday. I’ve got the approvals from Maya and Jonah, and Clara just sent the final screenshots.</p>
            <p><strong>Here’s the plan for the morning</strong></p>
            <ul><li>9:00 · Maya opens the waitlist.</li><li>9:30 · I’ll check the first few signups with Daniel.</li>
            <li>10:00 · Clara publishes the announcement.</li></ul>
            <p>Can someone stay on support until noon? I’ll take the afternoon shift.</p>
            <p>Thanks for getting this over the line!<br>Priya</p>
            """, "We’re all set for Friday. Can someone stay on support until noon?")
        }
        let text = [
            "Here is the latest state across owners. Please reply if anything moved overnight.",
            "The copy pass is done. I shortened the empty state and checked the keyboard hints.",
            "I replied beneath the exact decision that changed.",
            "The build finished. I’ve included the output below.",
            "בדיקת פריסה · 長いスレッドでも自然な改行と読みやすい余白を保ちます。",
            "Meeting notes · Keep replies in the conversation. Due today at 17:00.",
            "Forwarding the final approval so it stays visible in context.",
            "The new build opens in 18 ms. I’ve attached the latest numbers.",
            "Attached is the latest working file, including the new artwork."
        ][index % 9]
        let body: String
        switch index % 9 {
        case 0:
            body = """
            <h2>Launch checkpoint \(number)</h2>
            <p>Here is the latest state across owners. Please reply inline if anything moved overnight.</p>
            <table class="status-table"><tr><th>Surface</th><th>Owner</th><th>Status</th></tr>
              <tr><td>Inbox</td><td>Maya</td><td>Ready</td></tr>
              <tr><td>Reply flow</td><td>Jonah</td><td>Review</td></tr>
              <tr><td>Settings</td><td>Priya</td><td>Ready</td></tr>
            </table>
            """
        case 1:
            body = """
            <p><strong>Quick update:</strong> the copy pass is done.</p>
            <ul><li>Shortened the empty state</li><li>Checked truncation at narrow widths</li><li>Kept keyboard hints visible</li></ul>
            <p>Long token test: <code>release_candidate_2026_07_27_BUILD_000000000000000\(number)</code></p>
            """
        case 2:
            body = """
            <p>I replied beneath the exact decision that changed.</p>
            <div class="gmail_quote"><div>On 27 Jul 2026, Maya wrote:</div>
              <blockquote type="cite">Can we keep the conversation readable once it reaches dozens of replies?</blockquote>
            </div>
            """
        case 3:
            body = """
            <h3>Build output</h3>
            <pre><code>suite: preview-mailbox
            messages: 36
            attachments: 15
            iteration: \(number)
            status: passing</code></pre>
            """
        case 4:
            body = """
            <div dir="rtl" lang="he"><h3>בדיקת פריסה</h3><p>ההודעה הזו בודקת טקסט מימין לשמאל, מספרים 12345 ושמות קבצים ארוכים.</p></div>
            <p lang="ja">長いスレッドでも自然な改行と読みやすい余白を保ちます。🚀 ✅ 🧑🏽‍💻</p>
            """
        case 5:
            body = """
            <h3>Meeting notes · \(number)</h3>
            <table><tr><td><strong>Decision</strong></td><td>Keep the reply in the conversation flow</td></tr>
              <tr><td><strong>Owner</strong></td><td>\(participant.name)</td></tr>
              <tr><td><strong>Due</strong></td><td>Today, 17:00</td></tr>
            </table>
            """
        case 6:
            body = """
            <p>Forwarding the final approval so it stays visible in context.</p>
            <div id="divRplyFwdMsg"><hr><b>From:</b> Launch Review<br><b>Sent:</b> Sunday, July 27, 2026<br><b>Subject:</b> Final approval</div>
            <blockquote><p>Approved with the two spacing notes resolved.</p></blockquote>
            """
        case 7:
            body = """
            <div class="metric-grid"><div><small>OPEN</small><strong>18ms</strong></div><div><small>ROWS</small><strong>68</strong></div><div><small>DROPS</small><strong>0</strong></div></div>
            <p>Everything is ready on my end. I’ve attached the final approvals.</p>
            """
        default:
            body = """
            <p>Attached is the latest working file. This message also includes a local inline image:</p>
            <img alt="Local one-pixel rendering fixture" width="48" height="48" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL6WQAAAABJRU5ErkJggg==">
            <p>Nothing in this fixture requires a network request.</p>
            """
        }
        return (
            html: """
            <style>
              .conversation-mail { max-width:760px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; line-height:1.58; color:#202228; }
              .conversation-mail table { width:100%; border-collapse:collapse; }
              .conversation-mail th,.conversation-mail td { padding:9px 11px; border:1px solid #dfe3e8; text-align:left; vertical-align:top; }
              .conversation-mail blockquote { margin:10px 0 0 10px; padding-left:14px; border-left:2px solid #aeb4bd; color:#59616d; }
              .conversation-mail pre { padding:14px; border-radius:10px; overflow:auto; background:#f1f3f5; }
              .metric-grid { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); gap:10px; }
              .metric-grid div { padding:14px; border:1px solid #dfe3e8; border-radius:12px; }
              .metric-grid small,.metric-grid strong { display:block; }
              .metric-grid strong { margin-top:5px; font-size:24px; }
              @media (max-width:520px) { .metric-grid { grid-template-columns:1fr; } }
              @media (prefers-color-scheme:dark) {
                .conversation-mail { color:#f2f3f5; }
                .conversation-mail th,.conversation-mail td,.metric-grid div { border-color:#3a3f46; }
                .conversation-mail blockquote { color:#b4bac3; }
                .conversation-mail pre { background:#25282d; }
              }
            </style>
            <article class="conversation-mail">
              \(body)
            </article>
            <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
            """,
            text: text
        )
    }

    private static let previewCalendarSource = """
    BEGIN:VCALENDAR
    VERSION:2.0
    METHOD:REQUEST
    BEGIN:VEVENT
    UID:launch-readiness@preview.swiftmail.example
    DTSTART:20260728T120000Z
    DTEND:20260728T123000Z
    SUMMARY:Launch readiness review
    LOCATION:Studio room
    END:VEVENT
    END:VCALENDAR
    """

    private static let denseInboxSeeds: [DenseInboxSeed] = [
        .init(sender: "Acme Billing", email: "billing@acme.test", subject: "Invoice #84391 is ready", snippet: "Your July invoice and line-item export are attached.", categories: ["Updates"], labelID: "Label_Receipts", attachment: "invoice-84391.pdf"),
        .init(sender: "GitHub", email: "notifications@github.com", subject: "[zenmail] CI failed on macOS 26", snippet: "Three checks failed after the latest push to the release branch.", categories: ["Updates"], labelID: "Label_Notifications", attachment: "test-results.zip"),
        .init(sender: "Nora Ellis", email: "nora@field-notes.test", subject: "Dinner next Thursday?", snippet: "I booked the quiet table by the window for 8:00.", categories: ["Priority"], labelID: nil, attachment: nil),
        .init(sender: "Security Center", email: "alerts@identity.test", subject: "New sign-in from Safari on Mac", snippet: "We noticed a sign-in from a device you have not used recently.", categories: ["Updates"], labelID: "Label_Notifications", attachment: nil),
        .init(sender: "Design Weekly", email: "digest@design-weekly.test", subject: "Twenty interfaces worth studying", snippet: "This week: dense data, gentle motion, and better defaults.", categories: ["Updates"], labelID: "Label_Newsletters", attachment: nil),
        .init(sender: "Royal Air", email: "trips@royal-air.test", subject: "Gate changed for RA418", snippet: "Your flight now departs from gate B27. Boarding time is unchanged.", categories: ["Updates"], labelID: nil, attachment: "boarding-pass.pkpass"),
        .init(sender: "Buildkite", email: "builds@buildkite.test", subject: "main is green · build 1842", snippet: "All 1,692 tests passed in 7 minutes 31 seconds.", categories: ["Forums"], labelID: "Label_Team", attachment: nil),
        .init(sender: "Parcel", email: "tracking@parcel.test", subject: "Delivered: studio microphone", snippet: "Your package was left with reception at 14:08.", categories: ["Updates"], labelID: nil, attachment: "delivery-photo.jpg"),
        .init(sender: "Community Digest", email: "digest@community.test", subject: "18 replies in Keyboard-first workflows", snippet: "The discussion continued overnight with several detailed examples.", categories: ["Forums"], labelID: "Label_UserFeedback", attachment: nil),
        .init(sender: "Calendar", email: "invite@calendar.test", subject: "Invitation: launch retrospective", snippet: "Tuesday, 12:00–12:45 · Studio room.", categories: ["Updates"], labelID: "Label_Calendar", attachment: "invite.ics"),
        .init(sender: "Store", email: "orders@store.test", subject: "Receipt for order ZM-2048", snippet: "Thanks for your order. Your card ending in 0421 was charged.", categories: ["Updates"], labelID: "Label_Receipts", attachment: "receipt.pdf"),
        .init(sender: "Mika Tan", email: "mika@localization.test", subject: "日本語の最終レビュー", snippet: "設定画面と返信フローの翻訳を確認しました。", categories: ["Priority"], labelID: "Label_Team", attachment: "ja-review.csv"),
        .init(sender: "Studio Events", email: "events@studio.test", subject: "You’re on the guest list", snippet: "Doors open at 19:00. Your QR pass is attached.", categories: ["Promotions"], labelID: nil, attachment: "guest-pass.png"),
        .init(sender: "Support Queue", email: "ticket-3941@support.test", subject: "Re: Exported messages have extra spacing", snippet: "The customer added a screen recording and browser details.", categories: ["Priority"], labelID: "Label_UserFeedback", attachment: "spacing.mov"),
    ]

    private static let denseInboxThreads: [MailThread] = (0..<13).map { index in
        let seed = denseInboxSeeds[index % denseInboxSeeds.count]
        let cycle = (index / denseInboxSeeds.count) + 1
        let attachmentNames = seed.attachment.map { [$0] } ?? []
        return heroThread(
            id: "dense-\(index + 1)",
            sender: seed.sender,
            senderEmail: seed.email,
            subject: cycle == 1 ? seed.subject : "\(seed.subject) · follow-up \(cycle)",
            snippet: seed.snippet,
            hoursAgo: 108 + (Double(index) * 2.75),
            categories: seed.categories,
            isUnread: index.isMultiple(of: 4),
            messageCount: index.isMultiple(of: 5) ? 3 + (index % 7) : 1,
            attachmentNames: attachmentNames,
            userLabelIDs: seed.labelID.map { [$0] } ?? []
        )
    }

    private static let quoteChainMessages: [MailMessage] = [
        MailMessage(
            id: "html-quote-chain-1",
            threadID: "html-quote-chain",
            senderName: "Rowan Ellis",
            senderEmail: "rowan@html-lab.test",
            subject: "HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-48 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(quoteChainOpeningHTML),
            bodyText: "Can we keep the comparison table and the annotated timeline?",
            rfcMessageID: "<html-quote-chain-1@html-lab.test>",
            recipients: [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: "Mina Park", email: "mina@html-lab.test", kind: "cc"),
            ]
        ),
        MailMessage(
            id: "html-quote-chain-2",
            threadID: "html-quote-chain",
            senderName: "Demo User",
            senderEmail: PreviewMailState.accountEmail,
            subject: "Re: HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-29 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(quoteChainMiddleHTML),
            bodyText: "Yes. I tightened the table and added a mobile treatment.",
            rfcMessageID: "<html-quote-chain-2@html-lab.test>",
            inReplyTo: "<html-quote-chain-1@html-lab.test>",
            references: ["<html-quote-chain-1@html-lab.test>"],
            recipients: [
                MessageRecipient(name: "Rowan Ellis", email: "rowan@html-lab.test", kind: "to"),
                MessageRecipient(name: "Mina Park", email: "mina@html-lab.test", kind: "cc"),
            ]
        ),
        MailMessage(
            id: "html-quote-chain-3",
            threadID: "html-quote-chain",
            senderName: "Mina Park",
            senderEmail: "mina@html-lab.test",
            subject: "Re: HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-18 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize("""
            <p>The annotations look good. I added the launch-owner notes and kept the comparison table intact.</p>
            <div class="gmail_quote">
              <blockquote type="cite"><p>Yes. I tightened the table and added a mobile treatment.</p></blockquote>
            </div>
            """),
            bodyText: "The annotations look good. I added the launch-owner notes and kept the comparison table intact.",
            rfcMessageID: "<html-quote-chain-3@html-lab.test>",
            inReplyTo: "<html-quote-chain-2@html-lab.test>",
            references: [
                "<html-quote-chain-1@html-lab.test>",
                "<html-quote-chain-2@html-lab.test>",
            ],
            recipients: [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: "Rowan Ellis", email: "rowan@html-lab.test", kind: "cc"),
            ]
        ),
        MailMessage(
            id: "html-quote-chain-4",
            threadID: "html-quote-chain",
            senderName: "Rowan Ellis",
            senderEmail: "rowan@html-lab.test",
            subject: "Re: HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-10 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(quoteChainLatestHTML),
            bodyText: "Perfect. The inline reply should sit directly beneath this whole conversation.",
            rfcMessageID: "<html-quote-chain-4@html-lab.test>",
            inReplyTo: "<html-quote-chain-3@html-lab.test>",
            references: [
                "<html-quote-chain-1@html-lab.test>",
                "<html-quote-chain-2@html-lab.test>",
                "<html-quote-chain-3@html-lab.test>",
            ],
            recipients: [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: "Mina Park", email: "mina@html-lab.test", kind: "cc"),
            ]
        ),
    ]

    private static let responsiveNewsletterHTML = #"""
    <style>
      :root { color-scheme: light dark; supported-color-schemes: light dark; }
      .nl-wrap { background:#eef1f5; padding:28px 12px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:#17191d; }
      .nl-card { width:100%; max-width:680px; margin:0 auto; background:#ffffff; border:1px solid #dfe3e8; border-radius:20px; overflow:hidden; }
      .nl-hero { padding:42px 44px 34px; background:linear-gradient(135deg,#101216 0%,#2c3139 58%,#4f5968 100%); color:#ffffff; }
      .nl-kicker { margin:0 0 14px; font-size:12px; font-weight:750; letter-spacing:.14em; text-transform:uppercase; opacity:.72; }
      .nl-title { margin:0; max-width:540px; font-size:38px; line-height:1.06; letter-spacing:-.035em; }
      .nl-copy { margin:18px 0 0; max-width:520px; color:#d9dee6; font-size:16px; line-height:1.55; }
      .nl-body { padding:34px 44px 42px; }
      .metric { width:33.333%; padding:16px; background:#f7f8fa; border:1px solid #e7e9ed; vertical-align:top; }
      .metric strong { display:block; font-size:25px; letter-spacing:-.03em; }
      .metric span { display:block; margin-top:5px; color:#616975; font-size:12px; line-height:1.35; }
      .story { padding:24px 0; border-bottom:1px solid #eceef1; }
      .story:last-child { border-bottom:0; }
      .story h2 { margin:0 0 8px; font-size:20px; line-height:1.22; }
      .story p { margin:0; color:#4f5661; line-height:1.65; }
      .cta { display:inline-block; margin-top:18px; padding:11px 16px; border-radius:999px; background:#17191d; color:#fff !important; text-decoration:none; font-weight:700; }
      @media (max-width:620px) {
        .nl-wrap { padding:0; } .nl-card { border-radius:0; border-left:0; border-right:0; }
        .nl-hero,.nl-body { padding:28px 22px; } .nl-title { font-size:30px; }
        .metric { display:block; width:auto; margin-bottom:8px; }
      }
      @media (prefers-color-scheme:dark) {
        .nl-wrap { background:#101113; color:#f4f5f7; } .nl-card { background:#1b1d20; border-color:#34383e; }
        .nl-body { background:#1b1d20; } .metric { background:#24272b; border-color:#393d43; }
        .metric span,.story p { color:#b8bec7; } .story { border-color:#34383e; }
        .cta { background:#f4f5f7; color:#17191d !important; }
      }
    </style>
    <div class="nl-wrap">
      <table role="presentation" class="nl-card" cellpadding="0" cellspacing="0">
        <tr><td class="nl-hero">
          <p class="nl-kicker">HTML Lab / Field Notes 042</p>
          <h1 class="nl-title">Designing email that survives every strange client</h1>
          <p class="nl-copy">A responsive editorial fixture mixing old-school tables with modern CSS, intentional fallbacks, and a real dark-mode palette.</p>
        </td></tr>
        <tr><td class="nl-body">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="8">
            <tr>
              <td class="metric"><strong>680px</strong><span>maximum reading width with a fluid outer shell</span></td>
              <td class="metric"><strong>3 modes</strong><span>wide, compact, and system-dark presentations</span></td>
              <td class="metric"><strong>0 calls</strong><span>all visuals are CSS; the fixture is fully local</span></td>
            </tr>
          </table>
          <div class="story"><h2>Hybrid by design</h2><p>Presentation tables hold the geometry while headings, lists, and links stress the author-style policy.</p></div>
          <div class="story"><h2>Fluid under pressure</h2><p>The same card must remain legible when the conversation pane narrows, the system font grows, or a long subject wraps.</p><a class="cta" href="https://example.test/field-notes">Read field notes →</a></div>
        </td></tr>
      </table>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let transactionalReceiptHTML = #"""
    <style>
      .receipt { max-width:720px; margin:auto; padding:30px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:#202228; }
      .receipt table { border-collapse:collapse; }
      .receipt .panel { border:1px solid #dfe2e7; border-radius:16px; overflow:hidden; }
      .receipt .head { padding:24px 26px; background:#f4f6f8; }
      .receipt .mono { font-family:ui-monospace,SFMono-Regular,Menlo,monospace; overflow-wrap:anywhere; }
      .receipt .line td { padding:15px 18px; border-top:1px solid #e7e9ed; vertical-align:top; }
      .receipt .qty { width:52px; text-align:center; color:#69707a; }
      .receipt .price { width:110px; text-align:right; white-space:nowrap; }
      .receipt .total td { padding:10px 18px; }
      .receipt .grand td { padding-top:16px; border-top:2px solid #202228; font-size:18px; font-weight:800; }
      .timeline { table-layout:fixed; margin-top:28px; }
      .timeline td { position:relative; padding:26px 10px 0; text-align:center; color:#666e78; font-size:12px; }
      .timeline td:before { content:""; position:absolute; left:0; right:0; top:8px; height:3px; background:#d9dde3; }
      .timeline td.done:before { background:#1d8f5a; }
      .timeline b { display:block; color:#202228; margin-bottom:4px; }
      @media (max-width:560px) { .receipt { padding:12px; } .receipt .head,.receipt .line td { padding-left:12px; padding-right:12px; } .receipt .sku { display:none; } }
      @media (prefers-color-scheme:dark) {
        .receipt { color:#f2f3f5; } .receipt .panel { border-color:#3b3f46; } .receipt .head { background:#25282d; }
        .receipt .line td { border-color:#363a40; } .receipt .grand td { border-color:#f2f3f5; }
        .timeline b { color:#f2f3f5; } .timeline td { color:#abb1ba; }
      }
    </style>
    <div class="receipt">
      <table role="presentation" width="100%" class="panel">
        <tr><td class="head" colspan="3">
          <table role="presentation" width="100%"><tr>
            <td><strong style="font-size:24px">Northstar Supply</strong><br><span style="color:#69707a">Receipt and fulfillment update</span></td>
            <td align="right"><span class="mono">#ZM-2026-009481</span><br><small>26 July 2026</small></td>
          </tr></table>
        </td></tr>
        <tr class="line"><td><strong>Studio light bar</strong><br><small class="sku mono">SKU LIGHT-BAR-1200 / brushed graphite</small></td><td class="qty">2</td><td class="price">$438.00</td></tr>
        <tr class="line"><td><strong>Mounting kit</strong><br><small class="sku mono">SKU MOUNT-KIT-ULTRA-LONG-IDENTIFIER-7F4A92C18B</small></td><td class="qty">1</td><td class="price">$74.00</td></tr>
        <tr class="line"><td><strong>Priority handling</strong><br><small>Carbon-neutral dispatch window</small></td><td class="qty">—</td><td class="price">$18.00</td></tr>
        <tr class="total"><td colspan="2" align="right">Subtotal</td><td class="price">$530.00</td></tr>
        <tr class="total"><td colspan="2" align="right">VAT <sup>20%</sup></td><td class="price">$106.00</td></tr>
        <tr class="total grand"><td colspan="2" align="right">Total paid</td><td class="price">$636.00</td></tr>
      </table>
      <table role="presentation" width="100%" class="timeline"><tr>
        <td class="done"><b>Paid</b>09:14</td><td class="done"><b>Packed</b>11:42</td><td><b>In transit</b>Tomorrow</td><td><b>Delivered</b>29 Jul</td>
      </tr></table>
      <p class="mono" style="font-size:11px;color:#747b85">Tracking: 940011189956000000000000000000000000000009481</p>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let dashboardHTML = #"""
    <style>
      .dash { --ink:#16181d; --muted:#66707d; --line:#dfe3e8; --card:#fff; max-width:900px; margin:auto; padding:28px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:var(--ink); }
      .dash-header { display:flex; align-items:flex-end; justify-content:space-between; gap:18px; margin-bottom:22px; }
      .dash h1 { margin:0; font-size:clamp(26px,5vw,44px); line-height:1; letter-spacing:-.045em; }
      .pill { display:inline-flex; align-items:center; gap:7px; padding:7px 10px; border:1px solid var(--line); border-radius:999px; font-size:12px; white-space:nowrap; }
      .dot { width:7px; height:7px; border-radius:50%; background:#26a269; box-shadow:0 0 0 4px rgba(38,162,105,.12); }
      .grid { display:grid; grid-template-columns:repeat(12,minmax(0,1fr)); gap:12px; }
      .card { grid-column:span 4; min-width:0; padding:18px; border:1px solid var(--line); border-radius:15px; background:var(--card); }
      .card.wide { grid-column:span 8; } .card.full { grid-column:1/-1; }
      .label { color:var(--muted); font-size:12px; } .value { margin-top:7px; font-size:28px; font-weight:800; letter-spacing:-.04em; }
      .delta { color:#167b4b; font-size:12px; font-weight:700; }
      .bar { display:flex; align-items:flex-end; height:84px; gap:6px; margin-top:14px; }
      .bar i { flex:1; min-width:3px; border-radius:4px 4px 1px 1px; background:linear-gradient(#3d4653,#9aa3ae); }
      .matrix { width:100%; border-collapse:collapse; margin-top:12px; font-size:12px; }
      .matrix th,.matrix td { padding:9px 8px; border-bottom:1px solid var(--line); text-align:right; white-space:nowrap; }
      .matrix th:first-child,.matrix td:first-child { text-align:left; position:sticky; left:0; background:var(--card); }
      @supports (text-wrap:balance) { .dash h1 { text-wrap:balance; } }
      @media (max-width:620px) { .dash { padding:16px; } .dash-header { display:block; } .pill { margin-top:14px; } .card,.card.wide { grid-column:1/-1; } }
      @media (prefers-color-scheme:dark) { .dash { --ink:#f3f4f6; --muted:#adb4be; --line:#383d44; --card:#1d2024; } }
    </style>
    <div class="dash">
      <div class="dash-header"><div><p class="label">WEEK 30 / PRODUCT HEALTH</p><h1>Calm systems, fast loops</h1></div><span class="pill"><i class="dot"></i>All systems nominal</span></div>
      <div class="grid">
        <div class="card"><span class="label">Messages triaged</span><div class="value">1,284</div><span class="delta">↑ 18.4%</span></div>
        <div class="card"><span class="label">Median open</span><div class="value">23ms</div><span class="delta">↓ 11ms</span></div>
        <div class="card"><span class="label">Focus sessions</span><div class="value">37</div><span class="delta">↑ 6</span></div>
        <div class="card wide"><span class="label">Seven-day activity</span><div class="bar"><i style="height:34%"></i><i style="height:56%"></i><i style="height:44%"></i><i style="height:78%"></i><i style="height:66%"></i><i style="height:92%"></i><i style="height:71%"></i></div></div>
        <div class="card"><span class="label">Queue composition</span><ul><li>Priority 18%</li><li>Updates 42%</li><li>Personal 40%</li></ul></div>
        <div class="card full"><span class="label">Regional detail</span><table class="matrix"><tr><th>Region</th><th>Opened</th><th>Replied</th><th>Archived</th><th>Median latency</th></tr><tr><td>Europe</td><td>4,108</td><td>892</td><td>3,044</td><td>21ms</td></tr><tr><td>Americas</td><td>3,674</td><td>741</td><td>2,806</td><td>25ms</td></tr><tr><td>Asia Pacific</td><td>2,987</td><td>664</td><td>2,211</td><td>24ms</td></tr></table></div>
      </div>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let internationalHTML = #"""
    <style>
      .world { max-width:760px; margin:auto; padding:28px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; line-height:1.6; color:#1b1d21; }
      .world section { margin:0 0 16px; padding:18px; border:1px solid #dfe3e8; border-radius:14px; overflow-wrap:anywhere; }
      .world h2 { margin:0 0 8px; font-size:17px; } .world p { margin:6px 0; }
      .world .rtl { direction:rtl; text-align:start; border-inline-start:5px solid #7b61a8; }
      .world .cjk { line-break:strict; word-break:normal; } .world ruby rt { color:#737b86; font-size:.62em; }
      .world pre { margin:0; padding:14px; overflow:auto; background:#f2f4f6; border-radius:10px; tab-size:4; font:12px/1.55 ui-monospace,SFMono-Regular,Menlo,monospace; }
      .world .token { display:inline-block; max-width:100%; padding:4px 8px; background:#f2f4f6; border-radius:6px; font-family:ui-monospace,SFMono-Regular,Menlo,monospace; overflow-wrap:anywhere; }
      @media (max-width:520px) { .world { padding:12px; } .world section { padding:14px; } }
      @media (prefers-color-scheme:dark) { .world { color:#f1f2f4; } .world section { border-color:#3b4047; } .world pre,.world .token { background:#24272b; } }
    </style>
    <div class="world">
      <h1>One layout, many writing systems 🌍</h1>
      <div><h2>Bidirectional text</h2><p>Invoice <span dir="ltr">INV-2048</span> — שלום Jordan, העדכון מוכן לבדיקה.</p><p class="rtl" lang="ar" dir="rtl">مرحبًا، هذه رسالة طويلة لاختبار المحاذاة وعلامات الترقيم والأرقام <span dir="ltr">2026-07-26</span> داخل واجهة من اليمين إلى اليسار.</p></div>
      <div class="cjk" lang="ja"><h2>日本語と中文</h2><p>静かな受信箱は、長い文章でも自然な改行と読みやすい行間を保つ必要があります。</p><p lang="zh-Hans">复杂邮件需要在窄窗口中保持清晰，同时正确处理标点、数字 123,456.78 和英文 product-name。</p></div>
      <div><h2>Emoji and combining marks</h2><p>👨🏽‍💻 🧑‍🚀 🇮🇱 🇯🇵 ❤️‍🔥 — café, naïve, coöperate, S̴w̴i̴f̴t̴M̴a̴i̴l̴.</p><span class="token">opaque-token_01HZY7R5D8M6T4Q2P0N9K7J5H3G1F_EXTRALONGWITHOUTSPACES</span></div>
      <div><h2>Preformatted payload</h2><pre><code>{
        "event": "message.rendered",
        "dimensions": ["rtl", "cjk", "emoji", "overflow"],
        "safe": true
      }</code></pre></div>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let quoteChainOpeningHTML = #"""
    <div style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;line-height:1.6">
      <p>Can we keep the comparison table and the annotated timeline in the final mail?</p>
      <table style="border-collapse:collapse;width:100%;max-width:620px">
        <tr><th style="padding:9px;border:1px solid #bbb;text-align:left">Surface</th><th style="padding:9px;border:1px solid #bbb;text-align:left">Expected</th></tr>
        <tr><td style="padding:9px;border:1px solid #bbb">Reading pane</td><td style="padding:9px;border:1px solid #bbb">History collapsed</td></tr>
        <tr><td style="padding:9px;border:1px solid #bbb">Inline reply</td><td style="padding:9px;border:1px solid #bbb">Rich quote available on demand</td></tr>
      </table>
      <p>— Rowan</p>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let quoteChainMiddleHTML = #"""
    <div style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;line-height:1.6">
      <p>Yes. I tightened the table and added a mobile treatment. The quoted history below intentionally mixes Gmail and Outlook structures.</p>
      <div class="gmail_quote">
        <div>On 26 Jul 2026, at 14:02, Rowan Ellis wrote:</div>
        <blockquote type="cite" style="margin:8px 0 0 .8ex;border-left:2px solid #aeb4bd;padding-left:14px">
          <p>Can we keep the comparison table and the annotated timeline in the final mail?</p>
          <table style="border-collapse:collapse;width:100%"><tr><td style="padding:8px;border:1px solid #bbb">Reading pane</td><td style="padding:8px;border:1px solid #bbb">History collapsed</td></tr></table>
        </blockquote>
      </div>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let quoteChainLatestHTML = #"""
    <style>
      .reply-note { font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; line-height:1.62; }
      .reply-note .callout { margin:14px 0; padding:14px 16px; border-inline-start:4px solid #27845c; background:rgba(39,132,92,.08); border-radius:0 10px 10px 0; }
      .reply-note blockquote { color:#545c66; }
      @media (prefers-color-scheme:dark) { .reply-note blockquote { color:#b7bec7; } }
    </style>
    <div class="reply-note">
      <p><strong>Perfect.</strong> The inline reply should sit directly beneath this whole conversation, and expanding the quote should retain the table—not flatten it into text.</p>
      <div class="callout">Acceptance check: press <kbd>R</kbd>, type immediately, then expand the rich quote.</div>
      <div class="gmail_quote">
        <div>On Sat, Jul 26, 2026 at 2:21 PM Demo User &lt;\#(PreviewMailState.accountEmail)&gt; wrote:</div>
        <blockquote type="cite" style="margin:8px 0 0 .8ex;border-left:2px solid #aeb4bd;padding-left:14px">
          <p>Yes. I tightened the table and added a mobile treatment.</p>
          <div id="divRplyFwdMsg"><hr><b>From:</b> Rowan Ellis<br><b>Sent:</b> Saturday, July 26, 2026 2:02 PM<br><b>Subject:</b> HTML Lab · Deep quoted conversation</div>
          <blockquote><p>Can we keep the comparison table and the annotated timeline in the final mail?</p></blockquote>
        </blockquote>
      </div>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let oversizedCampaignHTML = #"""
    <style>
      .campaign-viewport { width:100%; overflow:hidden; background:#e9edf2; padding:24px 0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:#17191d; }
      .campaign-fixed { width:980px; max-width:calc(100% - 24px); margin:auto; background:#fff; border:1px solid #d9dde3; }
      .campaign-hero { min-height:280px; padding:52px; background:radial-gradient(circle at 82% 16%,rgba(255,255,255,.55),transparent 24%),linear-gradient(120deg,#d7dce4,#8d98a8); }
      .campaign-hero h1 { max-width:620px; margin:0; font-size:52px; line-height:.96; letter-spacing:-.055em; }
      .campaign-columns { display:flex; gap:1px; background:#d9dde3; border-top:1px solid #d9dde3; }
      .campaign-columns .campaign-column { flex:1; min-width:0; padding:30px; background:#fff; }
      .campaign-columns h2 { margin-top:0; } .campaign-columns p { line-height:1.65; }
      .local-art { display:block; width:1200px; max-width:100%; height:54px; object-fit:cover; image-rendering:auto; background:#2d333c; }
      .edge-case { margin-inline:-18px; padding-inline:18px; border-block:1px dashed #aab1bb; overflow-wrap:anywhere; }
      @media (max-width:620px) { .campaign-hero { min-height:auto; padding:32px 22px; } .campaign-hero h1 { font-size:38px; } .campaign-columns { display:block; } .campaign-columns .campaign-column+.campaign-column { border-top:1px solid #d9dde3; } }
      @media (prefers-color-scheme:dark) { .campaign-viewport { background:#111315; color:#f2f3f5; } .campaign-fixed,.campaign-columns .campaign-column { background:#1c1f23; border-color:#383d44; } .campaign-columns { background:#383d44; border-color:#383d44; } }
    </style>
    <div class="campaign-viewport">
      <div class="campaign-fixed">
        <div class="campaign-hero"><p style="text-transform:uppercase;letter-spacing:.16em;font-size:11px">Layout stress / local-only</p><h1>A deliberately oversized campaign that must never escape the conversation pane.</h1></div>
        <img class="local-art" alt="Local image test strip" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=">
        <div class="campaign-columns">
          <div class="campaign-column"><h2>Fixed meets fluid</h2><p>The authored width is 980px, the image claims 1200px, and the host still needs one calm vertical scroll surface.</p></div>
          <div class="campaign-column"><h2>Long-form height</h2><p>Repeated blocks make resize observation, remounting, and reply placement visible without any network or asynchronous asset.</p><p class="edge-case">edge_case_token_ABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789_abcdefghijklmnopqrstuvwxyz</p></div>
          <div class="campaign-column"><h2>Logical CSS</h2><p>Inline and block properties exercise bidirectional-safe spacing while the narrow breakpoint replaces columns with stacked sections.</p></div>
        </div>
      </div>
    </div>
    <!-- ZENMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    static func threads(for mailbox: Mailbox) -> [MailThread] {
        switch mailbox {
        case .inbox:
            return threads
        case .sent:
            return [
                .init(
                    id: "s1",
                    sender: "To: Alex Chen",
                    senderEmail: "alex@example.com",
                    subject: "Re: SwiftMail beta feedback",
                    snippet: "Thanks for the detailed notes — I’ve filed the font sizing issue and will have a fix out today.",
                    dateLabel: "Today",
                    categories: [],
                    avatarText: "A",
                    isUnread: false,
                    bodyPreview: "Thanks for the detailed notes — I’ve filed the font sizing issue and will have a fix out today.",
                    bodyHTML: "<p>Thanks for the detailed notes — I’ve filed the font sizing issue and will have a fix out today.</p>"
                ),
                .init(
                    id: "s2",
                    sender: "To: Maya Patel",
                    senderEmail: "maya@designstudio.example",
                    subject: "Re: Design review for v0.8",
                    snippet: "The sidebar layout looks great — only one comment on icon weight in the attached PDF.",
                    dateLabel: "Yesterday",
                    categories: [],
                    avatarText: "M",
                    isUnread: false,
                    bodyPreview: "The sidebar layout looks great — only one comment on icon weight in the attached PDF.",
                    bodyHTML: "<p>The sidebar layout looks great — only one comment on icon weight in the attached PDF.</p>"
                ),
                .init(
                    id: "s3",
                    sender: "To: Tyler Brooks",
                    senderEmail: "tyler@brooksconsulting.example",
                    subject: "Invoice #1042 — June services",
                    snippet: "Please find the invoice attached. Let me know if you need a different format.",
                    dateLabel: "Jun 27",
                    categories: [],
                    avatarText: "T",
                    isUnread: false,
                    bodyPreview: "Please find the invoice attached. Let me know if you need a different format.",
                    bodyHTML: "<p>Please find the invoice attached. Let me know if you need a different format.</p>"
                )
            ]
        case .starred:
            return threads.prefix(1).map { thread in
                var starred = thread
                starred.isStarred = true
                return starred
            }
        case .snoozed:
            return [
                .init(
                    id: "z1",
                    sender: "Linear",
                    senderEmail: "notifications@linear.app",
                    subject: "Issue ZEN-204: Keyboard navigation skips rows",
                    snippet: "Snoozed until Monday — this needs focus time to trace the event loop.",
                    dateLabel: "Jun 28",
                    categories: [],
                    avatarText: "L",
                    isUnread: false,
                    bodyPreview: "Snoozed until Monday — this needs focus time to trace the event loop.",
                    bodyHTML: "<p>Snoozed until Monday — this needs focus time to trace the event loop.</p>"
                ),
                .init(
                    id: "z2",
                    sender: "Notion",
                    senderEmail: "noreply@notion.so",
                    subject: "Shared page: Q3 Roadmap draft",
                    snippet: "Snoozed for Thursday’s planning meeting.",
                    dateLabel: "Jun 26",
                    categories: [],
                    avatarText: "N",
                    isUnread: true,
                    bodyPreview: "Snoozed for Thursday’s planning meeting.",
                    bodyHTML: "<p>Snoozed for Thursday’s planning meeting.</p>"
                )
            ]
        case .allMail:
            return threads + [
                .init(
                    id: "z1",
                    sender: "Linear",
                    senderEmail: "notifications@linear.app",
                    subject: "Issue ZEN-204: Keyboard navigation skips rows",
                    snippet: "Snoozed until Monday — this needs focus time to trace the event loop.",
                    dateLabel: "Jun 28",
                    categories: [],
                    avatarText: "L",
                    isUnread: false,
                    bodyPreview: "Snoozed until Monday — this needs focus time to trace the event loop.",
                    bodyHTML: "<p>Snoozed until Monday — this needs focus time to trace the event loop.</p>"
                )
            ]
        case .drafts:
            return [
                .init(
                    id: "d1",
                    sender: "Draft",
                    senderEmail: PreviewMailState.accountEmail,
                    subject: "(no subject)",
                    snippet: "Started writing this response but need to verify the numbers first.",
                    dateLabel: "Today",
                    categories: [],
                    avatarText: "D",
                    isUnread: false,
                    bodyPreview: "Started writing this response but need to verify the numbers first.",
                    bodyHTML: "<p>Started writing this response but need to verify the numbers first.</p>"
                ),
                .init(
                    id: "d2",
                    sender: "Draft",
                    senderEmail: PreviewMailState.accountEmail,
                    subject: "Re: Partnership proposal",
                    snippet: "Thanks for reaching out. I’ve been thinking about the terms and have a few questions—",
                    dateLabel: "Jun 28",
                    categories: [],
                    avatarText: "D",
                    isUnread: false,
                    bodyPreview: "Thanks for reaching out. I’ve been thinking about the terms and have a few questions—",
                    bodyHTML: "<p>Thanks for reaching out. I’ve been thinking about the terms and have a few questions—</p>"
                )
            ]
        case .spam:
            return [
                .init(
                    id: "sp1",
                    sender: "CryptoWealth2026",
                    senderEmail: "noreply@cryptowealth.example",
                    subject: "YOU HAVE BEEN SELECTED — claim your $4,500 reward NOW",
                    snippet: "Congratulations! Your email was chosen in our global draw. Click to claim before midnight.",
                    dateLabel: "Jun 29",
                    categories: [],
                    avatarText: "C",
                    isUnread: true,
                    bodyPreview: "Congratulations! Your email was chosen in our global draw. Click to claim before midnight.",
                    bodyHTML: "<p>Congratulations! Your email was chosen in our global draw. Click to claim before midnight.</p>"
                ),
                .init(
                    id: "sp2",
                    sender: "LinkedIn Notifications",
                    senderEmail: "messages-noreply@linkedin3.com",
                    subject: "You have 47 pending connection requests",
                    snippet: "People you may know are waiting. View your network now to grow your connections.",
                    dateLabel: "Jun 27",
                    categories: [],
                    avatarText: "L",
                    isUnread: false,
                    bodyPreview: "People you may know are waiting. View your network now to grow your connections.",
                    bodyHTML: "<p>People you may know are waiting. View your network now to grow your connections.</p>"
                )
            ]
        case .trash:
            return []
        }
    }
}
#endif
