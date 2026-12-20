// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation

extension PreviewData {
    static func threads(for mailbox: Mailbox) -> [MailThread] {
        switch mailbox {
        case .inbox:
            return threads
        case .sent:
            return sentSamples
        case .starred:
            return threads.prefix(1).map { thread in
                var starred = thread
                starred.isStarred = true
                return starred
            }
        case .snoozed:
            return snoozedSamples
        case .allMail:
            return threads + [
                .init(
                    id: "z1", sender: "Linear", senderEmail: "notifications@linear.app",
                    subject: "Issue ZEN-204: Keyboard navigation skips rows",
                    snippet: "Snoozed until Monday — this needs focus time to trace the event loop.",
                    dateLabel: "Jun 28", categories: [], avatarText: "L", isUnread: false,
                    bodyPreview: "Snoozed until Monday — this needs focus time to trace the event loop.",
                    bodyHTML: "<p>Snoozed until Monday — this needs focus time to trace the event loop.</p>"
                )
            ]
        case .drafts:
            return draftsSamples
        case .spam:
            return spamSamples
        case .trash:
            return []
        }
    }

    private static var sentSamples: [MailThread] {
        return [
            .init(
                id: "s1", sender: "To: Alex Chen", senderEmail: "alex@example.com",
                subject: "Re: SwiftMail beta feedback",
                snippet: "Thanks for the detailed notes — I’ve filed the font sizing issue and will have a fix out today.",
                dateLabel: "Today", categories: [], avatarText: "A", isUnread: false,
                bodyPreview: "Thanks for the detailed notes — I’ve filed the font sizing issue and will have a fix out today.",
                bodyHTML: "<p>Thanks for the detailed notes — I’ve filed the font sizing issue and will have a fix out today.</p>"
            ),
            .init(
                id: "s2", sender: "To: Maya Patel",
                senderEmail: "maya@designstudio.example", subject: "Re: Design review for v0.8",
                snippet: "The sidebar layout looks great — only one comment on icon weight in the attached PDF.",
                dateLabel: "Yesterday", categories: [], avatarText: "M", isUnread: false,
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
    }

    private static var snoozedSamples: [MailThread] {
        return [
            .init(
                id: "z1", sender: "Linear", senderEmail: "notifications@linear.app",
                subject: "Issue ZEN-204: Keyboard navigation skips rows",
                snippet: "Snoozed until Monday — this needs focus time to trace the event loop.",
                dateLabel: "Jun 28", categories: [], avatarText: "L", isUnread: false,
                bodyPreview: "Snoozed until Monday — this needs focus time to trace the event loop.",
                bodyHTML: "<p>Snoozed until Monday — this needs focus time to trace the event loop.</p>"
            ),
            .init(
                id: "z2", sender: "Notion", senderEmail: "noreply@notion.so",
                subject: "Shared page: Q3 Roadmap draft",
                snippet: "Snoozed for Thursday’s planning meeting.", dateLabel: "Jun 26",
                categories: [], avatarText: "N", isUnread: true,
                bodyPreview: "Snoozed for Thursday’s planning meeting.",
                bodyHTML: "<p>Snoozed for Thursday’s planning meeting.</p>"
            )
        ]
    }

    private static var draftsSamples: [MailThread] {
        return [
            .init(
                id: "d1", sender: "Draft",
                senderEmail: PreviewMailState.accountEmail, subject: "(no subject)",
                snippet: "Started writing this response but need to verify the numbers first.",
                dateLabel: "Today", categories: [], avatarText: "D", isUnread: false,
                bodyPreview: "Started writing this response but need to verify the numbers first.",
                bodyHTML: "<p>Started writing this response but need to verify the numbers first.</p>"
            ),
            .init(
                id: "d2", sender: "Draft",
                senderEmail: PreviewMailState.accountEmail, subject: "Re: Partnership proposal",
                snippet: "Thanks for reaching out. I’ve been thinking about the terms and have a few questions—",
                dateLabel: "Jun 28", categories: [], avatarText: "D", isUnread: false,
                bodyPreview: "Thanks for reaching out. I’ve been thinking about the terms and have a few questions—",
                bodyHTML: "<p>Thanks for reaching out. I’ve been thinking about the terms and have a few questions—</p>"
            )
        ]
    }

    private static var spamSamples: [MailThread] {
        return [
            .init(
                id: "sp1", sender: "CryptoWealth2026",
                senderEmail: "noreply@cryptowealth.example",
                subject: "YOU HAVE BEEN SELECTED — claim your $4,500 reward NOW",
                snippet: "Congratulations! Your email was chosen in our global draw. Click to claim before midnight.",
                dateLabel: "Jun 29", categories: [], avatarText: "C", isUnread: true,
                bodyPreview: "Congratulations! Your email was chosen in our global draw. Click to claim before midnight.",
                bodyHTML: "<p>Congratulations! Your email was chosen in our global draw. Click to claim before midnight.</p>"
            ),
            .init(
                id: "sp2", sender: "LinkedIn Notifications",
                senderEmail: "messages-noreply@linkedin3.com",
                subject: "You have 47 pending connection requests",
                snippet: "People you may know are waiting. View your network now to grow your connections.",
                dateLabel: "Jun 27", categories: [], avatarText: "L", isUnread: false,
                bodyPreview: "People you may know are waiting. View your network now to grow your connections.",
                bodyHTML: "<p>People you may know are waiting. View your network now to grow your connections.</p>"
            )
        ]
    }
}
#endif
