// SPDX-License-Identifier: MIT

// Derives reply, reply-all, and forward recipients, subjects, threading metadata, and
// quoted HTML from an opened thread. It does not mutate compose state or send mail;
// stores consume the returned context and the engine owns delivery.

import Foundation
import SwiftSoup

enum ReplyMode: Equatable, Sendable { case reply, replyAll, forward }

/// Everything the reply card / forward compose needs, derived once from the
/// opened thread. Mirrors the Svelte reply semantics: reply targets the last
/// message's sender, reply-all adds the remaining recipients (minus yourself)
/// to Cc, forward starts a fresh conversation.
struct ReplyContext: Equatable, Sendable {
    let mode: ReplyMode
    let to: [String]
    let cc: [String]
    let subject: String
    let quotedHTML: String
    let replyToRFCMessageID: String?
    let threadID: String?
    let targetMessageID: MailMessage.ID?
    let targetSenderName: String
    let targetTimestamp: Int64?
    /// Reply All is safe only after the immutable selected message has loaded.
    /// A thread-level sender projection cannot prove the original To/Cc set.
    let recipientEnvelopeAvailable: Bool
    /// The original message's To/Cc recipients. Reply identity selection uses
    /// these addresses instead of inferring from the visible account.
    var addressedRecipients: [String] = []
    /// Display names keyed by normalized address for compact reply chrome.
    /// Delivery continues to use the immutable address arrays above.
    var recipientDisplayNames: [String: String] = [:]
}

/// The deterministic recipient state the reply editor was seeded from. If the
/// cached Gmail message gains a newer envelope while the editor is open, the
/// view may refresh untouched fields but must never overwrite user edits.
struct ReplyRecipientSeed: Equatable, Sendable {
    let mode: ReplyMode
    let targetMessageID: MailMessage.ID?
    let to: [String]
    let cc: [String]

    init(context: ReplyContext) {
        mode = context.mode
        targetMessageID = context.targetMessageID
        to = Self.normalized(context.to)
        cc = Self.normalized(context.cc)
    }

    func matchesCurrent(to: [String], cc: [String], bcc: [String]) -> Bool {
        Self.normalized(to) == self.to
            && Self.normalized(cc) == self.cc
            && bcc.isEmpty
    }

    private static func normalized(_ emails: [String]) -> [String] {
        emails.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }
}

enum ReplyRecipientSummary {
    static func title(
        to: [String],
        cc: [String],
        bcc: [String] = [],
        displayNames: [String: String] = [:]
    ) -> String {
        let recipients = recipientList(
            to: to,
            cc: cc,
            bcc: bcc,
            displayNames: displayNames
        )
        return recipients.isEmpty ? "reply" : "to \(recipients)"
    }

    static func recipientList(
        to: [String],
        cc: [String],
        bcc: [String] = [],
        displayNames: [String: String] = [:]
    ) -> String {
        var seen = Set<String>()
        let names = (to + cc + bcc).compactMap { address -> String? in
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            let identity = trimmed.lowercased()
            guard !identity.isEmpty, seen.insert(identity).inserted else { return nil }
            guard let fullName = displayNames[identity]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !fullName.isEmpty
            else { return trimmed }
            return ThreadParticipantSummary.compactNames(from: [fullName]).first ?? trimmed
        }

        switch names.count {
        case 0:
            return ""
        case 1:
            return names[0]
        case 2:
            return "\(names[0]) & \(names[1])"
        default:
            return names.dropLast().joined(separator: ", ") + " & " + names[names.count - 1]
        }
    }
}

enum ReplyBuilder {
    private struct Quote {
        let html: String
    }

    static func make(mode: ReplyMode, thread: MailThread, messages: [MailMessage], ownEmail: String?) -> ReplyContext {
        make(
            mode: mode,
            thread: thread,
            messages: messages,
            targetMessage: nil,
            ownEmails: ownEmail.map { [$0] } ?? [],
            replacingForwardCIDImages: true
        )
    }

    static func make(
        mode: ReplyMode,
        thread: MailThread,
        messages: [MailMessage],
        targetMessage: MailMessage?,
        ownEmails: [String]
    ) -> ReplyContext {
        make(
            mode: mode,
            thread: thread,
            messages: messages,
            targetMessage: targetMessage,
            ownEmails: ownEmails,
            replacingForwardCIDImages: true
        )
    }

    static func makeUnpreparedForward(thread: MailThread, messages: [MailMessage], ownEmail: String?) -> ReplyContext {
        make(
            mode: .forward,
            thread: thread,
            messages: messages,
            targetMessage: nil,
            ownEmails: ownEmail.map { [$0] } ?? [],
            replacingForwardCIDImages: false
        )
    }

    static func makeUnpreparedForward(
        thread: MailThread,
        messages: [MailMessage],
        targetMessage: MailMessage?,
        ownEmails: [String]
    ) -> ReplyContext {
        make(
            mode: .forward,
            thread: thread,
            messages: messages,
            targetMessage: targetMessage,
            ownEmails: ownEmails,
            replacingForwardCIDImages: false
        )
    }

    private static func make(
        mode: ReplyMode,
        thread: MailThread,
        messages: [MailMessage],
        targetMessage: MailMessage?,
        ownEmails: [String],
        replacingForwardCIDImages: Bool
    ) -> ReplyContext {
        let target = targetMessage?.isDraft == false
            ? targetMessage
            : messages.last(where: { !$0.isDraft })
        let senderEmail = (target?.senderEmail).flatMap { $0.isEmpty ? nil : $0 } ?? thread.senderEmail
        let targetSenderName = target?.senderName
            ?? target?.senderEmail
            ?? thread.sender
        let recipientDisplayNames = recipientDisplayNames(
            target: target,
            fallbackSenderName: thread.sender,
            fallbackSenderEmail: thread.senderEmail
        )
        let ownAddresses = Set(ownEmails.map(normalizedEmail).filter { !$0.isEmpty })
        let quote = quote(
            thread: thread,
            lastMessage: target,
            replacingCIDImages: mode == .forward && replacingForwardCIDImages
        )

        switch mode {
        case .forward:
            return ReplyContext(
                mode: mode, to: [], cc: [],
                subject: prefixed("Fwd: ", thread.subject),
                quotedHTML: quote.html,
                replyToRFCMessageID: nil, threadID: nil,
                targetMessageID: target?.id,
                targetSenderName: targetSenderName,
                targetTimestamp: target?.timestamp,
                recipientEnvelopeAvailable: target != nil,
                addressedRecipients: [],
                recipientDisplayNames: recipientDisplayNames
            )
        case .reply, .replyAll:
            let declaredReplyTo = target?.recipients
                .filter { $0.kind == "reply-to" }
                .map(\.email) ?? []
            let authorAddresses = declaredReplyTo.isEmpty ? [senderEmail] : declaredReplyTo
            let to = replyTo(
                authorAddresses: authorAddresses,
                target: target,
                ownAddresses: ownAddresses
            )
            var cc: [String] = []
            if mode == .replyAll, let target {
                let taken = Set(to.map(normalizedEmail)).union(ownAddresses)
                cc = dedupe(
                    target.recipients
                        .filter { $0.kind == "to" || $0.kind == "cc" }
                        .map(\.email)
                        .filter { !taken.contains(normalizedEmail($0)) }
                )
            }
            return ReplyContext(
                mode: mode, to: to, cc: cc,
                subject: prefixed("Re: ", thread.subject),
                quotedHTML: quote.html,
                replyToRFCMessageID: target?.rfcMessageID ?? target?.id,
                threadID: thread.id,
                targetMessageID: target?.id,
                targetSenderName: targetSenderName,
                targetTimestamp: target?.timestamp,
                recipientEnvelopeAvailable: target != nil,
                addressedRecipients: target?.recipients
                    .filter { $0.kind == "to" || $0.kind == "cc" }
                    .map(\.email) ?? [],
                recipientDisplayNames: recipientDisplayNames
            )
        }
    }

    private static func recipientDisplayNames(
        target: MailMessage?,
        fallbackSenderName: String,
        fallbackSenderEmail: String
    ) -> [String: String] {
        var names: [String: String] = [:]
        let senderEmail = target?.senderEmail ?? fallbackSenderEmail
        let senderName = target?.senderName ?? fallbackSenderName
        if !senderEmail.isEmpty, !senderName.isEmpty {
            names[normalizedEmail(senderEmail)] = senderName
        }
        for recipient in target?.recipients ?? [] {
            guard let name = recipient.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            names[normalizedEmail(recipient.email)] = name
        }
        return names
    }

    /// Escape user text and preserve line breaks so it can sit above the quote.
    static func plainTextToHTML(_ text: String) -> String {
        "<div>" + escape(text).replacingOccurrences(of: "\n", with: "<br>") + "</div>"
    }

    /// The editor owns only user-authored HTML. Quoted history remains
    /// machine-owned so autosave cannot duplicate it across reopen/save cycles.
    static func outgoingHTML(userHTML: String, context: ReplyContext) -> String {
        userHTML + context.quotedHTML
    }

    /// Reply goes to the selected sender — unless the selected message is mine (Sent
    /// view), in which case it goes back to the people I originally wrote to.
    private static func replyTo(
        authorAddresses: [String],
        target: MailMessage?,
        ownAddresses: Set<String>
    ) -> [String] {
        if let target,
           let senderEmail = target.senderEmail,
            ownAddresses.contains(normalizedEmail(senderEmail)) {
            let others = target.recipients
                .filter { $0.kind == "to" }
                .map(\.email)
                .filter { !ownAddresses.contains(normalizedEmail($0)) }
            if !others.isEmpty {
                return dedupe(others)
            }
        }
        return dedupe(authorAddresses.filter { !normalizedEmail($0).isEmpty })
    }

    private static func quote(
        thread: MailThread,
        lastMessage: MailMessage?,
        replacingCIDImages: Bool
    ) -> Quote {
        var bodyHTML = lastMessage.map(\.bodyHTML).flatMap { $0.isEmpty ? nil : $0 }
            ?? (thread.bodyHTML.isEmpty ? "<p>\(escape(thread.bodyPreview))</p>" : thread.bodyHTML)
        if replacingCIDImages {
            bodyHTML = replacingCIDImagesWithText(in: bodyHTML)
        }
        let name = lastMessage?.senderName ?? thread.sender
        let email = lastMessage?.senderEmail ?? thread.senderEmail
        let date = lastMessage.map { Date(timeIntervalSince1970: TimeInterval($0.timestamp)) } ?? thread.date
        let dateText = date?.formatted(date: .abbreviated, time: .shortened) ?? ""
        return Quote(
            html: """
            <br><br><div class="gmail_quote zen-quote">\
            <div>On \(escape(dateText)), \(escape(name)) &lt;\(escape(email))&gt; wrote:</div>\
            <blockquote type="cite" style="margin:0 0 0 0.8ex;border-left:1px solid #8884;padding-left:1ex">\(bodyHTML)</blockquote>\
            </div>
            """
        )
    }

    /// Forwarding intentionally includes named non-inline attachments only.
    /// Replace CID-backed image elements so recipients never receive a broken
    /// image reference for an inline MIME part that is not being forwarded.
    static func replacingCIDImagesWithText(in bodyHTML: String) -> String {
        do {
            let document = try SwiftSoup.parseBodyFragment(bodyHTML)
            guard let body = document.body() else { return bodyHTML }
            var changed = false
            for image in try body.select("img[src]") {
                guard MailContentID.normalizedReference(try image.attr("src")) != nil else {
                    continue
                }
                let alt = try image.attr("alt").trimmingCharacters(in: .whitespacesAndNewlines)
                let replacement = alt.isEmpty ? "Inline image omitted" : alt
                try image.replaceWith(TextNode(replacement, ""))
                changed = true
            }
            return changed ? try body.html() : bodyHTML
        } catch {
            ZenLog.send.error("forward CID replacement failed; retaining sanitized quote")
            return bodyHTML
        }
    }

    private static func prefixed(_ prefix: String, _ subject: String) -> String {
        subject.hasPrefix(prefix) ? subject : prefix + subject
    }

    private static func dedupe(_ emails: [String]) -> [String] {
        var seen = Set<String>()
        return emails.filter { seen.insert(normalizedEmail($0)).inserted }
    }

    private static func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
