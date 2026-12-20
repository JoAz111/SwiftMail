// SPDX-License-Identifier: MIT
//
// Executable tests for the persistence readers the sync engine, action queue, and send path call
// from background tasks. These readers used to run on the main-queue `viewContext`, so every sync
// pass and every action waited for the main thread (and a busy main thread stalled sync). Each
// test here blocks the main thread and requires the reader to finish anyway, with the same
// account-scoped result it returned before.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
@MainActor
struct PersistenceReadContextTests {
    private static let accountA = Account(id: "reads-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
    private static let accountB = Account(id: "reads-b", email: "b@example.com", displayName: nil, avatarColor: "gray")

    /// Two accounts that share every thread, draft, and meta identifier, so a reader that drops
    /// its account predicate returns the other account's row.
    private func seededController() throws -> MailPersistenceController {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(Self.accountA, makeActive: true)
        try controller.upsertAccount(Self.accountB, makeActive: false)
        for account in [Self.accountA, Self.accountB] {
            let tag = account.id
            try controller.upsertSyncedThread(readSnapshot(accountID: tag, messageID: "\(tag)-m1", labels: ["INBOX", "Label_\(tag)"]))
            try controller.markAccountSynced(accountID: tag, historyID: "history-\(tag)", needsFullSync: tag == Self.accountB.id)
            try controller.setMetaValue(accountID: tag, key: "shared.key", value: "value-\(tag)")
            try controller.setMetaValue(accountID: tag, key: "shared.other", value: "other-\(tag)")
            try controller.upsertIdentity(accountID: tag, identity: SendAsIdentity(
                email: "\(tag)@example.com", displayName: nil, signatureHTML: "", isPrimary: true
            ))
            try controller.upsertSnoozedItem(accountID: tag, threadID: "shared", until: Date(timeIntervalSince1970: 100))
            try controller.upsertFollowUpReminder(FollowUpReminder(
                accountID: tag, threadID: "shared", createdAt: Date(timeIntervalSince1970: 1),
                dueAt: Date(timeIntervalSince1970: 50), senderIdentity: "\(tag)@example.com"
            ))
            _ = try controller.upsertDraft(accountID: tag, request: DraftSaveRequest(
                draftID: "draft", mode: .reply, threadID: "shared", replyToRFCMessageID: nil,
                to: ["to@example.com"], cc: [], bcc: [], subject: "Subject \(tag)", bodyHTML: "<p>\(tag)</p>"
            ), syncState: .dirty)
        }
        try controller.upsertDomainAvatar(domain: "example.com", imageData: Data([1, 2, 3]))
        return controller
    }

    @Test func engineReadersFinishWhileTheMainThreadIsBlocked() throws {
        let controller = try seededController()
        let a = Self.accountA.id
        let b = Self.accountB.id

        let syncState = try readWhileMainThreadIsBlocked { try controller.accountSyncState(accountID: b) }
        #expect(syncState.historyID == "history-\(b)")
        #expect(syncState.needsFullSync)

        #expect(try readWhileMainThreadIsBlocked { try controller.metaValue(accountID: b, key: "shared.key") } == "value-\(b)")
        #expect(try readWhileMainThreadIsBlocked {
            try controller.metaValues(accountID: a, keyPrefix: "shared.").map(\.value)
        } == ["value-\(a)", "other-\(a)"])

        #expect(try readWhileMainThreadIsBlocked { try controller.domainAvatar(domain: "example.com") } == .image(Data([1, 2, 3])))
        #expect(try readWhileMainThreadIsBlocked { try controller.identities(accountID: b).map(\.email) } == ["\(b)@example.com"])

        #expect(try readWhileMainThreadIsBlocked {
            try controller.expiredSnoozedThreadIDs(accountID: a, now: Date(timeIntervalSince1970: 200))
        } == ["shared"])
        #expect(try readWhileMainThreadIsBlocked {
            try controller.dueFollowUpReminders(accountID: b, now: Date(timeIntervalSince1970: 60), limit: 10).map(\.senderIdentity)
        } == ["\(b)@example.com"])
        #expect(try readWhileMainThreadIsBlocked {
            try controller.followUpReminder(accountID: a, threadID: "shared")?.senderIdentity
        } == "\(a)@example.com")

        #expect(try readWhileMainThreadIsBlocked { try controller.messageIDsForThread(accountID: b, threadID: "shared") } == ["\(b)-m1"])
        #expect(try readWhileMainThreadIsBlocked { try controller.threadLabels(accountID: a, threadID: "shared") } == ["INBOX", "Label_\(a)"])
        #expect(try readWhileMainThreadIsBlocked { try controller.threadMailboxMutationRevision(accountID: b, threadID: "shared") } != nil)
        #expect(try readWhileMainThreadIsBlocked { try controller.intelligenceClassification(accountID: a, threadID: "shared") } == nil)
        #expect(try readWhileMainThreadIsBlocked {
            try controller.searchThreadProjection(accountID: b, query: "Read", limit: 5).map(\.senderEmail)
        } == ["\(b)@example.com"])

        #expect(try readWhileMainThreadIsBlocked { try controller.draft(accountID: b, draftID: "draft")?.subject } == "Subject \(b)")
        #expect(try readWhileMainThreadIsBlocked { try controller.draft(accountID: a, threadID: "shared")?.subject } == "Subject \(a)")
        #expect(try readWhileMainThreadIsBlocked {
            try controller.matchingDraftForSend(accountID: b, email: OutgoingEmail(
                to: ["to@example.com"], subject: "Subject \(b)", bodyHTML: "", threadID: "shared"
            ))?.subject
        } == "Subject \(b)")
        #expect(try readWhileMainThreadIsBlocked {
            try controller.attachmentRepairRecord(accountID: a, messageID: "\(a)-m1", attachmentID: "attachment")?.accountID
        } == a)
    }

    /// The readers now run on their own private queue. A write committed by another context must
    /// be visible to the very next read, as it was through the auto-merging view context.
    @Test func readersSeeTheLatestCommittedWrite() throws {
        let controller = try seededController()
        let b = Self.accountB.id
        #expect(try controller.metaValue(accountID: b, key: "shared.key") == "value-\(b)")
        try controller.setMetaValue(accountID: b, key: "shared.key", value: "updated")
        #expect(try controller.metaValue(accountID: b, key: "shared.key") == "updated")

        #expect(try controller.accountSyncState(accountID: b).historyID == "history-\(b)")
        try controller.markAccountSynced(accountID: b, historyID: "history-next", needsFullSync: false)
        let state = try controller.accountSyncState(accountID: b)
        #expect(state.historyID == "history-next")
        #expect(state.needsFullSync == false)
    }
}

/// Runs `read` on a global queue while the main thread waits on a semaphore. A reader that hops
/// to the main queue cannot finish until the wait gives up, so the helper reports it as an issue.
@MainActor
private func readWhileMainThreadIsBlocked<T>(
    _ read: @escaping () throws -> T,
    sourceLocation: SourceLocation = #_sourceLocation
) throws -> T {
    let box = ReadResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
        box.result = Result { try read() }
        done.signal()
    }
    guard done.wait(timeout: .now() + 2) == .success, let result = box.result else {
        Issue.record("reader needed the main thread", sourceLocation: sourceLocation)
        throw CancellationError()
    }
    return try result.get()
}

private final class ReadResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

private func readSnapshot(accountID: String, messageID: String, labels: [String]) -> MailSyncThreadSnapshot {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: "shared",
        historyID: "1",
        subject: "Read subject",
        snippet: "Read",
        labels: labels,
        categories: [],
        unread: false,
        starred: false,
        archived: false,
        lastMessageAt: date,
        messages: [MailSyncMessageSnapshot(
            gmailMessageID: messageID,
            threadID: "shared",
            rfcMessageID: "<\(messageID)@local.test>",
            inReplyTo: nil,
            references: [],
            senderName: nil,
            senderEmail: "\(accountID)@example.com",
            recipients: [],
            date: date,
            subject: "Read subject",
            bodyPreview: "Read",
            bodyHTML: "<p>Read</p>",
            bodyText: "Read",
            sanitizedHTML: "<p>Read</p>",
            labels: labels
        )],
        attachments: [MailSyncAttachmentSnapshot(
            gmailMessageID: messageID,
            attachmentID: "attachment",
            filename: "file.pdf",
            mimeType: "application/pdf",
            sizeBytes: 10,
            contentID: nil,
            inline: false
        )]
    )
}
