// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation

extension PreviewData {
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
}
#endif
