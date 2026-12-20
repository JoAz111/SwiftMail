// SPDX-License-Identifier: MIT

// Defines the app-facing mail, account, compose, attachment, and tutorial contracts
// shared across the engine, stores, and SwiftUI. These values do not fetch, persist,
// sanitize, or render mail; the owning architecture layers perform those operations.

import Foundation

enum Mailbox: String, CaseIterable, Identifiable, Sendable {
    case inbox
    case snoozed
    case sent
    case starred
    case allMail
    case drafts
    case spam
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .snoozed: "Snoozed"
        case .sent: "Sent"
        case .starred: "Starred"
        case .allMail: "All Mail"
        case .drafts: "Drafts"
        case .spam: "Spam"
        case .trash: "Trash"
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: "tray"
        case .snoozed: "clock"
        case .sent: "paperplane"
        case .starred: "star"
        case .allMail: "mail.stack"
        case .drafts: "pencil.and.outline"
        case .spam: "exclamationmark.octagon"
        case .trash: "trash"
        }
    }
}

struct MailThread: Identifiable, Equatable, Sendable {
    let id: String
    let sender: String
    let senderEmail: String
    let subject: String
    let snippet: String
    let dateLabel: String
    var categories: [String]
    /// Raw SwiftMail Smart category for the latest classified incoming message.
    /// Presentation chooses this or Gmail's labels based on the current toggle.
    var smartCategory: String? = nil
    let avatarText: String
    let isUnread: Bool
    /// Derived from Gmail's `STARRED` label; kept in the UI projection so
    /// mailbox filters and controls never need to inspect raw labels.
    var isStarred: Bool = false
    /// True when any message in the Gmail conversation is an editable draft.
    /// This survives outside the Drafts mailbox so Inbox/All Mail never render
    /// an unsent message as immutable received mail.
    var isDraft: Bool = false
    let bodyPreview: String
    /// Optional cold-open fallback used by preview/tutorial engines. Native
    /// persistence projections leave this empty and fetch indexed messages.
    let bodyHTML: String
    /// Last-message timestamp; drives Today/Yesterday grouping and row labels.
    /// Optional + defaulted so engines without timestamps (previews) still compile.
    var date: Date? = nil
    /// Number of messages in the thread; > 1 shows the count badge in the row.
    var messageCount: Int = 1
    /// Unique message authors in chronological first-appearance order. This is
    /// materialized with the thread so mailbox rows never fetch message bodies.
    var participantNames: [String] = []
    /// Attachment filenames across the thread; rendered as row chips.
    var attachmentNames: [String] = []
    /// Raw Gmail label IDs for optimistic custom-label presentation. System
    /// labels remain interpreted by the dedicated mailbox state fields.
    var labelIDs: [String] = []
    /// Local-only marker set when a no-reply reminder resurfaces this thread.
    var isFollowUp: Bool = false
    /// Durable scheduled state projected from the account-scoped reminder.
    var followUpDueAt: Date? = nil

    var senderSummary: String {
        participantNames.isEmpty ? sender : participantNames.joined(separator: ", ")
    }
}

/// A stable position in a chronologically sorted mailbox projection.
///
/// Thread timestamps alone are not unique. Pairing the timestamp with Gmail's
/// immutable thread ID gives keyset pagination a deterministic boundary while
/// background sync inserts or removes other rows.
struct MailThreadCursor: Equatable, Sendable {
    let date: Date
    let threadID: MailThread.ID

    /// Creates a cursor from a projected thread.
    ///
    /// Native projections always contain a timestamp. Preview and test rows may
    /// omit one, so they sort at the end through `Date.distantPast` rather than
    /// making the shared paging contract optional.
    ///
    /// - Parameter thread: The boundary thread represented by the cursor.
    init(thread: MailThread) {
        date = thread.date ?? .distantPast
        threadID = thread.id
    }
}

/// Selects which adjacent mailbox page the engine should return.
///
/// All results are returned newest-to-oldest regardless of direction. The
/// direction changes only which side of the supplied cursor is queried.
enum MailThreadPageDirection: Equatable, Sendable {
    /// The first page at the newest edge of the mailbox.
    case newest
    /// Threads immediately older than the supplied boundary.
    case older(than: MailThreadCursor)
    /// Threads immediately newer than the supplied boundary.
    case newer(than: MailThreadCursor)
}

/// One bounded page of lightweight thread summaries.
///
/// `hasMore` refers to the requested direction. Keeping that meaning local to
/// one request lets the store maintain independent newer and older boundaries
/// for its bidirectional three-page window.
struct MailThreadPage: Equatable, Sendable {
    let threads: [MailThread]
    let hasMore: Bool
}

struct Account: Identifiable, Equatable, Sendable {
    let id: String
    let email: String
    let displayName: String?
    let avatarColor: String
}

/// A Gmail custom label. IDs are immutable only within an account, so every
/// engine/store call carrying this value also carries explicit account scope.
struct GmailLabel: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    /// Gmail's user-selected label background color, when one exists.
    let colorHex: String?
    /// Complete unread-thread count from `users.labels.get`; nil until hydrated.
    let unreadThreadCount: Int?

    init(
        id: String,
        name: String,
        colorHex: String? = nil,
        unreadThreadCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.unreadThreadCount = unreadThreadCount
    }
}

struct OAuthRequest: Sendable {
    let authURL: String
    let callbackScheme: String
}

/// The closed set of runtime events the engine can forward to the UI. Raw
/// values are the wire strings already relied on elsewhere (log lines, prior
/// string-typed call sites) -- changing them would be a silent behavior change.
enum EngineEventKind: String, Sendable, Equatable {
    case syncStart = "sync:start"
    case syncProgress = "sync:progress"
    case syncCompleted = "sync_completed"
    case syncError = "sync:error"
    case newMail = "new_mail"
    case emailUpdated = "email_updated"
    case emailUnsnoozed = "email_unsnoozed"
    case reauthRequired = "reauth_required"
    case draftDurabilityDegraded = "draft_durability_degraded"
    case draftDurabilityRecovered = "draft_durability_recovered"
    /// Gmail permanently refused a mailbox action; its prediction was rolled back.
    case actionRejected = "action_rejected"
}

/// A backend runtime event forwarded to the UI (sync lifecycle, mail changes).
struct EngineEvent: Equatable, Sendable {
    let kind: EngineEventKind
    let accountID: String?
    let threadID: String?
    let newCount: Int?
    var noticeVersion: String? = nil
    /// Correlates a durable queue mutation with its UI presentation. Most
    /// engine events are uncorrelated and leave this nil.
    var sourceActionID: String? = nil
    /// True when a completion covers a full-mailbox backfill rather than an
    /// incremental delta. Backfilled threads aren't "new mail": the store
    /// still reloads on a positive `newCount`, but notifications stay silent.
    var isFullSync: Bool = false
    /// Number of full-sync threads durably committed so far. These values are
    /// absent for all non-progress events.
    var completedCount: Int? = nil
    var totalCount: Int? = nil
    /// The mailbox action Gmail refused; set only on `.actionRejected`.
    var rejectedActionKind: NativeActionKind? = nil
    var changedThreadIDs: [String] = []

    static func updated(_ ids: [String], accountID: String) -> Self {
        precondition(!ids.isEmpty)
        return Self(kind: .emailUpdated, accountID: accountID, threadID: ids.count == 1 ? ids[0] : nil,
                    newCount: nil, changedThreadIDs: ids.count == 1 ? [] : ids)
    }
}

/// A downloadable attachment on a message in the opened thread.
struct MessageAttachment: Identifiable, Equatable, Sendable {
    struct PresentationID: Hashable, Sendable {
        let messageID: String
        let attachmentID: String
    }

    let id: String
    let messageID: String
    let filename: String
    let mimeType: String
    let sizeBytes: Int64
    let contentID: String?
    let inline: Bool

    init(
        id: String,
        messageID: String,
        filename: String,
        mimeType: String,
        sizeBytes: Int64,
        contentID: String? = nil,
        inline: Bool = false
    ) {
        self.id = id
        self.messageID = messageID
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.contentID = contentID
        self.inline = inline
    }

    /// Gmail attachment ids are scoped to a message. Presentation identity
    /// retains that message scope without changing the raw id sent to Gmail.
    var presentationID: PresentationID {
        PresentationID(messageID: messageID, attachmentID: id)
    }

    /// Shows the attachment type and file size together.
    var detailLabel: String {
        let kind = filename.contains(".")
            ? filename.split(separator: ".").last.map { $0.uppercased() } ?? "FILE"
            : "FILE"
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return "\(kind) · \(formatter.string(fromByteCount: sizeBytes))"
    }
}

/// A safe, account-scoped handle for an inline image served to WebKit on
/// demand. The bytes deliberately stay behind `SwiftMailEngine`; rendered email
/// documents contain this small descriptor instead of a base64 copy.
struct EmailInlineImageResource: Hashable, Sendable {
    let accountID: Account.ID
    let messageID: MailMessage.ID
    let attachmentID: MessageAttachment.ID
    let mimeType: String
    let sizeBytes: Int64

    init?(
        accountID: Account.ID,
        attachment: MessageAttachment
    ) {
        let mimeType = attachment.mimeType.lowercased()
        guard attachment.inline,
              attachment.contentID != nil,
              Self.allowedMIMETypes.contains(mimeType)
        else { return nil }
        self.accountID = accountID
        messageID = attachment.messageID
        attachmentID = attachment.id
        self.mimeType = mimeType
        sizeBytes = attachment.sizeBytes
    }

    private static let allowedMIMETypes: Set<String> = [
        "image/png", "image/jpeg", "image/jpg", "image/gif",
        "image/webp", "image/bmp", "image/avif",
    ]
}

/// One page of full-mailbox search results with the cursor for the next page.
struct SearchPage: Equatable, Sendable {
    let threads: [MailThread]
    let nextPageToken: String?
}
