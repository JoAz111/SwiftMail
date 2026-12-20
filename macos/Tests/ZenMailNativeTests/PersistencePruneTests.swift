// SPDX-License-Identifier: MIT
//
// Executable tests for the full-sync Inbox prune. A full sync deletes cached Inbox threads that
// Gmail's Inbox listing no longer contains. A thread the user just moved into the Inbox (an
// un-trash still queued, or accepted by Gmail but not yet echoed by a sync read) is in the local
// Inbox only because of that intent; Gmail's listing cannot contain it yet. Pruning it would delete
// the row the intent is folded into, so the user's change would visibly vanish.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct PersistencePruneTests {
    private static let account = Account(id: "prune-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
    private static let otherAccount = Account(id: "prune-b", email: "b@example.com", displayName: nil, avatarColor: "gray")

    private func controller() throws -> MailPersistenceController {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(Self.account, makeActive: true)
        try controller.upsertAccount(Self.otherAccount, makeActive: false)
        return controller
    }

    private func inbox(_ controller: MailPersistenceController, _ accountID: String = Self.account.id) throws -> Set<String> {
        Set(try controller.threadProjection(accountID: accountID, mailbox: .inbox).map(\.id))
    }

    @discardableResult
    private func stage(
        _ kind: NativeActionKind,
        threadID: String,
        controller: MailPersistenceController
    ) throws -> NativeUserAction? {
        try controller.stageMailboxIntent(
            accountID: Self.account.id,
            kind: kind,
            dedupeKey: "\(kind.rawValue):\(threadID)",
            payload: NativeUserActionPayload(
                threadID: threadID,
                messageIDs: try controller.messageIDsForThread(accountID: Self.account.id, threadID: threadID),
                until: nil
            ),
            operationRequestID: UUID()
        )?.action
    }

    /// Required by the sync-engine owner: an un-trash the queue has not sent yet, then a full sync
    /// whose Inbox listing (read from Gmail, where the thread is still in Trash) omits it.
    @Test func stagedUnsentUntrashSurvivesAFullSyncPrune() throws {
        let controller = try controller()
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "restored", labels: ["TRASH"]))
        try stage(.untrash, threadID: "restored", controller: controller)
        #expect(try inbox(controller) == ["restored"])

        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: [])

        #expect(try inbox(controller) == ["restored"])
        #expect(try controller.messageIDsForThread(accountID: Self.account.id, threadID: "restored") == ["restored-m1"])
    }

    /// After Gmail accepts the un-trash, the intent stays in the fold until a sync read that began
    /// afterwards echoes it; the prune's listing may predate acceptance.
    @Test func acceptedUntrashAwaitingItsSyncEchoSurvivesThePrune() throws {
        let controller = try controller()
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "restored", labels: ["TRASH"]))
        let action = try #require(try stage(.untrash, threadID: "restored", controller: controller))
        try controller.completeAction(action)

        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: [])

        #expect(try inbox(controller) == ["restored"])
    }

    @Test func removesOnlyUnprotectedInboxThreadsMissingFromTheListing() throws {
        let controller = try controller()
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "kept", labels: ["INBOX"]))
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "gone", labels: ["INBOX"]))
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "archived", labels: []))
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "read-pending", labels: ["INBOX", "UNREAD"]))
        try stage(.markRead, threadID: "read-pending", controller: controller)

        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: ["kept"])

        #expect(try inbox(controller) == ["kept", "read-pending"])
        #expect(try controller.threadProjection(accountID: Self.account.id, threadID: "gone") == nil)
        #expect(try controller.messageIDsForThread(accountID: Self.account.id, threadID: "gone").isEmpty)
        #expect(try controller.messageProjection(accountID: Self.account.id, threadID: "gone", limit: 10).isEmpty)
        #expect(try controller.attachments(accountID: Self.account.id, messageID: "gone-m1").isEmpty)
        // Not an Inbox thread, so not the Inbox listing's to prune.
        #expect(try controller.threadProjection(accountID: Self.account.id, threadID: "archived") != nil)
        // Its artifacts survive with it.
        #expect(try controller.attachments(accountID: Self.account.id, messageID: "kept-m1").count == 1)
    }

    /// Only intents still in the fold protect a thread. A finished, echoed intent is history.
    @Test func finishedEchoedIntentDoesNotProtectAThread() throws {
        let controller = try controller()
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "old", labels: ["INBOX", "UNREAD"]))
        let action = try #require(try stage(.markRead, threadID: "old", controller: controller))
        try controller.completeAction(action)
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            request.predicate = NSPredicate(format: "actionID == %@", action.actionID)
            try #require(try context.fetch(request).first).setValue(false, forKey: "awaitingSyncEcho")
            try context.save()
        }

        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: [])

        #expect(try controller.threadProjection(accountID: Self.account.id, threadID: "old") == nil)
    }

    @Test func prunesOnlyTheRequestedAccount() throws {
        let controller = try controller()
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "shared", labels: ["INBOX"]))
        try controller.upsertSyncedThread(pruneSnapshot(accountID: Self.otherAccount.id, threadID: "shared", labels: ["INBOX"]))

        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: [])

        #expect(try inbox(controller).isEmpty)
        #expect(try inbox(controller, Self.otherAccount.id) == ["shared"])
        #expect(try controller.messageIDsForThread(accountID: Self.otherAccount.id, threadID: "shared") == ["shared-m1"])
        #expect(try controller.attachments(accountID: Self.otherAccount.id, messageID: "shared-m1").count == 1)
    }

    /// The sync loop can prune again on the next full pass; the second pass must change nothing.
    @Test func pruningTwiceMatchesPruningOnce() throws {
        let controller = try controller()
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "kept", labels: ["INBOX"]))
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "gone", labels: ["INBOX"]))
        try controller.upsertSyncedThread(pruneSnapshot(threadID: "restored", labels: ["TRASH"]))
        try stage(.untrash, threadID: "restored", controller: controller)

        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: ["kept"])
        let afterFirst = try inbox(controller)
        try controller.pruneInboxThreads(accountID: Self.account.id, keepingThreadIDs: ["kept"])

        #expect(afterFirst == ["kept", "restored"])
        #expect(try inbox(controller) == afterFirst)
    }
}

private func pruneSnapshot(
    accountID: String = "prune-a",
    threadID: String,
    labels: [String]
) -> MailSyncThreadSnapshot {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let messageID = "\(threadID)-m1"
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: threadID,
        historyID: "1",
        subject: "Prune",
        snippet: "Prune",
        labels: labels,
        categories: [],
        unread: labels.contains("UNREAD"),
        starred: false,
        archived: !labels.contains("INBOX"),
        lastMessageAt: date,
        messages: [MailSyncMessageSnapshot(
            gmailMessageID: messageID,
            threadID: threadID,
            rfcMessageID: "<\(messageID)@local.test>",
            inReplyTo: nil,
            references: [],
            senderName: "Ada",
            senderEmail: "ada@local.test",
            recipients: [],
            date: date,
            subject: "Prune",
            bodyPreview: "Prune",
            bodyHTML: "<p>Prune</p>",
            bodyText: "Prune",
            sanitizedHTML: "<p>Prune</p>",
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
