// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

extension EmailHTMLDocument {
    /// Thread shape: first, penultimate, and latest stay visible; the middle
    /// collapses behind a count button.
    static func assembleWithHistoryGroup(_ cards: [String]) -> String {
        guard cards.count > 4 else { return cards.joined() }
        let hidden = cards[1...(cards.count - 3)]
        return cards[0]
            + """
            <details class="history-group"><summary class="history-disclosure">\
            <span class="history-divider" aria-hidden="true"></span>\
            <span class="history-count-btn"><span class="history-show">Show</span><span class="history-hide">Hide</span> \
            \(hidden.count) messages</span>\
            <span class="history-divider" aria-hidden="true"></span></summary>\
            <div class="collapsed-history">\(hidden.joined())</div></details>
            """
            + cards.suffix(2).joined()
    }

    static func card(
        _ message: MailMessage,
        isLatest: Bool,
        avatarURI: String? = nil,
        bodyMarkup: String,
        attachments: [MessageAttachment] = [],
        pendingSendState: PendingSendRenderState? = nil,
        currentUserEmail: String? = nil
    ) -> String {
        let name = escape(message.senderName ?? message.senderEmail ?? "Unknown")
        let email = escape(message.senderEmail ?? "")
        let initial = escape(String(name.prefix(1)).uppercased())
        let sentAt = Date(timeIntervalSince1970: TimeInterval(message.timestamp))
        let date = escape(messageDate(sentAt))
        let titleDate = escape(sentAt.formatted(date: .abbreviated, time: .shortened))
        let recipients = escape(recipientLine(for: message, currentUserEmail: currentUserEmail))
        let paperclip = attachments.isEmpty ? "" : """
        <svg class="zen-has-file" viewBox="0 0 20 20" role="img" aria-label="Has attachments"><path d="m6 11 6-6a2 2 0 0 1 3 3l-8 8a3.5 3.5 0 0 1-5-5l8-8a5 5 0 0 1 7 7l-7 7"/></svg>
        """
        let envelopeDetailsID = envelopeDetailsID(for: message.id)
        let envelopeDetails = envelopeDetailsMarkup(
            for: message,
            id: envelopeDetailsID,
            sentAt: sentAt
        )
        let snippet = escape(messagePreview(message.bodyText))
        // Same email-seeded hue as the row/list avatars, so a sender keeps one
        // colour across every surface.
        let seed = (message.senderEmail?.isEmpty == false) ? message.senderEmail! : name
        let avatarColor = AvatarColor.hex(for: seed)
        let avatar = avatarMarkup(uri: avatarURI, initial: initial, fallbackColor: avatarColor)
        let trailingChrome: String
        if let pendingSendState {
            trailingChrome = pendingSendStatusMarkup(pendingSendState)
        } else {
            trailingChrome = """
            <span class="zen-msg-trailing">\(paperclip)\
            <span class="zen-date" title="\(titleDate)">\(date)</span>\
            \(messageActionsMarkup(for: message))\
            </span>
            """
        }
        let element = isLatest ? "article" : "details"
        let headerElement = isLatest ? "header" : "summary"
        let latestClass = isLatest ? " zen-msg-latest" : ""
        let latestAccessibility = isLatest ? #" aria-label="Latest message""# : ""
        let pendingClass = pendingSendState == nil ? "" : " zen-msg-pending zen-msg-arrival"
        return """
        <\(element) class="zen-msg\(latestClass)\(pendingClass)" data-message-id="\(escapeAttribute(message.id))" data-sender-email="\(escapeAttribute(email.lowercased()))"\(latestAccessibility)>\
        <\(headerElement) class="zen-msg-header">\
        \(avatar)\
        <span class="zen-msg-meta">\
        <bdi class="zen-sender" dir="auto">\(name)</bdi>\
        <button class="zen-recipient-toggle" type="button" aria-expanded="false" aria-controls="\(envelopeDetailsID)">\
        <bdi dir="auto">to \(recipients)</bdi><span class="zen-disclosure" aria-hidden="true">&#9662;</span></button>\
        <bdi class="zen-snippet" dir="auto">\(snippet)</bdi>\
        </span>\
        \(trailingChrome)\
        </\(headerElement)>\
        \(envelopeDetails)\
        <div class="zen-msg-body">\(bodyMarkup)</div>\
        \(attachmentMarkup(attachments))\
        \(inlineReplySlotMarkup(for: message))\
        </\(element)>
        """
    }

    private static func attachmentMarkup(_ attachments: [MessageAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        let chips = attachments.map { attachment in
            let filename = escape(attachment.filename)
            let filenameAttribute = escapeAttribute(attachment.filename)
            let detailAttribute = escapeAttribute(attachment.detailLabel)
            let attachmentID = escapeAttribute(attachment.id)
            return """
            <span class="zen-attachment-chip">\
            <button class="zen-attachment-open" type="button" data-zen-action="open-attachment" data-zen-attachment-id="\(attachmentID)" aria-label="Open \(filenameAttribute)" title="\(filenameAttribute) · \(detailAttribute)">\
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M7.2 10.8 12.8 5.2a3 3 0 0 1 4.2 4.2l-7.1 7.1a5 5 0 0 1-7.1-7.1l7-7"></path></svg>\
            <span class="zen-file"><span class="zen-attachment-name">\(filename)</span><span class="zen-file-size">\(detailAttribute)</span></span>\
            </button>\
            <button class="zen-attachment-save" type="button" data-zen-action="save-attachment" data-zen-attachment-id="\(attachmentID)" aria-label="Save \(filenameAttribute) to Downloads" title="Save to Downloads">\
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 2.8v9.4"></path><path d="m6.6 9 3.4 3.4L13.4 9"></path><path d="M3.5 16.2h13"></path></svg>\
            </button>\
            </span>
            """
        }.joined()
        return #"<div class="zen-msg-attachments" aria-label="Attachments">\#(chips)</div>"#
    }

    private static func pendingSendStatusMarkup(_ pending: PendingSendRenderState) -> String {
        let totalSeconds = max(
            0,
            Int(ceil(
                Double(pending.executeAfterMilliseconds - pending.createdAtMilliseconds) / 1_000
            ))
        )
        let label: String
        switch pending.phase {
        case .scheduling:
            label = "Preparing…"
        case .undoable:
            label = "Sending in \(totalSeconds)s"
        case .dispatching:
            label = "Sending…"
        case .awaitingConfirmation:
            label = "Sent"
        }
        let undo = pending.canUndo
            ? """
            <button class="zen-pending-undo" type="button" data-zen-action="undo-send" aria-label="Undo sending this message" title="Undo send">Undo</button>
            """
            : ""
        return """
        <span class="zen-pending-send" data-zen-pending-send data-created-at-ms="\(pending.createdAtMilliseconds)" data-execute-after-ms="\(pending.executeAfterMilliseconds)" data-phase="\(pending.phaseValue)">\
        <span class="zen-pending-glyph" aria-hidden="true">\
        <svg class="zen-pending-ring" viewBox="0 0 24 24">\
        <circle class="zen-pending-ring-track" cx="12" cy="12" r="9"></circle>\
        <circle class="zen-pending-ring-progress" cx="12" cy="12" r="9" pathLength="1"></circle>\
        </svg>\
        <span class="zen-pending-count" data-zen-pending-count>\(totalSeconds)</span>\
        <svg class="zen-pending-plane" viewBox="0 0 20 20"><path d="M3 9.2 16.8 3.4l-5.7 13.3-2.2-5.4L3 9.2Z"></path><path d="m8.9 11.3 7.9-7.9"></path></svg>\
        <svg class="zen-pending-check" viewBox="0 0 20 20"><path d="m4.5 10.2 3.4 3.4 7.7-7.8"></path></svg>\
        </span>\
        <span class="zen-pending-label" data-zen-pending-label>\(escape(label))</span>\
        \(undo)\
        </span>
        """
    }

    static func frameMarkup(url: URL, loadEagerly: Bool) -> String {
        let escapedURL = escapeAttribute(url.absoluteString)
        if loadEagerly {
            return """
            <iframe class="zen-msg-frame" aria-label="Message body" src="\(escapedURL)" loading="eager" referrerpolicy="no-referrer"></iframe>
            """
        }
        return """
        <iframe class="zen-msg-frame" aria-label="Message body" data-src="\(escapedURL)" loading="lazy" referrerpolicy="no-referrer"></iframe>
        """
    }

    private static func avatarMarkup(uri: String?, initial: String, fallbackColor: String) -> String {
        guard let uri, !uri.isEmpty else {
            return """
            <span class="zen-avatar" aria-hidden="true" data-initial="\(escapeAttribute(initial))" data-fallback-color="\(escapeAttribute(fallbackColor))" style="background: \(fallbackColor); color: #fff">\(initial)</span>
            """
        }
        return """
        <span class="zen-avatar has-img" aria-hidden="true" data-initial="\(escapeAttribute(initial))" data-fallback-color="\(escapeAttribute(fallbackColor))">\
        <img class="zen-avatar-img" src="\(escapeAttribute(uri))" alt="">\
        </span>
        """
    }

    private static func recipientLine(for message: MailMessage, currentUserEmail: String?) -> String {
        var seen = Set<String>()
        let recipients = message.recipients
            .filter { $0.kind == "to" || $0.kind == "cc" }
            .compactMap { recipient -> String? in
                let identity = recipient.email
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let fallbackIdentity = recipient.name?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() ?? ""
                let key = identity.isEmpty ? fallbackIdentity : identity
                guard !key.isEmpty, seen.insert(key).inserted else { return nil }
                return conversationName(
                    name: recipient.name,
                    email: recipient.email,
                    currentUserEmail: currentUserEmail
                )
            }
        return conversationList(recipients)
    }

    private static func conversationName(
        name: String?,
        email: String?,
        currentUserEmail: String?
    ) -> String {
        let normalizedEmail = email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedCurrentUserEmail = currentUserEmail?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let normalizedEmail,
           !normalizedEmail.isEmpty,
           normalizedEmail == normalizedCurrentUserEmail {
            return "Me"
        }

        let display = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if display?.caseInsensitiveCompare("me") == .orderedSame {
            return "Me"
        }
        let fallback = display?.isEmpty == false ? display! : (email ?? "Unknown")
        guard !fallback.contains("@") else { return fallback }
        let first = ThreadParticipantSummary.compactNames(from: [fallback]).first ?? fallback
        return first.caseInsensitiveCompare("me") == .orderedSame ? "Me" : first
    }

    private static func conversationList(_ names: [String]) -> String {
        switch names.count {
        case 0:
            return "undisclosed recipients"
        case 1:
            return names[0]
        case 2:
            return names.joined(separator: " & ")
        default:
            return names.dropLast().joined(separator: ", ") + " & " + names.last!
        }
    }

    private static func envelopeDetailsID(for messageID: String) -> String {
        let digest = SHA256.hash(data: Data(messageID.utf8))
        return "zen-envelope-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func envelopeDetailsMarkup(
        for message: MailMessage,
        id: String,
        sentAt: Date
    ) -> String {
        var rows = [
            envelopeRow(
                label: "from",
                recipients: [
                    MessageRecipient(
                        name: message.senderName,
                        email: message.senderEmail ?? "",
                        kind: "from"
                    ),
                ]
            ),
            envelopeRow(
                label: "to",
                recipients: message.recipients.filter { $0.kind == "to" }
            ),
        ]
        let cc = message.recipients.filter { $0.kind == "cc" }
        if !cc.isEmpty {
            rows.append(envelopeRow(label: "cc", recipients: cc))
        }
        let bcc = message.recipients.filter { $0.kind == "bcc" }
        if !bcc.isEmpty {
            rows.append(envelopeRow(label: "bcc", recipients: bcc))
        }
        rows.append(
            """
            <div class="zen-envelope-row"><dt>date</dt><dd><bdi dir="auto">\(escape(sentAt.formatted(date: .abbreviated, time: .shortened)))</bdi></dd></div>
            """
        )
        rows.append(
            """
            <div class="zen-envelope-row"><dt>subject</dt><dd><bdi dir="auto">\(escape(message.subject))</bdi></dd></div>
            """
        )
        return """
        <dl class="zen-envelope-details" id="\(id)" hidden>\(rows.joined())</dl>
        """
    }

    private static func envelopeRow(label: String, recipients: [MessageRecipient]) -> String {
        let mailboxes = recipients
            .filter { !$0.email.isEmpty }
            .map(mailboxMarkup)
            .joined(separator: ", ")
        let value = mailboxes.isEmpty ? "—" : mailboxes
        return """
        <div class="zen-envelope-row"><dt>\(escape(label))</dt><dd>\(value)</dd></div>
        """
    }

    private static func mailboxMarkup(_ recipient: MessageRecipient) -> String {
        let email = escape(recipient.email)
        let name = recipient.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else {
            return "<bdi dir=\"auto\">\(email)</bdi>"
        }
        return "<bdi dir=\"auto\">\(escape(name))</bdi> <bdi dir=\"auto\">&lt;\(email)&gt;</bdi>"
    }

    private static func messageActionsMarkup(for message: MailMessage) -> String {
        guard !PendingSendMessageProjection.isProjection(message) else { return "" }
        let target = escapeAttribute(message.senderName ?? message.senderEmail ?? "sender")
        return """
        <span class="zen-message-actions">\
        <button class="zen-message-action zen-message-reply" type="button" data-zen-action="reply" aria-label="Reply to \(target)" title="Reply">\
        <svg aria-hidden="true" viewBox="0 0 20 20"><path d="M8.2 5.2 3.8 9.6l4.4 4.4M4.3 9.6h6.1c3.1 0 5.1 1.6 5.8 4.7" /></svg></button>\
        <span class="zen-message-menu-wrap">\
        <button class="zen-message-action zen-message-menu-toggle" type="button" aria-label="More message actions" aria-expanded="false" title="More">&#8942;</button>\
        <span class="zen-message-menu" role="menu" hidden>\
        <button type="button" role="menuitem" data-zen-action="reply-all">Reply all</button>\
        <button type="button" role="menuitem" data-zen-action="forward">Forward</button>\
        </span>\
        </span>\
        </span>
        """
    }

    /// A native rich editor is overlaid on this trusted, app-owned slot. The
    /// slot reserves layout beneath its exact message while remaining inert
    /// until native state activates it. A collapsed draft reuses the same slot
    /// as a small, actionable continuation row.
    private static func inlineReplySlotMarkup(for message: MailMessage) -> String {
        guard !PendingSendMessageProjection.isProjection(message) else { return "" }
        return """
        <div class="zen-inline-reply-slot" data-zen-inline-reply-slot data-message-id="\(escapeAttribute(message.id))">\
        <button class="zen-inline-draft" type="button" data-zen-action="resume-draft" aria-label="Resume draft">\
        <span class="zen-inline-draft-title"></span>\
        <span class="zen-inline-draft-preview"></span>\
        </button>\
        </div>
        """
    }

    /// A collapsed row describes only the authored reply, never the recursively
    /// quoted thread that follows it. This stays a bounded string transform so
    /// collapsed chrome does not reparse large legal threads.
    private static func messagePreview(_ bodyText: String?) -> String {
        guard var preview = bodyText, !preview.isEmpty else { return "" }
        let patterns = [
            #"(?i)\bOn\s.{1,280}?\bwrote:"#,
            #"(?i)(?:^|[\r\n])\s*(?:From|Sent|To|Subject):"#,
            #"(?i)-{2,}\s*Original Message\s*-{2,}"#,
            #"(?i)\b(?:Regards|Best|Sincerely),?\s"#,
            #"(?:בתאריך|ביום)\s.{1,280}?(?:כתב|כתבה|נכתב):"#,
        ]
        for pattern in patterns {
            guard let range = preview.range(
                of: pattern,
                options: [.regularExpression, .caseInsensitive]
            ), preview.distance(from: preview.startIndex, to: range.lowerBound) > 12
            else { continue }
            preview = String(preview[..<range.lowerBound])
        }
        let normalized = preview
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(normalized.prefix(150))
    }

    static func messageDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today at \(date.formatted(date: .omitted, time: .shortened))"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday at \(date.formatted(date: .omitted, time: .shortened))"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
