// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation

extension PreviewData {
    private struct ConversationParticipant {
        let name: String
        let firstName: String
        let email: String
    }

    struct PreviewAttachmentSpec {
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

    static let longConversationMessages: [MailMessage] = (0..<36).map { index in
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

    static let longConversationAttachmentSpecs: [PreviewAttachmentSpec] = [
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
        let body = conversationBody(index: index, participant: participant)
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
            <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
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
        .init(sender: "GitHub", email: "notifications@github.com", subject: "[swiftmail] CI failed on macOS 26", snippet: "Three checks failed after the latest push to the release branch.", categories: ["Updates"], labelID: "Label_Notifications", attachment: "test-results.zip"),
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

    static let denseInboxThreads: [MailThread] = (0..<13).map { index in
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

    private static func conversationBody(index: Int, participant: ConversationParticipant) -> String {
        let number = index + 1
        switch index % 9 {
        case 0:
            return """
            <h2>Launch checkpoint \(number)</h2>
            <p>Here is the latest state across owners. Please reply inline if anything moved overnight.</p>
            <table class="status-table"><tr><th>Surface</th><th>Owner</th><th>Status</th></tr>
              <tr><td>Inbox</td><td>Maya</td><td>Ready</td></tr>
              <tr><td>Reply flow</td><td>Jonah</td><td>Review</td></tr>
              <tr><td>Settings</td><td>Priya</td><td>Ready</td></tr>
            </table>
            """
        case 1:
            return """
            <p><strong>Quick update:</strong> the copy pass is done.</p>
            <ul><li>Shortened the empty state</li><li>Checked truncation at narrow widths</li><li>Kept keyboard hints visible</li></ul>
            <p>Long token test: <code>release_candidate_2026_07_27_BUILD_000000000000000\(number)</code></p>
            """
        case 2:
            return """
            <p>I replied beneath the exact decision that changed.</p>
            <div class="gmail_quote"><div>On 27 Jul 2026, Maya wrote:</div>
              <blockquote type="cite">Can we keep the conversation readable once it reaches dozens of replies?</blockquote>
            </div>
            """
        case 3:
            return """
            <h3>Build output</h3>
            <pre><code>suite: preview-mailbox
            messages: 36
            attachments: 15
            iteration: \(number)
            status: passing</code></pre>
            """
        case 4:
            return """
            <div dir="rtl" lang="he"><h3>בדיקת פריסה</h3><p>ההודעה הזו בודקת טקסט מימין לשמאל, מספרים 12345 ושמות קבצים ארוכים.</p></div>
            <p lang="ja">長いスレッドでも自然な改行と読みやすい余白を保ちます。🚀 ✅ 🧑🏽‍💻</p>
            """
        case 5:
            return """
            <h3>Meeting notes · \(number)</h3>
            <table><tr><td><strong>Decision</strong></td><td>Keep the reply in the conversation flow</td></tr>
              <tr><td><strong>Owner</strong></td><td>\(participant.name)</td></tr>
              <tr><td><strong>Due</strong></td><td>Today, 17:00</td></tr>
            </table>
            """
        case 6:
            return """
            <p>Forwarding the final approval so it stays visible in context.</p>
            <div id="divRplyFwdMsg"><hr><b>From:</b> Launch Review<br><b>Sent:</b> Sunday, July 27, 2026<br><b>Subject:</b> Final approval</div>
            <blockquote><p>Approved with the two spacing notes resolved.</p></blockquote>
            """
        case 7:
            return """
            <div class="metric-grid"><div><small>OPEN</small><strong>18ms</strong></div><div><small>ROWS</small><strong>68</strong></div><div><small>DROPS</small><strong>0</strong></div></div>
            <p>Everything is ready on my end. I’ve attached the final approvals.</p>
            """
        default:
            return """
            <p>Attached is the latest working file. This message also includes a local inline image:</p>
            <img alt="Local one-pixel rendering fixture" width="48" height="48" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL6WQAAAABJRU5ErkJggg==">
            <p>Nothing in this fixture requires a network request.</p>
            """
        }
    }
}
#endif
