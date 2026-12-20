// SPDX-License-Identifier: MIT

// Converts raw Gmail thread payloads into sanitized, persistence-ready sync snapshots.
// It owns MIME interpretation, category derivation, and preview extraction;
// it does not write Core Data or perform network requests.

import Foundation
import SwiftSoup

enum MailSyncMapperError: Error {
    case emptyThread(String)
}

enum MailSyncContentMode: Equatable, Sendable {
    case full
    case metadata
}

struct MailSyncMapper {
    private let parser = GmailMessageParser()

    /// - Parameter fetchEpoch: The `beginSyncRead` epoch taken immediately before `raw` was
    ///   fetched; it decides which accepted intents this snapshot retires.
    func snapshot(
        from raw: GmailRawThread,
        accountID: String,
        fetchEpoch: Int64,
        contentMode: MailSyncContentMode = .full
    ) throws -> MailSyncThreadSnapshot {
        let mapped = try raw.messages.map { rawMessage in
            let parsed = try parser.parse(rawMessage)
            let sanitizedHTML: String
            let preview: String
            switch contentMode {
            case .full:
                sanitizedHTML = MailHTMLSanitizer.sanitize(parsed.html)
                preview = previewText(from: sanitizedHTML)
            case .metadata:
                sanitizedHTML = ""
                preview = rawMessage.snippet?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            return (
                raw: rawMessage,
                parsed: parsed,
                sanitizedHTML: sanitizedHTML,
                preview: preview
            )
        }

        guard let latest = mapped.max(by: { $0.parsed.date < $1.parsed.date }) else {
            throw MailSyncMapperError.emptyThread(raw.id)
        }

        let labels = orderedUnion(mapped.map { $0.raw.labelsForSync })
        let messages = mapped
            .sorted(by: { $0.parsed.date < $1.parsed.date })
            .map { item in
                MailSyncMessageSnapshot(
                    gmailMessageID: item.raw.id,
                    threadID: raw.id,
                    rfcMessageID: item.parsed.rfcMessageID,
                    inReplyTo: item.parsed.inReplyTo,
                    references: item.parsed.references,
                    senderName: item.parsed.sender.name,
                    senderEmail: item.parsed.sender.email.isEmpty ? nil : item.parsed.sender.email,
                    recipients: recipients(from: item.parsed),
                    date: item.parsed.date,
                    subject: item.parsed.subject,
                    bodyPreview: String(item.preview.prefix(240)),
                    bodyHTML: item.parsed.html,
                    bodyText: item.preview.isEmpty ? nil : item.preview,
                    sanitizedHTML: item.sanitizedHTML,
                    calendarInvite: item.parsed.calendarInvite,
                    labels: item.raw.labelsForSync,
                    contentHydrated: contentMode == .full && item.parsed.bodyAvailable
                )
            }
        let attachments = mapped.flatMap { item in
            item.parsed.attachments.map { attachment in
                MailSyncAttachmentSnapshot(
                    gmailMessageID: item.raw.id,
                    attachmentID: attachment.attachmentId,
                    filename: attachment.filename,
                    mimeType: attachment.mimeType,
                    sizeBytes: Int64(attachment.size),
                    contentID: attachment.contentID,
                    inline: attachment.isInline
                )
            }
        }

        let unread = labels.contains("UNREAD")
        let archived = !labels.contains("INBOX")
            && !labels.contains("SENT")
            && !labels.contains("DRAFT")

        var snapshot = MailSyncThreadSnapshot(
            accountID: accountID,
            threadID: raw.id,
            historyID: raw.historyId,
            subject: latest.parsed.subject,
            snippet: String(latest.preview.prefix(240)),
            labels: labels,
            categories: CategoryMapper.displayCategories(labels: labels, aiCategory: nil),
            unread: unread,
            starred: labels.contains("STARRED"),
            archived: archived,
            lastMessageAt: latest.parsed.date,
            messages: messages,
            attachments: attachments
        )
        snapshot.fetchEpoch = fetchEpoch
        return snapshot
    }

    private func orderedUnion(_ labelSets: [[String]]) -> [String] {
        var ordered = [String]()
        for labels in labelSets {
            for label in labels where !ordered.contains(label) {
                ordered.append(label)
            }
        }
        return ordered
    }

    private func recipients(from parsed: ParsedMessage) -> [MessageRecipient] {
        parsed.to.map { MessageRecipient(name: $0.name, email: $0.email, kind: "to") }
            + parsed.cc.map { MessageRecipient(name: $0.name, email: $0.email, kind: "cc") }
            + parsed.bcc.map { MessageRecipient(name: $0.name, email: $0.email, kind: "bcc") }
            + parsed.replyTo.map { MessageRecipient(name: $0.name, email: $0.email, kind: "reply-to") }
    }

    private func previewText(from html: String) -> String {
        guard let text = try? SwiftSoup.parseBodyFragment(html).text() else { return "" }
        return text
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
