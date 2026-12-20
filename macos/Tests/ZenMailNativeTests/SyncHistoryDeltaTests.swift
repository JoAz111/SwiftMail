// SPDX-License-Identifier: MIT
//
// This file contains executable tests for incremental sync from Gmail history. A label-only change
// is applied to the cached messages directly instead of refetching the thread (network, CPU, and a
// full-thread write per change); a record the thread already contains is skipped; a thread Gmail
// deleted is removed locally instead of forcing a full resync; and an identical re-read writes
// nothing, so idle passes do not churn the store.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct SyncHistoryDeltaTests {
    @Test func labelOnlyHistoryAppliesWithoutRefetchingTheThread() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        try cache(persistence, thread: "thread-2", message: "msg-2", labels: ["INBOX", "UNREAD"], historyID: "100")
        let service = RecordingSyncService(
            historyPages: [try decodeHistoryPage(historyID: "120", nextPageToken: nil, history: [
                labelRecord("110", key: "labelsRemoved", thread: "thread-2", message: "msg-2", labels: ["INBOX"]),
            ])],
            rawThreads: [:]
        )
        let recorder = EventRecorder()
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        await sync.observeEvents { recorder.record($0) }

        try await sync.sync(account: testAccount)

        // Archived elsewhere: the change lands from history alone, with no thread fetch.
        #expect(await service.calls == ["history:100:nil"])
        #expect(try inbox(persistence).contains("thread-2") == false)
        #expect(try persistence.threadProjection(accountID: testAccount.id, threadID: "thread-2")?.isUnread == true)
        #expect(try persistence.accountSyncState(accountID: testAccount.id).historyID == "120")
        #expect(recorder.events.contains(EngineEvent(kind: .emailUpdated, accountID: testAccount.id, threadID: "thread-2", newCount: nil)))
    }

    /// History and thread reads race. A record at or below the thread's stored history ID is
    /// already in the cached thread; replaying it would undo a newer change.
    @Test func historyRecordTheThreadAlreadyContainsIsSkipped() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        try cache(persistence, thread: "thread-2", message: "msg-2", labels: ["INBOX"], historyID: "130")
        let service = RecordingSyncService(
            historyPages: [try decodeHistoryPage(historyID: "140", nextPageToken: nil, history: [
                labelRecord("110", key: "labelsRemoved", thread: "thread-2", message: "msg-2", labels: ["INBOX"]),
            ])],
            rawThreads: [:]
        )

        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service }).sync(account: testAccount)

        #expect(try inbox(persistence).contains("thread-2"))
    }

    @Test func labelChangeOnAnUncachedMessageFetchesTheThread() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        try cache(persistence, thread: "thread-2", message: "msg-2", labels: ["INBOX"], historyID: "100")
        let service = RecordingSyncService(
            historyPages: [try decodeHistoryPage(historyID: "120", nextPageToken: nil, history: [
                labelRecord("110", key: "labelsAdded", thread: "thread-2", message: "msg-unseen", labels: ["STARRED"]),
            ])],
            rawThreads: ["thread-2": makeRawThread(
                id: "thread-2", historyID: "110", messageID: "msg-2", labels: ["INBOX", "STARRED"],
                internalDate: "1718114400000", dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
            )]
        )

        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service }).sync(account: testAccount)

        #expect(await service.calls == ["history:100:nil", "fetchThread:thread-2"])
        #expect(try persistence.threadProjection(accountID: testAccount.id, threadID: "thread-2")?.isStarred == true)
    }

    /// A thread Gmail deleted used to force a resync of the whole mailbox on every pass, and a
    /// deleted thread outside the Inbox stayed cached. It is now removed locally.
    @Test func threadStillMissingAfterRetryIsDeletedWithoutAFullResync() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        try cache(persistence, thread: "thread-gone", message: "msg-1", labels: ["INBOX"], historyID: "100")
        let service = RecordingSyncService(
            historyPages: [try decodeHistoryPage(historyID: "120", nextPageToken: nil, history: [[
                "id": "110",
                "messagesDeleted": [["message": ["id": "msg-1", "threadId": "thread-gone"]]],
            ]])],
            rawThreads: [:],
            rawThreadErrors: ["thread-gone": GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: .permanentFailure, statusCode: 404, summary: "status=404"
            ))]
        )

        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service }).sync(account: testAccount)

        #expect(await service.calls == ["history:100:nil", "fetchThread:thread-gone", "fetchThread:thread-gone"])
        #expect(try persistence.threadProjection(accountID: testAccount.id, threadID: "thread-gone") == nil)
        #expect(try persistence.accountSyncState(accountID: testAccount.id).historyID == "120")
    }

    /// The cursor must be read before listing: a change Gmail records while a long full sync lists
    /// and fetches is then replayed by the next incremental pass instead of being skipped.
    @Test func fullSyncReadsTheHistoryCursorBeforeListing() async throws {
        let persistence = try seededPersistence(historyID: nil, needsFullSync: true)
        let service = RecordingSyncService(rawThreads: [:], accountHistoryID: "300")

        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service }).fullSync(account: testAccount)

        #expect(await service.calls.first == "accountHistory")
        #expect(try persistence.accountSyncState(accountID: testAccount.id).historyID == "300")
    }

    /// Idle passes re-read unchanged mail. Rewriting identical rows wastes CPU and energy and
    /// wakes every observer, so an identical re-read must leave the rows untouched.
    @Test func identicalReReadWritesNothing() throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let snapshot = try hydratedSnapshotWithAttachment()
        try persistence.upsertSyncedThread(snapshot)
        let first = try rowState(persistence)

        try persistence.upsertSyncedThread(snapshot)

        #expect(try rowState(persistence) == first)
    }


    /// Applying history is a Gmail read like a thread fetch: an intent Gmail accepted before the
    /// history was read retires, after which a later remote change is authoritative again.
    @Test func historyReadRetiresAcceptedIntents() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        try cache(persistence, thread: "thread-2", message: "msg-2", labels: ["INBOX"], historyID: "100")
        let requestID = UUID()
        let payload = NativeUserActionPayload(threadID: "thread-2", messageIDs: ["msg-2"], until: nil)
        _ = try persistence.stageMailboxIntent(
            accountID: testAccount.id, kind: .archive, dedupeKey: "archive:thread-2",
            payload: payload, operationRequestID: requestID
        )
        _ = try await NativeActionQueue(persistence: persistence, serviceFactory: { _ in AcceptingActionService() })
            .enqueueAndRun(
                kind: .archive, targetID: "thread-2", dedupeKey: "archive:thread-2",
                payload: payload, account: testAccount, requestID: requestID
            )

        _ = try persistence.applyHistoryLabelDeltas(
            accountID: testAccount.id,
            [MailHistoryLabelDelta(historyID: 110, threadID: "thread-2", messageID: "msg-2", added: [], removed: ["INBOX"])],
            fetchEpoch: try persistence.beginSyncRead()
        )
        #expect(try inbox(persistence).contains("thread-2") == false)

        _ = try persistence.applyHistoryLabelDeltas(
            accountID: testAccount.id,
            [MailHistoryLabelDelta(historyID: 120, threadID: "thread-2", messageID: "msg-2", added: ["INBOX"], removed: [])],
            fetchEpoch: try persistence.beginSyncRead()
        )
        #expect(try inbox(persistence).contains("thread-2"))
    }
}

// MARK: - Fixtures

private func cache(
    _ persistence: MailPersistenceController,
    thread: String,
    message: String,
    labels: [String],
    historyID: String
) throws {
    try persistence.upsertSyncedThread(MailSyncMapper().snapshot(
        from: makeRawThread(
            id: thread, historyID: historyID, messageID: message, labels: labels,
            internalDate: "1718107200000", dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
        ),
        accountID: testAccount.id,
        fetchEpoch: try persistence.beginSyncRead()
    ))
}

private func labelRecord(
    _ id: String,
    key: String,
    thread: String,
    message: String,
    labels: [String]
) -> [String: Any] {
    ["id": id, key: [["message": ["id": message, "threadId": thread], "labelIds": labels]]]
}

private func inbox(_ persistence: MailPersistenceController) throws -> Set<String> {
    Set(try persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).map(\.id))
}

private func hydratedSnapshotWithAttachment() throws -> MailSyncThreadSnapshot {
    let snapshot = try MailSyncMapper().snapshot(
        from: makeRawThread(
            id: "thread-1", historyID: "100", messageID: "msg-1", labels: ["INBOX"],
            internalDate: "1718107200000", dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
        ),
        accountID: testAccount.id,
        fetchEpoch: 1
    )
    return MailSyncThreadSnapshot(
        accountID: snapshot.accountID,
        threadID: snapshot.threadID,
        historyID: snapshot.historyID,
        subject: snapshot.subject,
        snippet: snapshot.snippet,
        labels: snapshot.labels,
        categories: snapshot.categories,
        unread: snapshot.unread,
        starred: snapshot.starred,
        archived: snapshot.archived,
        lastMessageAt: snapshot.lastMessageAt,
        messages: snapshot.messages,
        attachments: [MailSyncAttachmentSnapshot(
            gmailMessageID: "msg-1", attachmentID: "att-1", filename: "report.pdf",
            mimeType: "application/pdf", sizeBytes: 1_024, contentID: nil, inline: false
        )]
    )
}

private struct RowState: Equatable {
    let updatedAt: Date?
    let revision: Int64?
    let attachmentObjectIDs: [NSManagedObjectID]
}

private func rowState(_ persistence: MailPersistenceController) throws -> RowState {
    let context = persistence.container.newBackgroundContext()
    return try context.performAndWait {
        let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        threadRequest.predicate = NSPredicate(format: "threadID == %@", "thread-1")
        let thread = try context.fetch(threadRequest).first
        let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
        attachmentRequest.predicate = NSPredicate(format: "gmailMessageID == %@", "msg-1")
        return RowState(
            updatedAt: thread?.value(forKey: "updatedAt") as? Date,
            revision: thread?.value(forKey: "mailboxMutationRevision") as? Int64,
            attachmentObjectIDs: try context.fetch(attachmentRequest).map(\.objectID)
        )
    }
}

private struct AcceptingActionService: NativeGmailActionService {
    func batchModifyMessages(ids: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {}
    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {}
}
