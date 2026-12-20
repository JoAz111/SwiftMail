// SPDX-License-Identifier: MIT
//
// Executable tests for the ID-only Inbox read that full-sync change detection uses. Detection
// compares the Inbox's thread identity and order before and after the sync. It used to project
// the whole Inbox (every row built into a `MailThread`, paged by offset) twice per full sync. The
// ID read must return exactly the IDs, in exactly the order, that the projection shows, or a full
// sync would report a change the user can't see (or miss one they can).

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct PersistenceInboxIDsTests {
    private static let accountID = "inbox-ids"

    /// Inserts a thread row directly, so the fixture can include legacy and stale-projection rows.
    private func insertThread(
        _ threadID: String,
        accountID: String = Self.accountID,
        labels: [String],
        lastMessageAt: Date,
        snoozedUntil: Date? = nil,
        mailboxIndexVersion: Int64 = 1,
        projectionVersion: Int64 = MailPersistenceController.threadProjectionVersion,
        in context: NSManagedObjectContext
    ) {
        let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
        let set = Set(labels)
        thread.setValue(accountID, forKey: "accountID")
        thread.setValue(threadID, forKey: "threadID")
        thread.setValue("Subject \(threadID)", forKey: "subject")
        thread.setValue(lastMessageAt, forKey: "lastMessageAt")
        thread.setValue(String(data: try! JSONEncoder().encode(labels), encoding: .utf8), forKey: "labels")
        thread.setValue(snoozedUntil, forKey: "snoozedUntil")
        thread.setValue(MailPersistenceController.isArchived(set), forKey: "archived")
        thread.setValue(mailboxIndexVersion, forKey: "mailboxIndexVersion")
        thread.setValue(projectionVersion, forKey: "projectionVersion")
        if mailboxIndexVersion == 1 {
            thread.setValue(set.contains("INBOX"), forKey: "inInbox")
            thread.setValue(set.contains("SPAM"), forKey: "inSpam")
            thread.setValue(set.contains("TRASH"), forKey: "inTrash")
        }
    }

    @Test func matchesTheInboxProjectionsIDsAndOrder() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.newBackgroundContext()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        try context.performAndWait {
            // More than two 50-row projection pages, with date ties broken by thread ID.
            for index in 0..<120 {
                insertThread(
                    String(format: "inbox-%03d", index),
                    labels: ["INBOX"],
                    lastMessageAt: base.addingTimeInterval(TimeInterval(-(index / 3) * 60)),
                    in: context
                )
            }
            insertThread("archived", labels: [], lastMessageAt: base, in: context)
            insertThread("spam", labels: ["INBOX", "SPAM"], lastMessageAt: base, in: context)
            insertThread("trash", labels: ["INBOX", "TRASH"], lastMessageAt: base, in: context)
            insertThread("snoozed", labels: ["INBOX"], lastMessageAt: base, snoozedUntil: base.addingTimeInterval(3_600), in: context)
            insertThread("legacy-inbox", labels: ["INBOX"], lastMessageAt: base.addingTimeInterval(30), mailboxIndexVersion: 0, in: context)
            insertThread("legacy-archived", labels: [], lastMessageAt: base.addingTimeInterval(30), mailboxIndexVersion: 0, in: context)
            insertThread("stale-projection", labels: ["INBOX"], lastMessageAt: base.addingTimeInterval(-3_600), projectionVersion: 1, in: context)
            insertThread("inbox-000", accountID: "other-account", labels: ["INBOX"], lastMessageAt: base, in: context)
            insertThread("other-only", accountID: "other-account", labels: ["INBOX"], lastMessageAt: base, in: context)
            try context.save()
        }

        let projected = try controller.threadProjection(accountID: Self.accountID, mailbox: .inbox).map(\.id)
        let ids = try controller.inboxThreadIDs(accountID: Self.accountID)

        #expect(projected.count == 122)
        #expect(ids == projected)
        #expect(!ids.contains("other-only"))
    }

    @Test func emptyInboxReadsAsEmpty() throws {
        let controller = try MailPersistenceController(inMemory: true)
        #expect(try controller.inboxThreadIDs(accountID: Self.accountID).isEmpty)
    }

    /// The point of the ID read: it never builds row projections. Rows cached before the current
    /// projection version make the projection path fetch their messages page by page.
    @Test func readsIDsWithoutBuildingRowProjections() throws {
        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var batches: [Int] = []
        }
        let recorder = Recorder()
        let controller = try MailPersistenceController(
            inMemory: true,
            projectionCompatibilityBatchObserver: { count in recorder.lock.withLock { recorder.batches.append(count) } }
        )
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            for index in 0..<60 {
                insertThread(
                    "stale-\(index)",
                    labels: ["INBOX"],
                    lastMessageAt: Date(timeIntervalSince1970: TimeInterval(1_800_000_000 - index)),
                    projectionVersion: 1,
                    in: context
                )
            }
            try context.save()
        }

        let ids = try controller.inboxThreadIDs(accountID: Self.accountID)
        #expect(ids.count == 60)
        #expect(recorder.lock.withLock { recorder.batches }.isEmpty)

        _ = try controller.threadProjection(accountID: Self.accountID, mailbox: .inbox)
        #expect(recorder.lock.withLock { recorder.batches } == [50, 10])
    }
}
