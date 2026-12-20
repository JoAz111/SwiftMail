// SPDX-License-Identifier: MIT

import MailFormats

// Defines the fully mapped, persistence-ready snapshots produced by sync. Parsing and
// sanitization happen in `MailSyncMapper`; Core Data writes happen in the persistence
// controller so these values remain immutable concurrency-safe transfer objects.

import Foundation

struct MailSyncThreadSnapshot: Equatable, Sendable {
    let accountID: String
    let threadID: String
    let historyID: String?
    let subject: String
    let snippet: String
    let labels: [String]
    let categories: [String]
    let unread: Bool
    let starred: Bool
    let archived: Bool
    let lastMessageAt: Date
    let messages: [MailSyncMessageSnapshot]
    let attachments: [MailSyncAttachmentSnapshot]
    /// `MailPersistenceController.beginSyncRead` epoch taken just before Gmail was read; `nil` for
    /// snapshots that did not come from a Gmail read (fixtures), which then retire no intent.
    var fetchEpoch: Int64?

    init(
        accountID: String,
        threadID: String,
        historyID: String?,
        subject: String,
        snippet: String,
        labels: [String],
        categories: [String],
        unread: Bool,
        starred: Bool,
        archived: Bool,
        lastMessageAt: Date,
        messages: [MailSyncMessageSnapshot],
        attachments: [MailSyncAttachmentSnapshot]
    ) {
        self.accountID = accountID
        self.threadID = threadID
        self.historyID = historyID
        self.subject = subject
        self.snippet = snippet
        self.labels = labels
        self.categories = categories
        self.unread = unread
        self.starred = starred
        self.archived = archived
        self.lastMessageAt = lastMessageAt
        self.messages = messages
        self.attachments = attachments
    }
}

struct MailSyncMessageSnapshot: Equatable, Sendable {
    let gmailMessageID: String
    let threadID: String
    let rfcMessageID: String?
    let inReplyTo: String?
    let references: [String]
    let senderName: String?
    let senderEmail: String?
    let recipients: [MessageRecipient]
    let date: Date
    let subject: String
    let bodyPreview: String
    let bodyHTML: String
    let bodyText: String?
    let sanitizedHTML: String
    let calendarInvite: ICSInvite?
    let labels: [String]
    let contentHydrated: Bool

    init(
        gmailMessageID: String,
        threadID: String,
        rfcMessageID: String?,
        inReplyTo: String?,
        references: [String],
        senderName: String?,
        senderEmail: String?,
        recipients: [MessageRecipient],
        date: Date,
        subject: String,
        bodyPreview: String,
        bodyHTML: String,
        bodyText: String?,
        sanitizedHTML: String,
        calendarInvite: ICSInvite? = nil,
        labels: [String],
        contentHydrated: Bool = true
    ) {
        self.gmailMessageID = gmailMessageID
        self.threadID = threadID
        self.rfcMessageID = rfcMessageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.recipients = recipients
        self.date = date
        self.subject = subject
        self.bodyPreview = bodyPreview
        self.bodyHTML = bodyHTML
        self.bodyText = bodyText
        self.sanitizedHTML = sanitizedHTML
        self.calendarInvite = calendarInvite
        self.labels = labels
        self.contentHydrated = contentHydrated
    }
}

struct MailSyncAttachmentSnapshot: Equatable, Sendable {
    let gmailMessageID: String
    let attachmentID: String
    let filename: String
    let mimeType: String
    let sizeBytes: Int64
    let contentID: String?
    let inline: Bool
}
