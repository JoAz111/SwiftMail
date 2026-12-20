// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Persistence Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import SQLite3
import Testing
@testable import ZenMailNative

private let fixedPersistenceRequestID = UUID(
    uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"
)!

private func executeSQLiteAtURL(_ sql: String, url: URL) throws {
    var database: OpaquePointer?
    let openResult = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
    defer { sqlite3_close(database) }
    guard openResult == SQLITE_OK, let database else {
        throw NSError(domain: "ZenMailPersistenceFixture", code: Int(openResult))
    }
    let result = sqlite3_exec(database, sql, nil, nil, nil)
    guard result == SQLITE_OK else {
        throw NSError(
            domain: "ZenMailPersistenceFixture",
            code: Int(result),
            userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))]
        )
    }
}

private func sqliteIndexNames(table: String, url: URL) throws -> [String] {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
        throw NSError(domain: "ZenMailPersistenceFixture", code: 1)
    }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    let sql = "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = '\(table)' AND sql IS NOT NULL"
    guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
        throw NSError(domain: "ZenMailPersistenceFixture", code: 2)
    }
    var names: [String] = []
    while sqlite3_step(statement) == SQLITE_ROW {
        if let name = sqlite3_column_text(statement, 0) { names.append(String(cString: name)) }
    }
    return names
}

private enum PersistenceSnapshotValue: Equatable {
    case data(Data)
    case date(TimeInterval)
    case number(type: String, value: String)
    case string(String)
    case null
}

private actor PersistenceRaceBarrier {
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if continuations.count == 1 {
            let first = continuations.removeFirst()
            first.resume()
            return
        }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }
}

private final class PersistenceSequenceClock: MailOperationWallClock, @unchecked Sendable {
    private let lock = NSLock()
    private var dates: [Date]
    private var storedCallCount = 0

    init(_ dates: [Date]) {
        self.dates = dates
    }

    var callCount: Int { lock.withLock { storedCallCount } }

    func now() -> Date {
        lock.withLock {
            storedCallCount += 1
            return dates.isEmpty ? .distantFuture : dates.removeFirst()
        }
    }
}

private func makeProjectionSnapshot(
    accountID: String,
    threadID: String,
    messageID: String,
    subject: String = "Subject",
    snippet: String = "Snippet",
    senderEmail: String? = nil,
    timestamp: TimeInterval = 1,
    messageCount: Int = 1,
    labels: [String] = ["INBOX"],
    bodyHTML: String = "",
    bodyText: String? = nil
) -> MailSyncThreadSnapshot {
    let date = Date(timeIntervalSince1970: timestamp)
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: threadID,
        historyID: "1",
        subject: subject,
        snippet: snippet,
        labels: labels,
        categories: [],
        unread: true,
        starred: labels.contains("STARRED"),
        archived: false,
        lastMessageAt: date,
        messages: (0..<messageCount).map { index in MailSyncMessageSnapshot(
            gmailMessageID: messageCount == 1 ? messageID : "\(messageID)-\(index)",
            threadID: threadID,
            rfcMessageID: nil,
            inReplyTo: nil,
            references: [],
            senderName: nil,
            senderEmail: senderEmail ?? (accountID == "projection-b" ? "b@example.com" : "a@example.com"),
            recipients: [],
            date: date,
            subject: subject,
            bodyPreview: snippet,
            bodyHTML: bodyHTML,
            bodyText: bodyText,
            sanitizedHTML: bodyHTML,
            labels: labels
        ) },
        attachments: []
    )
}

@Test func starredLabelProjectsToThreadState() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let snapshot = makeProjectionSnapshot(
        accountID: "projection-a",
        threadID: "starred-thread",
        messageID: "starred-message",
        labels: ["INBOX", "STARRED"]
    )

    try controller.upsertSyncedThread(snapshot)

    let thread = try #require(try controller.threadProjection(
        accountID: snapshot.accountID,
        threadID: snapshot.threadID
    ))
    #expect(thread.isStarred)
}

@Test func starredMailboxFiltersTheStarredLabel() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let starred = makeProjectionSnapshot(
        accountID: "projection-a",
        threadID: "starred-thread",
        messageID: "starred-message",
        labels: ["INBOX", "STARRED"]
    )
    let unstarred = makeProjectionSnapshot(
        accountID: "projection-a",
        threadID: "plain-thread",
        messageID: "plain-message"
    )
    try controller.upsertSyncedThread(starred)
    try controller.upsertSyncedThread(unstarred)

    let threads = try controller.threadProjection(accountID: "projection-a", mailbox: .starred)

    #expect(threads.map(\.id) == ["starred-thread"])
}

@Test func dirtyThreadProjectionBatchesIDsAndPreservesAccountIsolation() throws {
    // Engine sync events arrive as a set of thread IDs. One Core Data fetch
    // must resolve that bounded delta without leaking a same-ID row owned by
    // another signed-in account.
    let controller = try MailPersistenceController(inMemory: true)
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: "projection-a",
        threadID: "first",
        messageID: "first-message",
        subject: "First"
    ))
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: "projection-a",
        threadID: "second",
        messageID: "second-message",
        subject: "Second"
    ))
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: "projection-b",
        threadID: "first",
        messageID: "other-message",
        subject: "Other account"
    ))

    let rows = try controller.threadProjections(
        accountID: "projection-a",
        threadIDs: ["missing", "second", "first"]
    )

    #expect(Set(rows.map(\.id)) == ["first", "second"])
    #expect(rows.first(where: { $0.id == "first" })?.subject == "First")
}

@Test func readingPaneProjectionBatchesMessagesAndAccountScopedAttachments() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let accountA = "reading-a"
    let accountB = "reading-b"
    try controller.upsertSyncedThread(
        attachmentRepairSnapshot(accountID: accountA, messageID: "message", attachmentID: "attachment-a")
    )
    try controller.upsertSyncedThread(
        attachmentRepairSnapshot(accountID: accountB, messageID: "message", attachmentID: "attachment-b")
    )

    let snapshot = try controller.readingPaneProjection(
        accountID: accountA,
        threadID: "thread-\(accountA)-message"
    )

    #expect(snapshot.messages.map(\.id) == ["message"])
    #expect(snapshot.attachmentsByMessageID["message"]?.map(\.id) == ["attachment-a"])
    #expect(snapshot.attachmentsByMessageID["message"]?.first?.messageID == "message")
}

@Test func eightyMessageReadingPaneProjectionStaysBelowTheStagingGate() throws {
    // Staging older bodies adds disclosure state, cache invalidation, and more
    // Core Data trips. Keep the simpler atomic projection while a realistic
    // local 80-message thread remains below the agreed 8 ms p95 threshold.
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("zenmail-reading-pane-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = try MailPersistenceController(
        storeURL: directory.appendingPathComponent("mail.sqlite")
    )
    let body = "<p>\(String(repeating: "0123456789abcdef", count: 1_024))</p>"
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: "projection-performance",
        threadID: "long-thread",
        messageID: "long-message",
        messageCount: 80,
        bodyHTML: body,
        bodyText: String(repeating: "body ", count: 1_024)
    ))

    _ = try controller.readingPaneProjection(
        accountID: "projection-performance",
        threadID: "long-thread"
    )
    let clock = ContinuousClock()
    var samples: [Duration] = []
    for _ in 0..<20 {
        let started = clock.now
        let snapshot = try controller.readingPaneProjection(
            accountID: "projection-performance",
            threadID: "long-thread"
        )
        samples.append(started.duration(to: clock.now))
        #expect(snapshot.messages.count == 80)
    }
    samples.sort()
    let p95 = samples[18]

    #expect(
        p95 < .milliseconds(8),
        "Staged projection is justified only when the 80-message local p95 exceeds 8 ms; measured \(p95)"
    )
}

@Test func contactIndexBackfillIsOneTimeAndAutocompleteNeverNeedsMessageParsing() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let snapshot = makeProjectionSnapshot(
        accountID: "contacts",
        threadID: "thread",
        messageID: "message",
        senderEmail: "Alice@Example.com"
    )
    try controller.upsertSyncedThread(snapshot)

    let context = controller.newBackgroundContext()
    try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ContactIndex")
        for row in try context.fetch(request) { context.delete(row) }
        try context.save()
    }
    #expect(try controller.contacts(accountID: "contacts", query: "example.com", limit: 20) == [])

    try controller.backfillContactIndexIfNeeded(accountID: "contacts")
    try controller.backfillContactIndexIfNeeded(accountID: "contacts")

    #expect(try controller.contacts(accountID: "contacts", query: "example.com", limit: 20) == [
        Contact(email: "alice@example.com", name: nil),
    ])
    let count = try context.performAndWait {
        context.refreshAllObjects()
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "ContactIndex")
        return try context.count(for: request)
    }
    #expect(count == 1)
}

@Test func mailboxIndexMigrationKeepsSentAndDraftOutOfAllMail() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let accountID = "mailbox-index"
    let rows: [(String, [String], TimeInterval)] = [
        ("inbox", ["INBOX"], 6),
        ("sent", ["SENT"], 5),
        ("starred", ["INBOX", "STARRED"], 4),
        ("draft", ["DRAFT"], 3),
        ("spam", ["SPAM"], 2),
        ("trash", ["TRASH"], 1),
    ]
    for row in rows {
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: accountID,
            threadID: row.0,
            messageID: "message-\(row.0)",
            timestamp: row.2,
            labels: row.1
        ))
    }
    let context = controller.newBackgroundContext()
    try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(format: "accountID == %@", accountID)
        for thread in try context.fetch(request) {
            thread.setValue(Int64(0), forKey: "mailboxIndexVersion")
            for key in ["inInbox", "inSent", "inDraft", "inSpam", "inTrash"] {
                thread.setValue(false, forKey: key)
            }
        }
        try context.save()
    }

    func ids(_ mailbox: Mailbox) throws -> [String] {
        try controller.threadProjectionPage(
            accountID: accountID,
            mailbox: mailbox,
            direction: .newest,
            limit: 20
        ).threads.map(\.id)
    }
    let expected: [Mailbox.ID: [String]] = [
        Mailbox.inbox.id: ["inbox", "starred"],
        Mailbox.sent.id: ["sent"],
        Mailbox.starred.id: ["starred"],
        Mailbox.drafts.id: ["draft"],
        Mailbox.spam.id: ["spam"],
        Mailbox.trash.id: ["trash"],
        // ZenMail's All Mail is received history. Outgoing and unfinished
        // messages remain exclusive to Sent and Drafts before and after the
        // indexed-mailbox migration.
        Mailbox.allMail.id: ["inbox", "starred"],
    ]
    for mailbox in [Mailbox.inbox, .sent, .starred, .drafts, .spam, .trash, .allMail] {
        #expect(try ids(mailbox) == expected[mailbox.id])
    }

    while try !controller.advanceMailboxIndexMigration(batchLimit: 2) {}

    for mailbox in [Mailbox.inbox, .sent, .starred, .drafts, .spam, .trash, .allMail] {
        #expect(try ids(mailbox) == expected[mailbox.id])
    }
    let allRowsMigrated = try context.performAndWait {
        context.refreshAllObjects()
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(format: "accountID == %@", accountID)
        return try context.fetch(request).allSatisfy {
            $0.value(forKey: "mailboxIndexVersion") as? Int64 == 1
        }
    }
    #expect(allRowsMigrated)
}

/// Keyset pages must remain deterministic across equal timestamps and both directions.
@Test func threadProjectionPagesUseStableAdjacentCursorBoundaries() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let accountID = "paged-projection"
    let rows: [(id: String, timestamp: TimeInterval)] = [
        ("newest", 600),
        ("tie-a", 500),
        ("tie-b", 500),
        ("tie-c", 500),
        ("older", 400),
        ("oldest", 300),
    ]
    for row in rows {
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: accountID,
            threadID: row.id,
            messageID: "message-\(row.id)",
            timestamp: row.timestamp
        ))
    }

    let newest = try controller.threadProjectionPage(
        accountID: accountID,
        mailbox: .allMail,
        direction: .newest,
        limit: 3
    )
    #expect(newest.threads.map(\.id) == ["newest", "tie-a", "tie-b"])
    #expect(newest.hasMore)

    let older = try controller.threadProjectionPage(
        accountID: accountID,
        mailbox: .allMail,
        direction: .older(than: MailThreadCursor(thread: try #require(newest.threads.last))),
        limit: 3
    )
    #expect(older.threads.map(\.id) == ["tie-c", "older", "oldest"])
    #expect(!older.hasMore)

    let newer = try controller.threadProjectionPage(
        accountID: accountID,
        mailbox: .allMail,
        direction: .newer(than: MailThreadCursor(thread: try #require(older.threads.first))),
        limit: 2
    )
    #expect(newer.threads.map(\.id) == ["tie-a", "tie-b"])
    #expect(newer.hasMore)
}

/// Label paging and unread totals must preserve scope without full row projection.
@Test func threadProjectionPagesRespectLabelScopeAndExactUnreadCount() throws {
    let controller = try MailPersistenceController(inMemory: true)
    let accountID = "paged-label"
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: accountID,
        threadID: "label-new",
        messageID: "message-label-new",
        timestamp: 30,
        labels: ["INBOX", "UNREAD", "Label_Project"]
    ))
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: accountID,
        threadID: "other",
        messageID: "message-other",
        timestamp: 20,
        labels: ["INBOX", "UNREAD"]
    ))
    try controller.upsertSyncedThread(makeProjectionSnapshot(
        accountID: accountID,
        threadID: "label-old",
        messageID: "message-label-old",
        timestamp: 10,
        labels: ["INBOX", "UNREAD", "Label_Project"]
    ))

    let page = try controller.threadProjectionPage(
        accountID: accountID,
        labelID: "Label_Project",
        direction: .newest,
        limit: 1
    )
    #expect(page.threads.map(\.id) == ["label-new"])
    #expect(page.hasMore)
    #expect(try controller.unreadThreadCount(accountID: accountID, mailbox: .inbox) == 3)
}

private func makeMailOperationClaim(
    accountID: String,
    operationID: String,
    requestID: UUID,
    recoveryDraftID: String? = nil
) -> MailOperationClaimRequest {
    MailOperationClaimRequest(
        accountID: accountID,
        requestID: requestID,
        operationID: operationID,
        inputFingerprint: "fingerprint-\(operationID)",
        resourceKind: "draft",
        recoveryDraftID: recoveryDraftID,
        audit: MailOperationAuditMetadata(
            accountHash: "account-hash",
            resourceHashes: [MailOperationResourceHash(kind: "draft", hash: "draft-hash")],
            actorKind: "user",
            actorSessionHash: nil,
            risk: operationID == "deleteDraft" ? .destructive : .draftWrite
        )
    )
}

private func makeThreadRecencySearchSnapshot(accountID: String) -> MailSyncThreadSnapshot {
    let latestDate = Date(timeIntervalSince1970: 100)
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: "newest-by-thread",
        historyID: "recency",
        subject: "Unrelated",
        snippet: "No query here",
        labels: ["INBOX"],
        categories: [],
        unread: true,
        starred: false,
        archived: false,
        lastMessageAt: latestDate,
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: "old-matching-message",
                threadID: "newest-by-thread",
                rfcMessageID: nil,
                inReplyTo: nil,
                references: [],
                senderName: nil,
                senderEmail: "recency-match@example.com",
                recipients: [],
                date: Date(timeIntervalSince1970: 1),
                subject: "Unrelated",
                bodyPreview: "No query here",
                bodyHTML: "",
                bodyText: nil,
                sanitizedHTML: "",
                labels: ["INBOX"]
            ),
            MailSyncMessageSnapshot(
                gmailMessageID: "new-nonmatching-message",
                threadID: "newest-by-thread",
                rfcMessageID: nil,
                inReplyTo: nil,
                references: [],
                senderName: nil,
                senderEmail: "different@example.com",
                recipients: [],
                date: latestDate,
                subject: "Unrelated",
                bodyPreview: "No query here",
                bodyHTML: "",
                bodyText: nil,
                sanitizedHTML: "",
                labels: ["INBOX"]
            ),
        ],
        attachments: []
    )
}

private func makeLatestMessageSnapshot(
    accountID: String,
    messagePrefix: String
) -> MailSyncThreadSnapshot {
    let latestDate = Date(timeIntervalSince1970: 200)
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: "latest",
        historyID: "latest-history",
        subject: "Latest",
        snippet: "Latest message",
        labels: ["INBOX"],
        categories: [],
        unread: true,
        starred: false,
        archived: false,
        lastMessageAt: latestDate,
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: "\(messagePrefix)-old",
                threadID: "latest",
                rfcMessageID: nil,
                inReplyTo: nil,
                references: [],
                senderName: nil,
                senderEmail: "sender@example.com",
                recipients: [],
                date: Date(timeIntervalSince1970: 100),
                subject: "Latest",
                bodyPreview: "Old",
                bodyHTML: "<p>Old</p>",
                bodyText: "Old",
                sanitizedHTML: "<p>Old</p>",
                labels: ["INBOX"]
            ),
            MailSyncMessageSnapshot(
                gmailMessageID: "\(messagePrefix)-a-tie",
                threadID: "latest",
                rfcMessageID: nil,
                inReplyTo: nil,
                references: [],
                senderName: nil,
                senderEmail: "sender@example.com",
                recipients: [],
                date: latestDate,
                subject: "Latest",
                bodyPreview: "Tie A",
                bodyHTML: "<p>Tie A</p>",
                bodyText: "Tie A",
                sanitizedHTML: "<p>Tie A</p>",
                labels: ["INBOX"]
            ),
            MailSyncMessageSnapshot(
                gmailMessageID: "\(messagePrefix)-z-tie",
                threadID: "latest",
                rfcMessageID: nil,
                inReplyTo: nil,
                references: [],
                senderName: nil,
                senderEmail: "sender@example.com",
                recipients: [],
                date: latestDate,
                subject: "Latest",
                bodyPreview: "Tie Z",
                bodyHTML: "<p>Tie Z</p>",
                bodyText: "Tie Z",
                sanitizedHTML: "<p>Tie Z</p>",
                labels: ["INBOX"]
            ),
        ],
        attachments: []
    )
}

/// Serialized because every test constructs its own Core Data stack
/// (`NSPersistentContainer`/`NSPersistentStoreCoordinator`). Swift Testing
/// runs `@Test` functions concurrently on background threads by default, and
/// Core Data's store loading, validation, and `viewContext` (main-queue-
/// confined) are not safe under that concurrency — running many independent
/// stacks in parallel causes nondeterministic failures (`.nilError` from
/// `loadPersistentStores`, spurious `NSCocoaErrorDomain` validation errors,
/// stale reads) that land on arbitrary steps in arbitrary tests, not on any
/// one test's logic. Confirmed: 0 failures across 40 runs with
/// `swift test --no-parallel` vs. roughly 1-in-10 to 1-in-15 with default
/// parallel scheduling.
///
/// Contract: `viewContext` is main-queue-confined; every touch goes through
/// `performAndWait` — direct access from test worker threads races the
/// background-merge machinery (crash: NSException in
/// `_postRefreshedObjectsNotification`).
@Suite(.serialized)
struct NativePersistenceTests {
    @Test func autosaveStagingPreservesTombstoneAndDeletePendingAuthority() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        func request(_ draftID: String, subject: String) -> DraftSaveRequest {
            DraftSaveRequest(
                draftID: draftID,
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: [], cc: [], bcc: [],
                subject: subject,
                bodyHTML: "<p>\(subject)</p>"
            )
        }

        _ = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request("terminal", subject: "Original terminal")
        )
        try persistence.tombstoneDraft(accountID: testAccount.id, draftID: "terminal")

        _ = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request("pending", subject: "Original pending")
        )
        let context = persistence.newBackgroundContext()
        try context.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            fetch.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@",
                testAccount.id,
                "pending"
            )
            let draft = try #require(try context.fetch(fetch).first)
            draft.setValue("deletePending", forKey: "syncState")
            draft.setValue(UUID().uuidString, forKey: "pendingOperationRequestID")
            draft.setValue("dirty", forKey: "preDeleteSyncState")
            try context.save()
        }

        _ = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request("terminal", subject: "Must not resurrect")
        )
        let pending = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request("pending", subject: "Must not rewrite")
        )
        let recovery = try persistence.draftRecoveryBatch(accountID: testAccount.id, limit: 10)
        let terminal = try #require(recovery.first { $0.draftID == "terminal" })

        #expect(terminal.subject == "Original terminal")
        #expect(pending.subject == "Original pending")
        #expect(pending.syncState == .deletePending)
    }

    @Test func autosaveStagingUpdatesCreateUncertainContentWithoutClearingState() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let initial = DraftSaveRequest(
            draftID: "uncertain-edit", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Initial", bodyHTML: "<p>Initial</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: initial,
            syncState: .createUncertain
        )
        let edited = DraftSaveRequest(
            draftID: initial.draftID, mode: .replyAll, threadID: "thread-new",
            replyToRFCMessageID: "<reply@example.test>",
            to: ["to@example.test"], cc: ["cc@example.test"], bcc: ["bcc@example.test"],
            subject: "Edited", bodyHTML: "<p>Edited</p>",
            attachments: [OutgoingAttachment(
                id: "attachment", filename: "note.txt", mimeType: "text/plain", byteCount: 4
            )]
        )

        let saved = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: edited)

        #expect(saved.syncState == .createUncertain)
        #expect(saved.mode == edited.mode)
        #expect(saved.threadID == edited.threadID)
        #expect(saved.replyToRFCMessageID == edited.replyToRFCMessageID)
        #expect(saved.to == edited.to)
        #expect(saved.cc == edited.cc)
        #expect(saved.bcc == edited.bcc)
        #expect(saved.subject == edited.subject)
        #expect(saved.bodyHTML == edited.bodyHTML)
        #expect(saved.attachments == edited.attachments)
    }

    @Test func matchingRemoteDraftCompletionMarksSnapshotSynchronized() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let sent = DraftSaveRequest(
            draftID: "matching-completion", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["to@example.test"], cc: [], bcc: [],
            subject: "Matching", bodyHTML: "<p>Matching</p>"
        )
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: sent)

        let result = try persistence.completeDraftRemoteSave(
            accountID: testAccount.id,
            sentSnapshot: sent,
            gmailDraftID: "gmail-matching",
            threadID: "gmail-thread"
        )
        guard case .synchronized(let saved) = result else {
            Issue.record("an unchanged sent snapshot must become synchronized")
            return
        }

        #expect(saved.syncState == .synced)
        #expect(saved.gmailDraftID == "gmail-matching")
        #expect(saved.threadID == "gmail-thread")
    }

    @Test func staleRemoteDraftCompletionAssociatesIdentifierWithoutClearingNewerContent() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let sent = DraftSaveRequest(
            draftID: "stale-completion", mode: .reply, threadID: "thread-1",
            replyToRFCMessageID: "<original@example.test>",
            to: ["old@example.test"], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        let newer = DraftSaveRequest(
            draftID: sent.draftID, mode: sent.mode, threadID: sent.threadID,
            replyToRFCMessageID: sent.replyToRFCMessageID,
            to: ["new@example.test"], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: sent)
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: newer)

        let result = try persistence.completeDraftRemoteSave(
            accountID: testAccount.id,
            sentSnapshot: sent,
            gmailDraftID: "gmail-stale",
            threadID: sent.threadID
        )
        guard case .identifierAssociatedButNewerLocalContent(let saved) = result else {
            Issue.record("an older completion must not mark newer local content synchronized")
            return
        }

        #expect(saved.gmailDraftID == "gmail-stale")
        #expect(saved.syncState == .dirty)
        #expect(saved.to == newer.to)
        #expect(saved.subject == newer.subject)
        #expect(saved.bodyHTML == newer.bodyHTML)
    }

    @Test func malformedRecipientSnapshotCannotBeMarkedSynchronized() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let sent = DraftSaveRequest(
            draftID: "malformed-recipient-completion", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Malformed recipient", bodyHTML: "<p>Malformed recipient</p>"
        )
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: sent)

        let context = persistence.newBackgroundContext()
        try context.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            fetch.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@",
                testAccount.id,
                sent.draftID
            )
            let draft = try #require(try context.fetch(fetch).first)
            draft.setValue("{malformed", forKey: "toList")
            try context.save()
        }

        let result = try persistence.completeDraftRemoteSave(
            accountID: testAccount.id,
            sentSnapshot: sent,
            gmailDraftID: "gmail-malformed-recipient"
        )
        guard case .identifierAssociatedButNewerLocalContent(let saved) = result else {
            Issue.record("corrupt recipient JSON must never compare equal to an empty sent list")
            return
        }

        #expect(saved.gmailDraftID == "gmail-malformed-recipient")
        #expect(saved.syncState == .dirty)
    }

    @Test func attachmentProjectionFailureRollsBackRemoteCompletion() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let sent = DraftSaveRequest(
            draftID: "malformed-attachment-completion", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Malformed attachment", bodyHTML: "<p>Malformed attachment</p>"
        )
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: sent)

        let corruptingContext = persistence.newBackgroundContext()
        try corruptingContext.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            fetch.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@",
                testAccount.id,
                sent.draftID
            )
            let draft = try #require(try corruptingContext.fetch(fetch).first)
            draft.setValue("{malformed", forKey: "attachmentsJSON")
            try corruptingContext.save()
        }

        #expect(throws: MailPersistenceError.self) {
            _ = try persistence.completeDraftRemoteSave(
                accountID: testAccount.id,
                sentSnapshot: sent,
                gmailDraftID: "gmail-malformed-attachment"
            )
        }

        let verificationContext = persistence.newBackgroundContext()
        let storedState = try verificationContext.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            fetch.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@",
                testAccount.id,
                sent.draftID
            )
            let draft = try #require(try verificationContext.fetch(fetch).first)
            return (
                gmailDraftID: draft.value(forKey: "gmailDraftID") as? String,
                syncState: draft.value(forKey: "syncState") as? String
            )
        }
        #expect(storedState.gmailDraftID == nil)
        #expect(storedState.syncState == DraftSyncState.dirty.rawValue)
    }

    @Test func completionAfterTombstoneCannotClearTerminalState() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let sent = DraftSaveRequest(
            draftID: "terminal-completion", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Terminal", bodyHTML: "<p>Terminal</p>"
        )
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: sent)
        try persistence.tombstoneDraft(accountID: testAccount.id, draftID: sent.draftID)

        let result = try persistence.completeDraftRemoteSave(
            accountID: testAccount.id,
            sentSnapshot: sent,
            gmailDraftID: "gmail-terminal",
            threadID: "thread-terminal"
        )
        guard case .terminal(let saved) = result else {
            Issue.record("a remote completion must respect a local terminal tombstone")
            return
        }

        #expect(saved.syncState != .synced)
        #expect(saved.gmailDraftID == "gmail-terminal")
        #expect(try persistence.draft(accountID: testAccount.id, draftID: sent.draftID) == nil)
        #expect(try persistence.draftRecoveryBatch(accountID: testAccount.id, limit: 1).first?.draftID == sent.draftID)
    }

    @Test func terminalResponseLostCreateNeedsTwoNoMatchesSeparatedByGrace() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = DraftSaveRequest(
            draftID: "terminal-no-match", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Terminal", bodyHTML: "<p>Terminal</p>"
        )
        _ = try persistence.stageDraftSnapshot(accountID: testAccount.id, request: request)
        let createRequestID = UUID()
        _ = try persistence.reserveDraftRemoteCreate(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: createRequestID
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: createRequestID
        )
        try persistence.tombstoneDraft(accountID: testAccount.id, draftID: request.draftID)
        let firstPass = Date().addingTimeInterval(1)

        #expect(try persistence.recordTerminalDraftNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: firstPass,
            graceInterval: 30
        ) == .waiting)
        #expect(try persistence.recordTerminalDraftNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: firstPass.addingTimeInterval(29),
            graceInterval: 30
        ) == .waiting)
        #expect(try persistence.recordTerminalDraftNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: firstPass.addingTimeInterval(30),
            graceInterval: 30
        ) == .cleanupEligible)
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .tombstoned)
    }

    @Test func draftCreatedAtSurvivesEditsAndRestartProjection() throws {
        let (first, directory) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        try first.upsertAccount(testAccount, makeActive: true)
        let initial = DraftSaveRequest(
            draftID: "stable-created-at", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Initial", bodyHTML: "<p>Initial</p>"
        )
        let created = try first.stageDraftSnapshot(accountID: testAccount.id, request: initial)
        let edited = DraftSaveRequest(
            draftID: initial.draftID, mode: initial.mode, threadID: initial.threadID,
            replyToRFCMessageID: initial.replyToRFCMessageID,
            to: initial.to, cc: initial.cc, bcc: initial.bcc,
            subject: "Edited", bodyHTML: "<p>Edited</p>"
        )
        let saved = try first.stageDraftSnapshot(accountID: testAccount.id, request: edited)
        #expect(saved.createdAt == created.createdAt)

        let reopened = try MailPersistenceController(
            storeURL: directory.appendingPathComponent("test.sqlite")
        )
        let projected = try #require(
            try reopened.draft(accountID: testAccount.id, draftID: initial.draftID)
        )
        #expect(projected.createdAt == created.createdAt)
        #expect(projected.subject == "Edited")
    }

    @Test func draftRecoveryBatchIsAccountScopedBoundedAndPriorityOrdered() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        for account in [testAccount, Account(
            id: "other-account", email: "other@example.test", displayName: nil, avatarColor: "#505058"
        )] {
            try persistence.upsertAccount(account, makeActive: account.id == testAccount.id)
        }
        let context = persistence.newBackgroundContext()
        try context.performAndWait {
            func insert(
                _ draftID: String,
                accountID: String = testAccount.id,
                state: String,
                tombstoned: Bool = false,
                createdAt: TimeInterval
            ) {
                let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
                draft.setValue(accountID, forKey: "accountID")
                draft.setValue(draftID, forKey: "draftID")
                draft.setValue("compose", forKey: "mode")
                draft.setValue(draftID, forKey: "subject")
                draft.setValue("<p>\(draftID)</p>", forKey: "bodyHTML")
                draft.setValue(state, forKey: "syncState")
                draft.setValue(tombstoned, forKey: "tombstoned")
                draft.setValue(Date(timeIntervalSince1970: createdAt), forKey: "createdAt")
                draft.setValue(Date(timeIntervalSince1970: createdAt + 100), forKey: "updatedAt")
            }
            insert("dirty-oldest", state: "dirty", createdAt: 1)
            insert("uncertain-newer", state: "createUncertain", createdAt: 4)
            insert("tombstone-newer", state: "tombstoned", tombstoned: true, createdAt: 3)
            insert("uncertain-older", state: "createUncertain", createdAt: 2)
            insert("tombstone-older", state: "dirty", tombstoned: true, createdAt: 1)
            insert("other-terminal", accountID: "other-account", state: "tombstoned", tombstoned: true, createdAt: 0)
            try context.save()
        }

        let batch = try persistence.draftRecoveryBatch(accountID: testAccount.id, limit: 4)

        #expect(batch.count == 4)
        #expect(batch.map(\.draftID) == [
            "tombstone-older", "tombstone-newer", "uncertain-older", "uncertain-newer",
        ])
    }

    @Test func userActionOperationRequestCorrelation() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let requestID = try #require(UUID(uuidString: "12345678-1234-5678-9ABC-123456789ABC"))
        let firstPayload = NativeUserActionPayload(
            threadID: "thread-1",
            messageIDs: ["message-1"],
            until: nil
        )
        // A duplicate press covers the same messages; the canary thread ID and deadline prove the
        // stored payload stays the first one. (A press covering new messages is a new intent.)
        let secondPayload = NativeUserActionPayload(
            threadID: "thread-canary",
            messageIDs: ["message-1"],
            until: 1_900_000_000
        )

        let attribute = try #require(
            persistence.container.managedObjectModel.entitiesByName["UserAction"]?
                .attributesByName["operationRequestID"]
        )
        #expect(attribute.attributeType == .stringAttributeType)
        #expect(attribute.isOptional)
        #expect(
            persistence.container.managedObjectModel.entitiesByName["UserAction"]?
                .uniquenessConstraints.count == 1
        )
        #expect(
            persistence.container.managedObjectModel.entitiesByName["UserAction"]?
                .uniquenessConstraints.first as? [String] == ["actionID"]
        )

        let first = try persistence.enqueueOrReturnActiveAction(
            accountID: testAccount.id,
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: firstPayload,
            operationRequestID: requestID
        )
        let duplicate = try persistence.enqueueOrReturnActiveAction(
            accountID: testAccount.id,
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: secondPayload,
            operationRequestID: UUID()
        )
        let storedAction = try persistence.userAction(
            accountID: testAccount.id,
            actionID: first.action.actionID
        )
        let stored = try #require(storedAction)

        #expect(first.inserted)
        #expect(first.action.operationRequestID == requestID)
        #expect(duplicate.inserted == false)
        #expect(duplicate.action.actionID == first.action.actionID)
        #expect(stored.operationRequestID == requestID)
        #expect(stored.payload == firstPayload)

        let legacy = try persistence.enqueueOrReturnActiveAction(
            accountID: testAccount.id,
            kind: .markRead,
            targetID: "thread-2",
            dedupeKey: "read:thread-2",
            payload: .init(threadID: "thread-2", messageIDs: ["message-2"], until: nil),
            operationRequestID: nil
        )
        #expect(legacy.action.operationRequestID == nil)
    }
    @Test func completeSnapshotMaterializesRelationshipInOneBatch() throws {
        final class Recorder: @unchecked Sendable {
            var batches: [Int] = []
        }
        let recorder = Recorder()
        let controller = try MailPersistenceController(
            inMemory: true,
            projectionBatchObserver: { recorder.batches.append($0) }
        )
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: "batch",
            threadID: "thread",
            messageID: "message",
            messageCount: 300
        ))
        #expect(recorder.batches == [300])
    }

    @Test func threadMessageRelationshipAndProjectionFieldsAreOptionalAndInverse() throws {
        let model = MailPersistenceController.makeModel()
        let thread = try #require(model.entitiesByName["Thread"])
        let message = try #require(model.entitiesByName["Message"])
        let messages = try #require(thread.relationshipsByName["messages"])
        let owner = try #require(message.relationshipsByName["thread"])

        #expect(messages.isToMany)
        #expect(messages.isOptional)
        #expect(messages.deleteRule == .nullifyDeleteRule)
        #expect(messages.inverseRelationship === owner)
        #expect(!owner.isToMany)
        #expect(owner.isOptional)
        #expect(owner.deleteRule == .nullifyDeleteRule)
        #expect(thread.attributesByName["projectionVersion"]?.attributeType == .integer64AttributeType)
        #expect(thread.attributesByName["mailboxMutationRevision"]?.attributeType == .integer64AttributeType)
        #expect(thread.attributesByName["mailboxMutationRevision"]?.defaultValue as? Int64 == 0)
        #expect(thread.attributesByName["latestSenderName"]?.isOptional == true)
        #expect(thread.attributesByName["latestSenderEmail"]?.isOptional == true)
        #expect(thread.attributesByName["latestGmailMessageID"]?.isOptional == true)
        #expect(thread.attributesByName["messageCount"]?.attributeType == .integer64AttributeType)
        #expect(thread.attributesByName["participantNames"]?.isOptional == true)
        #expect(thread.attributesByName["attachmentNames"]?.isOptional == true)
        #expect(thread.attributesByName["mailboxIndexVersion"]?.defaultValue as? Int64 == 0)
        for key in ["inInbox", "inSent", "inDraft", "inSpam", "inTrash"] {
            #expect(thread.attributesByName[key]?.attributeType == .booleanAttributeType)
        }
        let mailboxIndexNames = Set(thread.indexes.map(\.name))
        #expect(mailboxIndexNames.isSuperset(of: [
            "byAccountInboxLastMessageAt", "byAccountSentLastMessageAt",
            "byAccountDraftLastMessageAt", "byAccountSpamLastMessageAt",
            "byAccountTrashLastMessageAt", "byAccountStarredLastMessageAt",
            "byAccountSpamTrashLastMessageAt",
        ]))

        let contact = try #require(model.entitiesByName["ContactIndex"])
        #expect(contact.uniquenessConstraints.contains { ($0 as? [String]) == ["accountID", "email"] })
        #expect(Set(contact.indexes.map(\.name)) == ["byAccountContactEmail", "byAccountContactName"])
    }

    @Test func explicitProjectionHelpersAreAccountScopedAndBounded() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "projection-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "projection-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try controller.upsertAccount(accountA, makeActive: true)
        try controller.upsertAccount(accountB, makeActive: false)
        try controller.upsertSyncedThread(makeProjectionSnapshot(accountID: accountA.id, threadID: "same", messageID: "a-message"))
        try controller.upsertSyncedThread(makeProjectionSnapshot(accountID: accountB.id, threadID: "same", messageID: "b-message"))
        try controller.upsertSyncedThread(makeProjectionSnapshot(accountID: accountB.id, threadID: "second", messageID: "b-message-2"))
        #expect(try controller.threadProjection(accountID: accountB.id, threadID: "same")?.id == "same")
        #expect(try controller.messageProjection(accountID: accountB.id, threadID: "same", limit: 1).map(\.id) == ["b-message"])
        #expect(try controller.messageIDsForThread(accountID: accountB.id, threadID: "same", limit: 1) == ["b-message"])
        let search = try controller.searchThreadProjection(accountID: accountB.id, query: "subject", limit: 1)
        #expect(search.count == 1)
        #expect(search.map(\.senderEmail) == ["b@example.com"])
    }

    @Test func latestMessageProjectionIsAccountScopedDescendingAndDeterministic() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "latest-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "latest-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try controller.upsertAccount(accountA, makeActive: true)
        try controller.upsertAccount(accountB, makeActive: false)
        try controller.upsertSyncedThread(makeLatestMessageSnapshot(accountID: accountA.id, messagePrefix: "a"))
        try controller.upsertSyncedThread(makeLatestMessageSnapshot(accountID: accountB.id, messagePrefix: "b"))

        #expect(try controller.latestMessageProjection(accountID: accountA.id, threadID: "latest")?.id == "a-z-tie")
        #expect(try controller.latestMessageProjection(accountID: accountB.id, threadID: "latest")?.id == "b-z-tie")
        #expect(try controller.latestMessageProjection(accountID: accountA.id, threadID: "missing") == nil)
    }

    @Test func senderOnlySearchSelectsNewestMatchingThreadsBeforeApplyingLimit() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "sender-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "sender-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try controller.upsertAccount(accountA, makeActive: true)
        try controller.upsertAccount(accountB, makeActive: false)

        for (threadID, timestamp) in [("oldest", 1.0), ("newest", 3.0), ("middle", 2.0)] {
            try controller.upsertSyncedThread(makeProjectionSnapshot(
                accountID: accountB.id,
                threadID: threadID,
                messageID: "message-\(threadID)",
                subject: "Unrelated",
                snippet: "No query here",
                senderEmail: "sender-only@example.com",
                timestamp: timestamp
            ))
        }
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: accountA.id,
            threadID: "colliding-newest",
            messageID: "other-message",
            subject: "Unrelated",
            snippet: "No query here",
            senderEmail: "sender-only@example.com",
            timestamp: 4
        ))

        let matches = try controller.searchThreadProjection(
            accountID: accountB.id,
            query: "sender-only",
            limit: 2
        )
        #expect(matches.map(\.id) == ["newest", "middle"])
        #expect(matches.allSatisfy { $0.senderEmail == "sender-only@example.com" })
    }

    @Test func senderSearchRanksCandidatesByThreadRecencyNotMatchingMessageDate() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let account = Account(id: "recency", email: "recency@example.com", displayName: nil, avatarColor: "gray")
        let other = Account(id: "recency-other", email: "other@example.com", displayName: nil, avatarColor: "gray")
        try controller.upsertAccount(account, makeActive: true)
        try controller.upsertAccount(other, makeActive: false)
        try controller.upsertSyncedThread(makeThreadRecencySearchSnapshot(accountID: account.id))
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: account.id,
            threadID: "recent-matching-message",
            messageID: "recent-message",
            subject: "Unrelated",
            snippet: "No query here",
            senderEmail: "recency-match@example.com",
            timestamp: 90
        ))
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: account.id,
            threadID: "older-matching-message",
            messageID: "older-message",
            subject: "Unrelated",
            snippet: "No query here",
            senderEmail: "recency-match@example.com",
            timestamp: 80
        ))
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: other.id,
            threadID: "other-newest",
            messageID: "other-message",
            subject: "Unrelated",
            snippet: "No query here",
            senderEmail: "recency-match@example.com",
            timestamp: 110
        ))

        let matches = try controller.searchThreadProjection(
            accountID: account.id,
            query: "recency-match",
            limit: 2
        )
        #expect(matches.map(\.id) == ["newest-by-thread", "recent-matching-message"])
    }

    @Test func threadProjectionUsesMaterializedSummaryInsteadOfPerResultMessageAndAttachmentQueries() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let account = Account(id: "bulk", email: "bulk@example.com", displayName: nil, avatarColor: "gray")
        try controller.upsertAccount(account, makeActive: true)
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: account.id,
            threadID: "thread",
            messageID: "message",
            senderEmail: "message@example.com"
        ))
        let context = controller.container.viewContext
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.fetchLimit = 1
            let thread = try #require(context.fetch(request).first)
            thread.setValue("Summary Sender", forKey: "latestSenderName")
            thread.setValue("summary@example.com", forKey: "latestSenderEmail")
            thread.setValue(Int64(99), forKey: "messageCount")
            thread.setValue(#"["Summary Sender","Second Sender"]"#, forKey: "participantNames")
            thread.setValue(#"["summary.pdf"]"#, forKey: "attachmentNames")
            try context.save()
        }

        let projection = try #require(try controller.threadProjection(accountID: account.id, threadID: "thread"))
        #expect(projection.sender == "Summary Sender")
        #expect(projection.senderEmail == "summary@example.com")
        #expect(projection.messageCount == 99)
        #expect(projection.participantNames == ["Summary Sender", "Second Sender"])
        #expect(projection.attachmentNames == ["summary.pdf"])
    }

    @Test func staleMailboxCompatibilityUsesBoundedBulkBatchesWithExactAccountScopedValues() throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Int] = []
            private var messageValues: [Int] = []
            private var attachmentValues: [Int] = []

            var batches: [Int] { lock.withLock { values } }
            var messageBatches: [Int] { lock.withLock { messageValues } }
            var attachmentBatches: [Int] { lock.withLock { attachmentValues } }
            func record(_ count: Int) { lock.withLock { values.append(count) } }
            func recordMessages(_ count: Int) { lock.withLock { messageValues.append(count) } }
            func recordAttachments(_ count: Int) { lock.withLock { attachmentValues.append(count) } }
        }
        let recorder = Recorder()
        let controller = try MailPersistenceController(
            inMemory: true,
            projectionCompatibilityBatchObserver: { recorder.record($0) },
            projectionCompatibilityMessageBatchObserver: { recorder.recordMessages($0) },
            projectionCompatibilityAttachmentBatchObserver: { recorder.recordAttachments($0) }
        )
        let accountA = Account(id: "bulk-stale-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "bulk-stale-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try controller.upsertAccount(accountA, makeActive: true)
        try controller.upsertAccount(accountB, makeActive: false)
        for index in 0..<205 {
            try controller.upsertSyncedThread(makeProjectionSnapshot(
                accountID: accountA.id,
                threadID: "thread-\(index)",
                messageID: "message-\(index)",
                subject: "Subject \(index)",
                snippet: "Snippet \(index)",
                senderEmail: "sender-\(index)@example.com",
                timestamp: TimeInterval(index),
                messageCount: index == 204 ? 601 : 1
            ))
        }
        try controller.upsertSyncedThread(makeProjectionSnapshot(
            accountID: accountB.id,
            threadID: "thread-204",
            messageID: "other-message",
            subject: "Other",
            senderEmail: "other@example.com",
            timestamp: 999
        ))
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@", accountA.id)
            for thread in try context.fetch(request) {
                thread.setValue(Int64(0), forKey: "projectionVersion")
                thread.setValue(nil, forKey: "latestSenderName")
                thread.setValue(nil, forKey: "latestSenderEmail")
                thread.setValue(nil, forKey: "latestGmailMessageID")
                thread.setValue(Int64(0), forKey: "messageCount")
                thread.setValue(nil, forKey: "participantNames")
                thread.setValue(nil, forKey: "attachmentNames")
                thread.setValue(NSSet(), forKey: "messages")
            }
            let contentRequest = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
            contentRequest.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID == %@",
                accountA.id,
                "message-204-0"
            )
            let content = try #require(try context.fetch(contentRequest).first)
            content.setValue("<p>Latest</p>", forKey: "sanitizedHTML")
            for index in 0..<601 {
                let attachment = NSEntityDescription.insertNewObject(
                    forEntityName: "Attachment",
                    into: context
                )
                attachment.setValue(accountA.id, forKey: "accountID")
                attachment.setValue("message-204-0", forKey: "gmailMessageID")
                attachment.setValue("attachment-\(index)", forKey: "attachmentID")
                attachment.setValue(
                    index == 0 ? "latest.pdf" : String(format: "file-%04d.pdf", index),
                    forKey: "filename"
                )
                attachment.setValue("application/pdf", forKey: "mimeType")
                attachment.setValue(Int64(1), forKey: "sizeBytes")
                attachment.setValue(false, forKey: "inline")
            }
            try context.save()
        }

        let rows = try controller.threadProjection(accountID: accountA.id, mailbox: .allMail)

        #expect(rows.count == 205)
        #expect(rows.first?.id == "thread-204")
        #expect(rows.first?.senderEmail == "sender-204@example.com")
        #expect(rows.first?.messageCount == 601)
        #expect(rows.first?.participantNames == ["sender-204@example.com"])
        #expect(rows.first?.bodyHTML.isEmpty == true, "Mailbox rows must not retain full message HTML")
        #expect(try controller.messageProjection(
            accountID: accountA.id,
            threadID: "thread-204"
        ).contains { $0.id == "message-204-0" && $0.bodyHTML == "<p>Latest</p>" })
        let expectedAttachments = (["latest.pdf"] + (1..<601).map {
            String(format: "file-%04d.pdf", $0)
        }).sorted()
        #expect(rows.first?.attachmentNames == expectedAttachments)
        #expect(rows.allSatisfy { $0.senderEmail != "other@example.com" })
        #expect(recorder.batches == [50, 50, 50, 50, 5])
        #expect(recorder.messageBatches.allSatisfy { 1...250 ~= $0 })
        #expect(recorder.messageBatches.contains(250))
        #expect(recorder.attachmentBatches.allSatisfy { 1...250 ~= $0 })
        #expect(recorder.attachmentBatches.contains(250))
    }

    @Test func preProjectionSQLiteStoreBackfillsIdempotentlyAndPreservesOwnedData() throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var storedBatches: [Int] = []

            var batches: [Int] { lock.withLock { storedBatches } }
            func record(_ count: Int) { lock.withLock { storedBatches.append(count) } }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("legacy.sqlite")
        let legacyModel = MailPersistenceController.makeModel()
        let legacyThread = try #require(legacyModel.entitiesByName["Thread"])
        let legacyMessage = try #require(legacyModel.entitiesByName["Message"])
        let legacyDraft = try #require(legacyModel.entitiesByName["Draft"])
        let removed = Set([
            "messages", "projectionVersion", "latestSenderName", "latestSenderEmail",
            "latestGmailMessageID", "messageCount", "participantNames", "attachmentNames",
        ])
        legacyThread.properties = legacyThread.properties.filter { !removed.contains($0.name) }
        legacyMessage.properties = legacyMessage.properties.filter { $0.name != "thread" }
        legacyDraft.properties = legacyDraft.properties.filter { $0.name != "requiresRemoteCreate" }
        let legacy = NSPersistentContainer(name: MailPersistenceController.modelName, managedObjectModel: legacyModel)
        legacy.persistentStoreDescriptions = [NSPersistentStoreDescription(url: storeURL)]
        var loadError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        legacy.loadPersistentStores { _, error in
            loadError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let loadError { throw loadError }
        let context = legacy.viewContext
        let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: context)
        account.setValue("legacy-account", forKey: "accountID")
        account.setValue("legacy@example.com", forKey: "email")
        account.setValue(true, forKey: "isActive")
        let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
        thread.setValue("legacy-account", forKey: "accountID")
        thread.setValue("legacy-thread", forKey: "threadID")
        thread.setValue("Legacy", forKey: "subject")
        thread.setValue("Legacy", forKey: "snippet")
        thread.setValue(Date(timeIntervalSince1970: 10), forKey: "lastMessageAt")
        let message = NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
        message.setValue("legacy-account", forKey: "accountID")
        message.setValue("legacy-message", forKey: "gmailMessageID")
        message.setValue("legacy-thread", forKey: "threadID")
        message.setValue("legacy-sender@example.com", forKey: "senderEmail")
        message.setValue(Date(timeIntervalSince1970: 10), forKey: "date")
        for index in 1..<121 {
            let extraThread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
            extraThread.setValue("legacy-account", forKey: "accountID")
            extraThread.setValue("legacy-thread-\(index)", forKey: "threadID")
            extraThread.setValue("Legacy \(index)", forKey: "subject")
            extraThread.setValue("Legacy", forKey: "snippet")
            extraThread.setValue(Date(timeIntervalSince1970: TimeInterval(10 + index)), forKey: "lastMessageAt")
            let extraMessage = NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
            extraMessage.setValue("legacy-account", forKey: "accountID")
            extraMessage.setValue("legacy-message-\(index)", forKey: "gmailMessageID")
            extraMessage.setValue("legacy-thread-\(index)", forKey: "threadID")
            extraMessage.setValue("sender-\(index)@example.com", forKey: "senderEmail")
            extraMessage.setValue(Date(timeIntervalSince1970: TimeInterval(10 + index)), forKey: "date")
        }
        let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
        draft.setValue("legacy-account", forKey: "accountID")
        draft.setValue("legacy-draft", forKey: "draftID")
        draft.setValue("compose", forKey: "mode")
        draft.setValue("Draft", forKey: "subject")
        draft.setValue("<p>Draft</p>", forKey: "bodyHTML")
        draft.setValue("dirty", forKey: "syncState")
        draft.setValue(Date(), forKey: "createdAt")
        draft.setValue(Date(), forKey: "updatedAt")
        let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
        action.setValue("legacy-action", forKey: "actionID")
        action.setValue("legacy-account", forKey: "accountID")
        action.setValue(NativeActionKind.archive.rawValue, forKey: "kind")
        action.setValue("legacy-thread", forKey: "targetID")
        action.setValue("archive:legacy-thread", forKey: "dedupeKey")
        try context.save()
        try legacy.persistentStoreCoordinator.remove(legacy.persistentStoreCoordinator.persistentStores[0])

        let firstRecorder = Recorder()
        let first = try MailPersistenceController(
            storeURL: storeURL,
            projectionBatchObserver: { firstRecorder.record($0) }
        )
        #expect(firstRecorder.batches.isEmpty)
        do {
            _ = try first.searchThreadProjection(
                accountID: "legacy-account",
                query: "legacy-sender",
                limit: 1
            )
            Issue.record("sender search must fail closed until migration is complete")
        } catch MailPersistenceError.projectionMigrationRequired {
            // Expected typed availability state; never silently omit stale rows.
        }
        let compatibleListing = try first.threadProjection(accountID: "legacy-account", mailbox: .allMail)
        let compatibleLegacy = try #require(
            compatibleListing.first(where: { $0.id == "legacy-thread" })
        )
        #expect(compatibleLegacy.senderEmail == "legacy-sender@example.com")
        #expect(compatibleLegacy.participantNames == ["legacy-sender@example.com"])
        #expect(try first.advanceThreadProjectionMigration(batchLimit: 10) == false)
        #expect(firstRecorder.batches.count == 10)
        #expect(try first.draft(accountID: "legacy-account", draftID: "legacy-draft")?.subject == "Draft")
        #expect(try first.hasActiveAction(accountID: "legacy-account", dedupeKey: "archive:legacy-thread", in: first.container.viewContext))
        let secondRecorder = Recorder()
        let second = try MailPersistenceController(
            storeURL: storeURL,
            projectionBatchObserver: { secondRecorder.record($0) }
        )
        #expect(secondRecorder.batches.isEmpty)
        var didFinish = false
        for _ in 0..<20 where !didFinish {
            didFinish = try second.advanceThreadProjectionMigration(batchLimit: 10)
        }
        #expect(didFinish)
        #expect(secondRecorder.batches.count == 111)
        #expect(try second.searchThreadProjection(accountID: "legacy-account", query: "legacy-sender", limit: 1).map(\.id) == ["legacy-thread"])
        #expect(try second.draft(accountID: "legacy-account", draftID: "legacy-draft")?.subject == "Draft")
        #expect(try second.draft(
            accountID: "legacy-account",
            draftID: "legacy-draft"
        )?.requiresRemoteCreate == false)
        #expect(try second.hasActiveAction(accountID: "legacy-account", dedupeKey: "archive:legacy-thread", in: second.container.viewContext))
        #expect(try second.advanceThreadProjectionMigration(batchLimit: 10))
        #expect(secondRecorder.batches.count == 111)
    }

    @Test func operationRecordModelHasSingleAccountRequestConstraintAndNoContentFields() throws {
        let model = MailPersistenceController.makeModel()
        let entity = try #require(model.entitiesByName["MailOperationRecord"])
        let expectedAttributes: [String: (NSAttributeType, Bool)] = [
            "accountID": (.stringAttributeType, false),
            "requestID": (.stringAttributeType, false),
            "operationID": (.stringAttributeType, false),
            "inputFingerprint": (.stringAttributeType, false),
            "state": (.stringAttributeType, false),
            "createdAt": (.dateAttributeType, false),
            "completedAt": (.dateAttributeType, true),
            "envelopeData": (.binaryDataAttributeType, true),
            "accountHash": (.stringAttributeType, false),
            "resourceHashesData": (.binaryDataAttributeType, false),
            "actorKind": (.stringAttributeType, false),
            "actorSessionHash": (.stringAttributeType, true),
            "risk": (.stringAttributeType, false),
            "approvalOutcome": (.stringAttributeType, false),
            "resultCode": (.stringAttributeType, false),
            "durationMilliseconds": (.integer64AttributeType, false),
        ]
        #expect(Set(entity.attributesByName.keys) == Set(expectedAttributes.keys))
        for (name, expected) in expectedAttributes {
            let attribute = try #require(entity.attributesByName[name])
            #expect(attribute.attributeType == expected.0)
            #expect(attribute.isOptional == expected.1)
        }
        #expect(entity.uniquenessConstraints.count == 1)
        #expect((entity.uniquenessConstraints.first as? [String]) == ["accountID", "requestID"])
        #expect(entity.indexes.count == 1)
        #expect(entity.indexes.first?.elements.compactMap(\.propertyName) == ["accountID", "requestID"])

        let accountRelationship = try #require(entity.relationshipsByName["account"])
        let recordsRelationship = try #require(model.entitiesByName["Account"]?.relationshipsByName["operationRecords"])
        #expect(!accountRelationship.isOptional)
        #expect(accountRelationship.maxCount == 1)
        #expect(accountRelationship.deleteRule == .nullifyDeleteRule)
        #expect(recordsRelationship.isOptional)
        #expect(recordsRelationship.maxCount == 0)
        #expect(recordsRelationship.deleteRule == .cascadeDeleteRule)
        #expect(accountRelationship.inverseRelationship === recordsRelationship)

        let draft = try #require(model.entitiesByName["Draft"])
        #expect(draft.attributesByName["pendingOperationRequestID"]?.isOptional == true)
        #expect(draft.attributesByName["preDeleteSyncState"]?.isOptional == true)
        #expect(model.entitiesByName["UserAction"]?.uniquenessConstraints.count == 1)
        #expect((model.entitiesByName["UserAction"]?.uniquenessConstraints.first as? [String]) == ["actionID"])
        #expect(MailPersistenceController.accountScopedEntityNames.contains("MailOperationRecord"))
    }

    @Test func mailOperationClaimCreatesOneAccountOwnedCanonicalReceiptAndRejectsConflicts() throws {
        let (controller, _) = try makeSQLiteController()
        let requestID = try #require(UUID(uuidString: "e621e1f8-c36c-495a-93fc-0c247a3e6e5f"))
        let request = MailOperationClaimRequest(
            accountID: "acct-A",
            requestID: requestID,
            operationID: "archiveThread",
            inputFingerprint: "input-hash",
            resourceKind: "thread",
            audit: MailOperationAuditMetadata(
                accountHash: "account-hash",
                resourceHashes: [MailOperationResourceHash(kind: "thread", hash: "thread-hash")],
                actorKind: "agent",
                actorSessionHash: "session-hash",
                risk: .mailboxMutation
            )
        )

        #expect(controller.claimMailOperation(request) == .accountNotFound)
        #expect(try controller.mailOperationRecordCount(accountID: "acct-A") == 0)

        for accountID in ["acct-A", "acct-B"] {
            try controller.upsertAccount(
                Account(id: accountID, email: "\(accountID)@example.com", displayName: nil, avatarColor: "#AAAAAA"),
                makeActive: accountID == "acct-A"
            )
        }
        #expect(controller.claimMailOperation(request) == .won)
        #expect(controller.claimMailOperation(request) == .inProgress)
        #expect(controller.claimMailOperation(MailOperationClaimRequest(
            accountID: request.accountID,
            requestID: request.requestID,
            operationID: "markRead",
            inputFingerprint: request.inputFingerprint,
            resourceKind: request.resourceKind,
            audit: request.audit
        )) == .conflict)

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            fetch.predicate = NSPredicate(format: "accountID == %@", "acct-A")
            let record = try #require(try context.fetch(fetch).first)
            #expect(record.value(forKey: "requestID") as? String == requestID.uuidString)
            #expect(record.value(forKey: "state") as? String == MailOperationRecordState.inProgress.rawValue)
            #expect(record.value(forKey: "operationID") as? String == "archiveThread")
            #expect(record.value(forKey: "inputFingerprint") as? String == "input-hash")
            #expect(record.value(forKey: "accountHash") as? String == "account-hash")
            #expect(record.value(forKey: "actorSessionHash") as? String == "session-hash")
            #expect(record.value(forKey: "completedAt") == nil)
            #expect(record.value(forKey: "envelopeData") == nil)
            let account = try #require(record.value(forKey: "account") as? NSManagedObject)
            #expect(account.value(forKey: "accountID") as? String == "acct-A")
            let hashes = try JSONDecoder().decode(
                [MailOperationResourceHash].self,
                from: try #require(record.value(forKey: "resourceHashesData") as? Data)
            )
            #expect(hashes == request.audit.resourceHashes)
        }

        var otherAccountRequest = request
        otherAccountRequest = MailOperationClaimRequest(
            accountID: "acct-B",
            requestID: request.requestID,
            operationID: request.operationID,
            inputFingerprint: request.inputFingerprint,
            resourceKind: request.resourceKind,
            audit: request.audit
        )
        #expect(controller.claimMailOperation(otherAccountRequest) == .won)

        try context.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            fetch.predicate = NSPredicate(format: "accountID == %@", "acct-B")
            let record = try #require(try context.fetch(fetch).first)
            record.setValue("invalid-state", forKey: "state")
            try context.save()
        }
        #expect(controller.claimMailOperation(otherAccountRequest) == .persistenceFailure)
    }

    @Test func mailOperationClaimRaceUsesSQLiteConstraintForOneWinner() async throws {
        let (first, directory) = try makeSQLiteController()
        try first.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let second = try MailPersistenceController(storeURL: directory.appendingPathComponent("test.sqlite"))
        let request = MailOperationClaimRequest(
            accountID: "acct-A",
            requestID: UUID(),
            operationID: "archiveThread",
            inputFingerprint: "same-input",
            resourceKind: "thread",
            audit: MailOperationAuditMetadata(
                accountHash: "account-hash",
                resourceHashes: [],
                actorKind: "user",
                actorSessionHash: nil,
                risk: .mailboxMutation
            )
        )
        let barrier = PersistenceRaceBarrier()
        async let firstResult: MailOperationClaimResult = {
            await barrier.wait()
            return first.claimMailOperation(request)
        }()
        async let secondResult: MailOperationClaimResult = {
            await barrier.wait()
            return second.claimMailOperation(request)
        }()

        let results = await [firstResult, secondResult]
        #expect(results.filter { $0 == .won }.count == 1)
        #expect(results.filter { $0 == .inProgress }.count == 1)
        #expect(try first.mailOperationRecordCount(accountID: "acct-A") == 1)
    }

    @Test func mailOperationAccountRemovalRaceNeverLeavesOrphansOrTouchesCollidingAccount() async throws {
        let (first, directory) = try makeSQLiteController()
        try first.upsertAccount(
            Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#BBBBBB"),
            makeActive: true
        )
        let retained = makeMailOperationClaim(
            accountID: "acct-B", operationID: "archiveThread", requestID: fixedPersistenceRequestID)
        #expect(first.claimMailOperation(retained) == .won)
        let second = try MailPersistenceController(storeURL: directory.appendingPathComponent("test.sqlite"))
        let retainedPredicate = NSPredicate(format: "accountID == %@", "acct-B")
        let retainedBefore = try snapshot(
            second,
            entityNames: ["MailOperationRecord"],
            predicate: retainedPredicate
        )

        try first.upsertAccount(
            Account(id: "remove-A", email: "remove-a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: false
        )
        let removedClaim = makeMailOperationClaim(
            accountID: "remove-A",
            operationID: "archiveThread",
            requestID: fixedPersistenceRequestID
        )
        #expect(first.claimMailOperation(removedClaim) == .won)
        let viewContext = second.container.viewContext
        try viewContext.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            request.predicate = NSPredicate(format: "accountID == %@", "remove-A")
            _ = try #require(try viewContext.fetch(request).first)
        }
        _ = try second.removeAccount(id: "remove-A")
        try viewContext.performAndWait {
            viewContext.processPendingChanges()
            let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            request.predicate = NSPredicate(format: "accountID == %@", "remove-A")
            let remainingCount = try viewContext.count(for: request)
            #expect(remainingCount == 0)
        }
        #expect(try snapshot(
            second,
            entityNames: ["MailOperationRecord"],
            predicate: retainedPredicate
        ) == retainedBefore)

        for index in 0..<12 {
            let accountID = "race-\(index)"
            try first.upsertAccount(
                Account(
                    id: accountID,
                    email: "\(accountID)@example.com",
                    displayName: nil,
                    avatarColor: "#AAAAAA"
                ),
                makeActive: false
            )
            let claim = makeMailOperationClaim(
                accountID: accountID,
                operationID: "archiveThread",
                requestID: UUID()
            )
            let barrier = PersistenceRaceBarrier()
            async let claimResult: MailOperationClaimResult = {
                await barrier.wait()
                return first.claimMailOperation(claim)
            }()
            async let removal: String? = {
                await barrier.wait()
                return try second.removeAccount(id: accountID)
            }()
            _ = await claimResult
            _ = try await removal
            _ = try second.removeAccount(id: accountID)
            #expect(try first.mailOperationRecordCount(accountID: accountID) == 0)
        }

        #expect(first.claimMailOperation(retained) == .inProgress)
        #expect(try first.mailOperationRecordCount(accountID: "acct-B") == 1)
        let context = first.newBackgroundContext()
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            request.predicate = NSPredicate(format: "account == nil")
            let count = try context.count(for: request)
            #expect(count == 0)
        }
    }

    @Test func mailOperationFinalizeIsCompareAndSaveAndTerminalReplayIsImmutable() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let claim = MailOperationClaimRequest(
            accountID: "acct-A",
            requestID: UUID(),
            operationID: "archiveThread",
            inputFingerprint: "fingerprint",
            resourceKind: "thread",
            audit: MailOperationAuditMetadata(
                accountHash: "account-hash",
                resourceHashes: [],
                actorKind: "user",
                actorSessionHash: nil,
                risk: .mailboxMutation
            )
        )
        #expect(controller.claimMailOperation(claim) == .won)
        let original = Data(#"{"stable":true}"#.utf8)
        let finalize = MailOperationFinalizeRequest(
            accountID: claim.accountID,
            requestID: claim.requestID,
            operationID: claim.operationID,
            inputFingerprint: claim.inputFingerprint,
            state: .completed,
            envelopeData: original,
            resultCode: .success,
            approvalOutcome: .notRequired,
            durationMilliseconds: -1
        )
        #expect(controller.finalizeMailOperation(finalize) == .finalized)
        #expect(controller.finalizeMailOperation(MailOperationFinalizeRequest(
            accountID: finalize.accountID,
            requestID: finalize.requestID,
            operationID: finalize.operationID,
            inputFingerprint: finalize.inputFingerprint,
            state: .failed,
            envelopeData: Data("replacement".utf8),
            resultCode: .failure(.executionFailed),
            approvalOutcome: .denied,
            durationMilliseconds: 99
        )) == .alreadyTerminal)
        #expect(controller.claimMailOperation(claim) == .terminalReplay(original))

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            let record = try #require(try context.fetch(fetch).first)
            #expect(record.value(forKey: "envelopeData") as? Data == original)
            #expect(record.value(forKey: "resultCode") as? String == "success")
            #expect(record.value(forKey: "durationMilliseconds") as? Int64 == 0)
            #expect(record.value(forKey: "completedAt") as? Date != nil)
        }
    }

    @Test func mailOperationTimestampsUseInjectedClockAndReplayDoesNotAdvanceIt() throws {
        let createdAt = Date(timeIntervalSince1970: 111)
        let completedAt = Date(timeIntervalSince1970: 222)
        let clock = PersistenceSequenceClock([createdAt, completedAt])
        let controller = try MailPersistenceController(
            inMemory: true,
            operationWallClock: clock
        )
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let claim = MailOperationClaimRequest(
            accountID: "acct-A",
            requestID: UUID(),
            operationID: "archiveThread",
            inputFingerprint: "fingerprint",
            resourceKind: "thread",
            audit: MailOperationAuditMetadata(
                accountHash: "account-hash",
                resourceHashes: [],
                actorKind: "user",
                actorSessionHash: nil,
                risk: .mailboxMutation
            )
        )
        #expect(controller.claimMailOperation(claim) == .won)
        #expect(controller.finalizeMailOperation(MailOperationFinalizeRequest(
            accountID: claim.accountID,
            requestID: claim.requestID,
            operationID: claim.operationID,
            inputFingerprint: claim.inputFingerprint,
            state: .completed,
            envelopeData: Data("stable".utf8),
            resultCode: .success,
            approvalOutcome: .notRequired,
            durationMilliseconds: 1
        )) == .finalized)
        #expect(controller.claimMailOperation(claim) == .terminalReplay(Data("stable".utf8)))
        #expect(clock.callCount == 2)

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            let record = try #require(try context.fetch(request).first)
            #expect(record.value(forKey: "createdAt") as? Date == createdAt)
            #expect(record.value(forKey: "completedAt") as? Date == completedAt)
        }
    }

    @Test func nilTerminalEnvelopeIsValidOnlyForSuccessfulRead() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        for (operationID, risk, state, resultCode, expected) in [
            (
                "searchMail", MailOperationRisk.read, MailOperationRecordState.completed,
                MailOperationResultCode.success, MailOperationClaimResult.terminalReadWithoutReplay
            ),
            (
                "archiveThread", .mailboxMutation, .completed,
                .success, .persistenceFailure
            ),
            (
                "markRead", .mailboxMutation, .failed,
                .failure(.executionFailed), .persistenceFailure
            ),
        ] {
            let claim = MailOperationClaimRequest(
                accountID: "acct-A",
                requestID: UUID(),
                operationID: operationID,
                inputFingerprint: "fingerprint-\(operationID)",
                resourceKind: "thread",
                audit: MailOperationAuditMetadata(
                    accountHash: "account", resourceHashes: [], actorKind: "user",
                    actorSessionHash: nil, risk: risk
                )
            )
            #expect(controller.claimMailOperation(claim) == .won)
            #expect(controller.finalizeMailOperation(MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: state,
                envelopeData: nil,
                resultCode: resultCode,
                approvalOutcome: .notRequired,
                durationMilliseconds: 1
            )) == .finalized)
            #expect(controller.claimMailOperation(claim) == expected)
        }
    }

    @Test func mailOperationStartupRecoveryMarksDeleteResumableAndCreateUncertainIdempotently() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let deleteClaim = makeMailOperationClaim(
            accountID: "acct-A", operationID: "deleteDraft", requestID: UUID(),
            recoveryDraftID: "delete-me")
        let createClaim = makeMailOperationClaim(
            accountID: "acct-A", operationID: "createDraft", requestID: UUID())
        #expect(controller.claimMailOperation(deleteClaim) == .won)
        #expect(controller.claimMailOperation(createClaim) == .won)

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let recordRequest = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            recordRequest.predicate = NSPredicate(
                format: "requestID == %@",
                deleteClaim.requestID.uuidString
            )
            let deleteRecord = try #require(try context.fetch(recordRequest).first)
            deleteRecord.setValue(MailOperationApprovalOutcome.approved.rawValue, forKey: "approvalOutcome")
            for (draftID, syncState, requestID) in [
                ("delete-me", "deletePending", deleteClaim.requestID.uuidString),
                ("uncertain", "creating", createClaim.requestID.uuidString),
            ] {
                let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
                draft.setValue("acct-A", forKey: "accountID")
                draft.setValue(draftID, forKey: "draftID")
                draft.setValue("compose", forKey: "mode")
                draft.setValue("Subject canary", forKey: "subject")
                draft.setValue("<p>Body canary</p>", forKey: "bodyHTML")
                draft.setValue(syncState, forKey: "syncState")
                draft.setValue(false, forKey: "tombstoned")
                draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
                draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
                draft.setValue(requestID, forKey: "pendingOperationRequestID")
                draft.setValue("synced", forKey: "preDeleteSyncState")
                if draftID == "delete-me" {
                    draft.setValue("gmail-id", forKey: "gmailDraftID")
                }
            }
            try context.save()
        }

        try controller.recoverInterruptedMailOperations()
        try controller.recoverInterruptedMailOperations()
        #expect(controller.claimMailOperation(deleteClaim) == .resumedDelete(approvalOutcome: .approved))
        let uncertain = try #require(try controller.draft(accountID: "acct-A", draftID: "uncertain"))
        #expect(uncertain.syncState == .createUncertain)
        #expect(uncertain.subject == "Subject canary")
        #expect(uncertain.bodyHTML == "<p>Body canary</p>")
    }

    @Test func createReceiptBeforeFirstFinalizeReclaimsAfterSQLiteRestart() throws {
        let (original, directory) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        try original.upsertAccount(
            Account(
                id: "acct-A",
                email: "a@example.com",
                displayName: nil,
                avatarColor: "#AAAAAA"
            ),
            makeActive: true
        )
        let claim = makeMailOperationClaim(
            accountID: "acct-A",
            operationID: "createDraft",
            requestID: UUID(),
            recoveryDraftID: "restart-create"
        )
        #expect(original.claimMailOperation(claim) == .won)
        _ = try original.prepareDraftCreate(
            accountID: "acct-A",
            request: DraftSaveRequest(
                draftID: "restart-create",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: [],
                cc: [],
                bcc: [],
                subject: "Preserve",
                bodyHTML: "<p>Preserve</p>"
            ),
            requestID: claim.requestID,
            now: Date(timeIntervalSince1970: 10)
        )

        let reopened = try MailPersistenceController(
            storeURL: directory.appendingPathComponent("test.sqlite")
        )
        try reopened.recoverInterruptedMailOperations()

        #expect(reopened.claimMailOperation(claim) == .won)
        #expect(reopened.claimMailOperation(claim) == .inProgress)
        let context = reopened.newBackgroundContext()
        try context.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            fetch.predicate = NSPredicate(
                format: "accountID == %@ AND requestID == %@",
                claim.accountID,
                claim.requestID.uuidString
            )
            let receipt = try #require(try context.fetch(fetch).first)
            #expect(
                receipt.value(forKey: "approvalOutcome") as? String
                    == MailOperationApprovalOutcome.notRequired.rawValue
            )
        }
        let draft = try #require(try reopened.draft(
            accountID: "acct-A",
            draftID: "restart-create"
        ))
        #expect(draft.syncState == .createUncertain)
        #expect(draft.subject == "Preserve")
        #expect(draft.bodyHTML == "<p>Preserve</p>")
    }

    @Test func launchRecoveryIsOnceOnlyAfterSuccessAndRetriesAfterFailure() async throws {
        final class Probe: @unchecked Sendable {
            private let lock = NSLock()
            private var attempts = 0

            var count: Int { lock.withLock { attempts } }

            func run() throws {
                let attempt = lock.withLock { () -> Int in
                    attempts += 1
                    return attempts
                }
                if attempt == 1 {
                    throw NSError(domain: "launch-recovery-probe", code: 1)
                }
            }
        }
        let probe = Probe()
        let controller = try MailPersistenceController(
            inMemory: true,
            launchRecoveryAttempt: { try probe.run() }
        )

        #expect(throws: MailPersistenceError.self) {
            try controller.performLaunchRecovery()
        }
        try controller.performLaunchRecovery()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask { try? controller.performLaunchRecovery() }
            }
        }

        #expect(probe.count == 2)
    }

    @Test func mailOperationStartupRecoveryLeavesEveryNonmatchingStateByteIdentical() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "negative", email: "negative@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        try controller.upsertAccount(
            Account(id: "other", email: "other@example.com", displayName: nil, avatarColor: "#BBBBBB"),
            makeActive: false
        )
        let nonDelete = makeMailOperationClaim(
            accountID: "negative", operationID: "archiveThread", requestID: UUID())
        let wrongRequest = makeMailOperationClaim(
            accountID: "negative", operationID: "deleteDraft", requestID: UUID())
        let missingDraft = makeMailOperationClaim(
            accountID: "negative", operationID: "deleteDraft", requestID: UUID())
        let nonPending = makeMailOperationClaim(
            accountID: "negative", operationID: "deleteDraft", requestID: UUID())
        let terminal = makeMailOperationClaim(
            accountID: "negative", operationID: "deleteDraft", requestID: UUID())
        for claim in [nonDelete, wrongRequest, missingDraft, nonPending, terminal] {
            #expect(controller.claimMailOperation(claim) == .won)
        }
        #expect(controller.finalizeMailOperation(MailOperationFinalizeRequest(
            accountID: terminal.accountID,
            requestID: terminal.requestID,
            operationID: terminal.operationID,
            inputFingerprint: terminal.inputFingerprint,
            state: .completed,
            envelopeData: Data("terminal".utf8),
            resultCode: .success,
            approvalOutcome: .approved,
            durationMilliseconds: 1
        )) == .finalized)

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            for (draftID, state, requestID) in [
                ("wrong-request", "deletePending", UUID().uuidString),
                ("not-pending", "dirty", nonPending.requestID.uuidString),
                ("terminal", "deletePending", terminal.requestID.uuidString),
            ] {
                let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
                draft.setValue("negative", forKey: "accountID")
                draft.setValue(draftID, forKey: "draftID")
                draft.setValue("compose", forKey: "mode")
                draft.setValue("\(draftID)-subject", forKey: "subject")
                draft.setValue("\(draftID)-body", forKey: "bodyHTML")
                draft.setValue(state, forKey: "syncState")
                draft.setValue(false, forKey: "tombstoned")
                draft.setValue(requestID, forKey: "pendingOperationRequestID")
                draft.setValue("synced", forKey: "preDeleteSyncState")
                draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
                draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            }
            let crossAccountDraft = NSEntityDescription.insertNewObject(
                forEntityName: "Draft", into: context)
            crossAccountDraft.setValue("other", forKey: "accountID")
            crossAccountDraft.setValue("cross-account", forKey: "draftID")
            crossAccountDraft.setValue("compose", forKey: "mode")
            crossAccountDraft.setValue("cross-account-subject", forKey: "subject")
            crossAccountDraft.setValue("cross-account-body", forKey: "bodyHTML")
            crossAccountDraft.setValue("deletePending", forKey: "syncState")
            crossAccountDraft.setValue(false, forKey: "tombstoned")
            crossAccountDraft.setValue(
                missingDraft.requestID.uuidString,
                forKey: "pendingOperationRequestID"
            )
            crossAccountDraft.setValue("synced", forKey: "preDeleteSyncState")
            crossAccountDraft.setValue(Date(timeIntervalSince1970: 3), forKey: "createdAt")
            crossAccountDraft.setValue(Date(timeIntervalSince1970: 4), forKey: "updatedAt")
            try context.save()
        }
        let predicate = NSPredicate(format: "accountID IN %@", ["negative", "other"])
        let before = try snapshot(
            controller,
            entityNames: ["MailOperationRecord", "Draft"],
            predicate: predicate
        )
        try controller.recoverInterruptedMailOperations()
        #expect(try snapshot(
            controller,
            entityNames: ["MailOperationRecord", "Draft"],
            predicate: predicate
        ) == before)
    }

    @Test func deleteFinalizationNeverRevivesATerminalDraft() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let cases: [(String, MailOperationDeleteCoordinationOutcome)] = [
            ("transient", .transient),
            ("success", .succeeded),
            ("permanent", .permanentFailure),
        ]
        var claims: [String: MailOperationClaimRequest] = [:]
        for (draftID, _) in cases {
            let claim = makeMailOperationClaim(
                accountID: "acct-A", operationID: "deleteDraft", requestID: UUID())
            claims[draftID] = claim
            #expect(controller.claimMailOperation(claim) == .won)
        }

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            for (draftID, _) in cases {
                let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
                draft.setValue("acct-A", forKey: "accountID")
                draft.setValue(draftID, forKey: "draftID")
                draft.setValue("compose", forKey: "mode")
                draft.setValue("Subject", forKey: "subject")
                draft.setValue("Body", forKey: "bodyHTML")
                draft.setValue("deletePending", forKey: "syncState")
                draft.setValue(true, forKey: "tombstoned")
                draft.setValue("gmail-\(draftID)", forKey: "gmailDraftID")
                draft.setValue(claims[draftID]?.requestID.uuidString, forKey: "pendingOperationRequestID")
                draft.setValue("synced", forKey: "preDeleteSyncState")
                draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
                draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            }
            try context.save()
        }

        for (draftID, outcome) in cases {
            let claim = try #require(claims[draftID])
            let terminalState: MailOperationRecordState = outcome == .succeeded ? .completed : .failed
            let envelope = Data("envelope-\(draftID)".utf8)
            let finalize = MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: terminalState,
                envelopeData: envelope,
                resultCode: outcome == .succeeded ? .success : .failure(.executionFailed),
                approvalOutcome: .approved,
                durationMilliseconds: 10
            )
            #expect(
                controller.coordinateDeleteDraftOperation(
                    draftID: draftID,
                    finalize: finalize,
                    outcome: outcome
                ) == (outcome == .transient ? .resumable : .finalized)
            )
        }

        try context.performAndWait {
            for (draftID, outcome) in cases {
                let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                draftRequest.predicate = NSPredicate(format: "draftID == %@", draftID)
                let draft = try context.fetch(draftRequest).first
                let recordRequest = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
                recordRequest.predicate = NSPredicate(format: "requestID == %@", claims[draftID]!.requestID.uuidString)
                let record = try #require(try context.fetch(recordRequest).first)
                switch outcome {
                case .localSucceeded:
                    Issue.record("local-only coordination is covered separately")
                case .transient:
                    let draft = try #require(draft)
                    #expect(record.value(forKey: "state") as? String == "resumable")
                    #expect(record.value(forKey: "envelopeData") == nil)
                    #expect(record.value(forKey: "completedAt") == nil)
                    #expect(draft.value(forKey: "syncState") as? String == "deletePending")
                    #expect(draft.value(forKey: "gmailDraftID") as? String == "gmail-transient")
                    #expect(draft.value(forKey: "pendingOperationRequestID") != nil)
                case .succeeded:
                    #expect(record.value(forKey: "state") as? String == "completed")
                    #expect(draft == nil)
                case .permanentFailure:
                    let draft = try #require(draft)
                    #expect(record.value(forKey: "state") as? String == "failed")
                    #expect(draft.value(forKey: "syncState") as? String == "deletePending")
                    #expect(draft.value(forKey: "tombstoned") as? Bool == true)
                    #expect(draft.value(forKey: "gmailDraftID") as? String == "gmail-permanent")
                    #expect(draft.value(forKey: "pendingOperationRequestID") != nil)
                    #expect(draft.value(forKey: "preDeleteSyncState") as? String == "synced")
                }
            }
        }
    }

    @Test func resumableDeleteClaimRaceHasExactlyOneReclaimWinner() async throws {
        let (first, directory) = try makeSQLiteController()
        try first.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let claim = makeMailOperationClaim(
            accountID: "acct-A", operationID: "deleteDraft", requestID: UUID(),
            recoveryDraftID: "d")
        #expect(first.claimMailOperation(claim) == .won)
        let context = first.newBackgroundContext()
        try context.performAndWait {
            let recordRequest = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            recordRequest.predicate = NSPredicate(
                format: "requestID == %@",
                claim.requestID.uuidString
            )
            let record = try #require(try context.fetch(recordRequest).first)
            record.setValue(MailOperationApprovalOutcome.approved.rawValue, forKey: "approvalOutcome")
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue("acct-A", forKey: "accountID")
            draft.setValue("d", forKey: "draftID")
            draft.setValue("compose", forKey: "mode")
            draft.setValue("", forKey: "subject")
            draft.setValue("", forKey: "bodyHTML")
            draft.setValue("deletePending", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue("gmail", forKey: "gmailDraftID")
            draft.setValue(claim.requestID.uuidString, forKey: "pendingOperationRequestID")
            draft.setValue("synced", forKey: "preDeleteSyncState")
            draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
            draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            try context.save()
        }
        try first.recoverInterruptedMailOperations()
        let second = try MailPersistenceController(storeURL: directory.appendingPathComponent("test.sqlite"))
        let barrier = PersistenceRaceBarrier()
        async let firstResult: MailOperationClaimResult = {
            await barrier.wait()
            return first.claimMailOperation(claim)
        }()
        async let secondResult: MailOperationClaimResult = {
            await barrier.wait()
            return second.claimMailOperation(claim)
        }()
        let results = await [firstResult, secondResult]
        #expect(results.filter { $0 == .resumedDelete(approvalOutcome: .approved) }.count == 1)
        #expect(results.filter { $0 == .inProgress }.count == 1)
    }

    @Test func resumableDeleteRejectsWrongRecoveryDraftWithoutMutatingReceipt() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let requestID = UUID()
        let original = makeMailOperationClaim(
            accountID: "acct-A", operationID: "deleteDraft", requestID: requestID,
            recoveryDraftID: "expected"
        )
        #expect(controller.claimMailOperation(original) == .won)
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue("acct-A", forKey: "accountID")
            draft.setValue("expected", forKey: "draftID")
            draft.setValue("compose", forKey: "mode")
            draft.setValue("", forKey: "subject")
            draft.setValue("", forKey: "bodyHTML")
            draft.setValue("gmail", forKey: "gmailDraftID")
            draft.setValue("deletePending", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
            draft.setValue("synced", forKey: "preDeleteSyncState")
            draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
            draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            try context.save()
        }
        try controller.recoverInterruptedMailOperations()
        let wrongDraft = makeMailOperationClaim(
            accountID: "acct-A", operationID: "deleteDraft", requestID: requestID,
            recoveryDraftID: "wrong"
        )

        #expect(controller.claimMailOperation(wrongDraft) == .persistenceFailure)
        let stored = controller.newBackgroundContext()
        try stored.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
            let record = try #require(try stored.fetch(fetch).first)
            #expect(record.value(forKey: "state") as? String == "resumable")
        }
    }

    @Test func createUncertainRecoveryFinalizesFailureWithoutDeletingDraft() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let original = makeMailOperationClaim(
            accountID: "acct-A", operationID: "createDraft", requestID: UUID())
        #expect(controller.claimMailOperation(original) == .won)
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue("acct-A", forKey: "accountID")
            draft.setValue("d", forKey: "draftID")
            draft.setValue("compose", forKey: "mode")
            draft.setValue("Preserve", forKey: "subject")
            draft.setValue("<p>Preserve</p>", forKey: "bodyHTML")
            draft.setValue("creating", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue(original.requestID.uuidString, forKey: "pendingOperationRequestID")
            draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
            draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            try context.save()
        }
        try controller.recoverInterruptedMailOperations()

        let envelope = Data("reconciliation-envelope".utf8)
        let finalize = MailOperationFinalizeRequest(
            accountID: original.accountID,
            requestID: original.requestID,
            operationID: original.operationID,
            inputFingerprint: original.inputFingerprint,
            state: .failed,
            envelopeData: envelope,
            resultCode: .failure(.executionFailed),
            approvalOutcome: .notEvaluated,
            durationMilliseconds: 0
        )
        #expect(
            controller.failCreateUncertainOperation(
                draftID: "d",
                finalize: finalize,
                transitionFromCreating: false
            ) == .finalized
        )
        #expect(controller.claimMailOperation(original) == .terminalReplay(envelope))
        let draft = try #require(try controller.draft(accountID: "acct-A", draftID: "d"))
        #expect(draft.syncState == .createUncertain)
        #expect(draft.subject == "Preserve")
        #expect(draft.bodyHTML == "<p>Preserve</p>")
        #expect(draft.gmailDraftID == nil)

        let returnedFailure = makeMailOperationClaim(
            accountID: "acct-A", operationID: "createDraft", requestID: UUID())
        #expect(controller.claimMailOperation(returnedFailure) == .won)
        try context.performAndWait {
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue("acct-A", forKey: "accountID")
            draft.setValue("returned", forKey: "draftID")
            draft.setValue("compose", forKey: "mode")
            draft.setValue("Returned", forKey: "subject")
            draft.setValue("<p>Returned</p>", forKey: "bodyHTML")
            draft.setValue("creating", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue(returnedFailure.requestID.uuidString, forKey: "pendingOperationRequestID")
            draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
            draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            try context.save()
        }
        let returnedFinalize = MailOperationFinalizeRequest(
            accountID: returnedFailure.accountID,
            requestID: returnedFailure.requestID,
            operationID: returnedFailure.operationID,
            inputFingerprint: returnedFailure.inputFingerprint,
            state: .failed,
            envelopeData: envelope,
            resultCode: .failure(.executionFailed),
            approvalOutcome: .notRequired,
            durationMilliseconds: 1
        )
        #expect(controller.failCreateUncertainOperation(
            draftID: "returned",
            finalize: returnedFinalize,
            transitionFromCreating: true
        ) == .finalized)
        #expect(try controller.draft(accountID: "acct-A", draftID: "returned")?.syncState == .createUncertain)
        #expect(controller.claimMailOperation(returnedFailure) == .terminalReplay(envelope))
    }

    @Test func createUncertainTransitionRejectsWrongPendingRequestWithoutMutating() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let claim = makeMailOperationClaim(
            accountID: "acct-A", operationID: "createDraft", requestID: UUID())
        #expect(controller.claimMailOperation(claim) == .won)
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue("acct-A", forKey: "accountID")
            draft.setValue("d", forKey: "draftID")
            draft.setValue("compose", forKey: "mode")
            draft.setValue("Preserve", forKey: "subject")
            draft.setValue("Preserve", forKey: "bodyHTML")
            draft.setValue("creating", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue(UUID().uuidString, forKey: "pendingOperationRequestID")
            draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
            draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            try context.save()
        }
        let result = controller.failCreateUncertainOperation(
            draftID: "d",
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID,
                requestID: claim.requestID,
                operationID: claim.operationID,
                inputFingerprint: claim.inputFingerprint,
                state: .failed,
                envelopeData: Data("failure".utf8),
                resultCode: .failure(.executionFailed),
                approvalOutcome: .notRequired,
                durationMilliseconds: 1
            ),
            transitionFromCreating: true
        )
        #expect(result == .mismatch)
        #expect(controller.claimMailOperation(claim) == .inProgress)
        let draft = try #require(try controller.draft(accountID: "acct-A", draftID: "d"))
        #expect(draft.syncState == .creating)
        #expect(draft.subject == "Preserve")
    }

    @Test func existingCreateUncertainRejectsWrongPendingRequestWithoutFinalizing() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#AAAAAA"),
            makeActive: true
        )
        let claim = makeMailOperationClaim(
            accountID: "acct-A", operationID: "createDraft", requestID: UUID()
        )
        #expect(controller.claimMailOperation(claim) == .won)
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue("acct-A", forKey: "accountID")
            draft.setValue("d", forKey: "draftID")
            draft.setValue("compose", forKey: "mode")
            draft.setValue("Preserve", forKey: "subject")
            draft.setValue("Preserve", forKey: "bodyHTML")
            draft.setValue("createUncertain", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue(UUID().uuidString, forKey: "pendingOperationRequestID")
            draft.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
            draft.setValue(Date(timeIntervalSince1970: 2), forKey: "updatedAt")
            try context.save()
        }

        let result = controller.failCreateUncertainOperation(
            draftID: "d",
            finalize: MailOperationFinalizeRequest(
                accountID: claim.accountID, requestID: claim.requestID,
                operationID: claim.operationID, inputFingerprint: claim.inputFingerprint,
                state: .failed, envelopeData: Data("failure".utf8),
                resultCode: .failure(.executionFailed), approvalOutcome: .notRequired,
                durationMilliseconds: 1
            ),
            transitionFromCreating: false
        )

        #expect(result == .mismatch)
        #expect(controller.claimMailOperation(claim) == .inProgress)
    }

    @Test func attachmentRepairRecordUsesStableRowAndReplacementPreservesMetadata() throws {
        let controller = try makeAttachmentRepairPersistence()
        let record = try #require(try controller.attachmentRepairRecord(
            accountID: "acct-1",
            messageID: "msg-1",
            attachmentID: "stale-id"
        ))

        #expect(record.accountID == "acct-1")
        #expect(record.messageID == "msg-1")
        #expect(record.attachmentID == "stale-id")
        #expect(record.filename == " Report.PDF ")
        #expect(record.mimeType == "Application/PDF")
        #expect(record.sizeBytes == 1_337)
        #expect(record.contentID == " CID:%3CFoo%40Bar%3E ")
        #expect(record.inline)
        #expect(record.downloadedPath == "/safe/existing")

        try controller.replaceAttachmentID(record: record, freshID: "fresh-id")

        let replacement = try #require(try controller.attachmentRepairRecord(
            accountID: "acct-1",
            messageID: "msg-1",
            attachmentID: "fresh-id"
        ))
        #expect(replacement.rowURI == record.rowURI)
        #expect(replacement.filename == record.filename)
        #expect(replacement.mimeType == record.mimeType)
        #expect(replacement.sizeBytes == record.sizeBytes)
        #expect(replacement.contentID == record.contentID)
        #expect(replacement.inline == record.inline)
        #expect(replacement.downloadedPath == record.downloadedPath)
        #expect(try controller.attachmentRepairRecord(accountID: "acct-2", messageID: "msg-1", attachmentID: "stale-id")?.attachmentID == "stale-id")
        #expect(try controller.attachmentRepairRecord(accountID: "acct-1", messageID: "msg-2", attachmentID: "stale-id")?.attachmentID == "stale-id")
    }

    @Test func attachmentReplacementRejectsDistinctFreshIDOwnerAndStaleState() throws {
        let controller = try makeAttachmentRepairPersistence(includeCollision: true)
        let record = try #require(try controller.attachmentRepairRecord(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id"))

        #expect(throws: AttachmentRepairPersistenceError.collision) {
            try controller.replaceAttachmentID(record: record, freshID: "owned-id")
        }

        let context = controller.container.viewContext
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@", "acct-1", "msg-1", "stale-id")
            let row = try #require(context.fetch(request).first)
            row.setValue("other-id", forKey: "attachmentID")
            try context.save()
        }
        #expect(throws: AttachmentRepairPersistenceError.staleState) {
            try controller.replaceAttachmentID(record: record, freshID: "fresh-id")
        }
    }

    @Test func attachmentReplacementIsIdempotentAndConcurrentForSameStableRow() async throws {
        let controller = try makeAttachmentRepairPersistence()
        let record = try #require(try controller.attachmentRepairRecord(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id"))

        async let first: Void = Task.detached { try controller.replaceAttachmentID(record: record, freshID: "fresh-id") }.value
        async let second: Void = Task.detached { try controller.replaceAttachmentID(record: record, freshID: "fresh-id") }.value
        _ = try await (first, second)

        try controller.replaceAttachmentID(record: record, freshID: "fresh-id")
        #expect(try controller.attachmentRepairRecord(accountID: "acct-1", messageID: "msg-1", attachmentID: "fresh-id")?.rowURI == record.rowURI)
    }

    /// Duplicate and corrupt rows only reach the reader through the store (a damaged or stale
    /// file), so they are written below Core Data, as they would arrive in the field.
    @Test func attachmentRepairReadRejectsDuplicateAndCorruptRows() throws {
        let row = "ZACCOUNTID = 'acct-1' AND ZGMAILMESSAGEID = 'msg-1' AND ZATTACHMENTID = 'stale-id'"

        let (duplicateController, duplicateDirectory) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: duplicateDirectory) }
        try duplicateController.upsertAccount(Account(id: "acct-1", email: "one@example.test", displayName: nil, avatarColor: "#505058"), makeActive: true)
        try duplicateController.upsertSyncedThread(attachmentRepairSnapshot(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id"))
        // A duplicate can exist only in a file whose uniqueness index is gone.
        let duplicateStoreURL = duplicateDirectory.appendingPathComponent("test.sqlite")
        for index in try sqliteIndexNames(table: "ZATTACHMENT", url: duplicateStoreURL) {
            try executeSQLiteAtURL("DROP INDEX \"\(index)\"", url: duplicateStoreURL)
        }
        try executeSQLiteAtURL(
            """
            INSERT INTO ZATTACHMENT (Z_PK, Z_ENT, Z_OPT, ZACCOUNTID, ZGMAILMESSAGEID, ZATTACHMENTID, ZFILENAME, ZMIMETYPE, ZSIZEBYTES, ZINLINE)
            SELECT (SELECT MAX(Z_PK) FROM ZATTACHMENT) + 1, Z_ENT, 1, ZACCOUNTID, ZGMAILMESSAGEID, ZATTACHMENTID, 'duplicate.pdf', ZMIMETYPE, ZSIZEBYTES, ZINLINE
            FROM ZATTACHMENT WHERE \(row)
            """,
            url: duplicateStoreURL
        )
        #expect(throws: AttachmentRepairPersistenceError.ambiguousOrCorruptRecord) {
            _ = try duplicateController.attachmentRepairRecord(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id")
        }

        // The reader sees committed rows only. A corrupt value another context has not saved (a
        // mandatory filename cleared in memory) must not leak into the repair record.
        let uncommittedController = try makeAttachmentRepairPersistence()
        let uncommittedContext = uncommittedController.container.viewContext
        try uncommittedContext.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@", "acct-1", "msg-1", "stale-id")
            let row = try #require(uncommittedContext.fetch(request).first)
            row.setValue(nil, forKey: "filename")
        }
        let committed = try uncommittedController.attachmentRepairRecord(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id")
        #expect(committed?.filename.isEmpty == false)
    }

    @Test func attachmentReplacementMapsSaveTimeUniquenessRaceToCollision() throws {
        let (controller, directory) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        try controller.upsertAccount(
            Account(id: "acct-1", email: "one@example.test", displayName: nil, avatarColor: "#505058"),
            makeActive: true
        )
        try controller.upsertSyncedThread(
            attachmentRepairSnapshot(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id")
        )
        let record = try #require(try controller.attachmentRepairRecord(
            accountID: "acct-1",
            messageID: "msg-1",
            attachmentID: "stale-id"
        ))
        let injection = SaveTimeAttachmentCollisionInjector(controller: controller)
        let observer = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextWillSave,
            object: nil,
            queue: nil
        ) { notification in
            guard let context = notification.object as? NSManagedObjectContext,
                  context.updatedObjects.contains(where: {
                      $0.entity.name == "Attachment"
                          && $0.value(forKey: "attachmentID") as? String == "fresh-id"
                  }) else { return }
            injection.injectOnce()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        #expect(throws: AttachmentRepairPersistenceError.collision) {
            try controller.replaceAttachmentID(record: record, freshID: "fresh-id")
        }

        let context = controller.container.viewContext
        let rows = try context.performAndWait {
            context.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID == %@", "acct-1", "msg-1")
            return try context.fetch(request).map { row in
                (
                    row.value(forKey: "attachmentID") as? String,
                    row.value(forKey: "filename") as? String,
                    row.value(forKey: "mimeType") as? String,
                    row.value(forKey: "sizeBytes") as? Int64,
                    row.value(forKey: "contentID") as? String,
                    row.value(forKey: "downloadedPath") as? String
                )
            }
        }
        #expect(rows.count == 2)
        #expect(rows.contains { $0 == ("stale-id", " Report.PDF ", "Application/PDF", 1_337, " CID:%3CFoo%40Bar%3E ", nil) })
        #expect(rows.contains { $0 == ("fresh-id", "competitor.bin", "application/octet-stream", 77, "competitor@example.test", "/competitor/path") })
    }

    @Test func nativeCoreDataModelRetainsMailAndLegacyCompatibilityEntities() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let entities = Set(controller.container.managedObjectModel.entities.compactMap(\.name))

        #expect(entities == [
            "Account",
            "Thread",
            "Message",
            "MessageContent",
            "Attachment",
            "SenderRule",
            "SnoozedItem",
            "FollowUpReminder",
            "Draft",
            "UserAction",
            "Identity",
            "Meta",
            "MailOperationRecord",
            "DomainAvatar",
            "ContactIndex",
        ])
    }

    @Test func onboardingCompletionPersistsChoicesTogetherAndKeepsAccountMetadataSeparate() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.setMetaValue(accountID: "acct-1", key: "onboarding_completed", value: "0")
        try controller.completeTutorial(choices: ["onboarding_goal": "protect", "ai_summaries_enabled": "1"])
        #expect(try controller.metaValue(accountID: "", key: "onboarding_completed") == "1")
        #expect(try controller.metaValue(accountID: "", key: "onboarding_goal") == "protect")
        #expect(try controller.metaValue(accountID: "", key: "ai_summaries_enabled") == "1")
        #expect(try controller.metaValue(accountID: "acct-1", key: "onboarding_completed") == "0")
    }
    @Test func domainAvatarCacheStoresPositiveAndNegativeResults() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let image = Data(repeating: 0x42, count: 128)

        #expect(try controller.domainAvatar(domain: "stripe.com") == .missing)

        try controller.upsertDomainAvatar(domain: "stripe.com", imageData: image)
        try controller.upsertDomainAvatar(domain: "nofavicon.example", imageData: nil)

        #expect(try controller.domainAvatar(domain: "stripe.com") == .image(image))
        #expect(try controller.domainAvatar(domain: "nofavicon.example") == .fallback)
    }

    @Test func messageEntityStoresRFCReplyIdentityFields() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let message = try #require(controller.container.managedObjectModel.entitiesByName["Message"])
        let fields = Set(message.attributesByName.keys)

        #expect(fields.contains("gmailMessageID"))
        #expect(fields.contains("rfcMessageID"))
        #expect(fields.contains("inReplyTo"))
        #expect(fields.contains("references"))
    }

    @Test func backgroundContextWritesAreReadableFromViewContext() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.newBackgroundContext()

        var capturedError: Error?
        context.performAndWait {
            do {
                let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: context)
                account.setValue("acct-1", forKey: "accountID")
                account.setValue("jordan@example.com", forKey: "email")
                account.setValue("#505058", forKey: "avatarColor")
                account.setValue(0, forKey: "position")
                account.setValue(true, forKey: "isActive")
                account.setValue(false, forKey: "needsFullSync")
                try context.save()
            } catch {
                capturedError = error
            }
        }
        if let capturedError {
            throw capturedError
        }

        let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
        request.predicate = NSPredicate(format: "accountID == %@", "acct-1")
        let count = try controller.container.viewContext.performAndWait {
            try controller.container.viewContext.count(for: request)
        }
        #expect(count == 1)
    }

    @Test func nativePersistenceResetsRunningActionsOnLaunch() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.container.viewContext

        try context.performAndWait {
            let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
            action.setValue("action-1", forKey: "actionID")
            action.setValue("acct-1", forKey: "accountID")
            action.setValue("archive", forKey: "kind")
            action.setValue("thread", forKey: "targetKind")
            action.setValue("thread-1", forKey: "targetID")
            action.setValue(ActionStatus.running.rawValue, forKey: "status")
            action.setValue(0, forKey: "tryCount")
            action.setValue("archive:thread:thread-1", forKey: "dedupeKey")
            action.setValue(Date(), forKey: "createdAt")
            action.setValue(Date(), forKey: "updatedAt")
            try context.save()
        }

        try controller.resetRunningActionsToPending()

        let saved = try context.performAndWait {
            context.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            return try #require(try context.fetch(request).first)
        }
        #expect(saved.value(forKey: "status") as? String == ActionStatus.pending.rawValue)
    }

    @Test func nativeEngineStartAppliesLaunchActionRecovery() async throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.container.viewContext

        try context.performAndWait {
            let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
            action.setValue("action-2", forKey: "actionID")
            action.setValue("acct-1", forKey: "accountID")
            action.setValue("archive", forKey: "kind")
            action.setValue("thread", forKey: "targetKind")
            action.setValue("thread-2", forKey: "targetID")
            action.setValue(ActionStatus.running.rawValue, forKey: "status")
            action.setValue(0, forKey: "tryCount")
            action.setValue("archive:thread:thread-2", forKey: "dedupeKey")
            action.setValue(Date(), forKey: "createdAt")
            action.setValue(Date(), forKey: "updatedAt")
            try context.save()
        }

        let engine = NativeZenMailEngine(persistence: controller)
        try await engine.start()

        let saved = try context.performAndWait {
            context.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            return try #require(try context.fetch(request).first)
        }
        #expect(saved.value(forKey: "status") as? String == ActionStatus.pending.rawValue)
    }

    /// Uniqueness constraints are only enforced by the SQLite store — the
    /// in-memory store silently ignores them, so constraint tests must run
    /// on disk.
    private func makeSQLiteController() throws -> (MailPersistenceController, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("test.sqlite")
        return (try MailPersistenceController(storeURL: url), dir)
    }

    private struct LegacyInboxProjectionFixture {
        let threadID: String
        let labels: [String]
        let unread: Bool
        let archived: Bool
        let mailboxIndexVersion: Int64
        let pendingAction: NativeActionKind?
        let completedAction: NativeActionKind?

        init(
            threadID: String,
            labels: [String],
            unread: Bool,
            archived: Bool,
            mailboxIndexVersion: Int64 = 1,
            pendingAction: NativeActionKind?,
            completedAction: NativeActionKind? = nil
        ) {
            self.threadID = threadID
            self.labels = labels
            self.unread = unread
            self.archived = archived
            self.mailboxIndexVersion = mailboxIndexVersion
            self.pendingAction = pendingAction
            self.completedAction = completedAction
        }
    }

    private func seedLegacyInboxProjectionStore(
        at url: URL,
        accountID: String = "legacy-account",
        rows: [LegacyInboxProjectionFixture]
    ) throws {
        let container = NSPersistentContainer(
            name: "LegacyInboxProjection",
            managedObjectModel: MailPersistenceController.makeModel()
        )
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        container.loadPersistentStores { _, error in
            loadError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let loadError { throw loadError }

        try container.viewContext.performAndWait {
            let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: container.viewContext)
            account.setValue(accountID, forKey: "accountID")
            account.setValue("legacy@example.com", forKey: "email")
            account.setValue(true, forKey: "isActive")

            for row in rows {
                let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: container.viewContext)
                thread.setValue(accountID, forKey: "accountID")
                thread.setValue(row.threadID, forKey: "threadID")
                thread.setValue("Legacy mail", forKey: "subject")
                thread.setValue("Legacy preview", forKey: "snippet")
                thread.setValue(String(data: try JSONEncoder().encode(row.labels), encoding: .utf8), forKey: "labels")
                thread.setValue(row.unread, forKey: "unread")
                thread.setValue(false, forKey: "starred")
                thread.setValue(row.archived, forKey: "archived")
                thread.setValue(Date(timeIntervalSince1970: 1), forKey: "lastMessageAt")
                thread.setValue(Date(timeIntervalSince1970: 1), forKey: "updatedAt")
                thread.setValue(Int64(1), forKey: "projectionVersion")
                // Old rows can predate this convenience projection entirely.
                // The reconciliation must not rely on sender or rule metadata.
                thread.setValue(nil, forKey: "latestSenderEmail")
                thread.setValue(row.mailboxIndexVersion, forKey: "mailboxIndexVersion")
                thread.setValue(false, forKey: "inInbox")
                thread.setValue(false, forKey: "inSent")
                thread.setValue(false, forKey: "inDraft")
                thread.setValue(false, forKey: "inSpam")
                thread.setValue(false, forKey: "inTrash")

                if let actionKind = row.pendingAction ?? row.completedAction {
                    let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: container.viewContext)
                    action.setValue("legacy-action-\(row.threadID)", forKey: "actionID")
                    action.setValue(accountID, forKey: "accountID")
                    action.setValue(actionKind.rawValue, forKey: "kind")
                    action.setValue("thread", forKey: "targetKind")
                    action.setValue(row.threadID, forKey: "targetID")
                    action.setValue(
                        row.pendingAction == nil
                            ? ActionStatus.completed.rawValue
                            : ActionStatus.pending.rawValue,
                        forKey: "status"
                    )
                    action.setValue(Int64(0), forKey: "tryCount")
                    action.setValue("\(actionKind.rawValue):\(row.threadID)", forKey: "dedupeKey")
                    action.setValue(Date(timeIntervalSince1970: 1), forKey: "createdAt")
                    action.setValue(Date(timeIntervalSince1970: 1), forKey: "updatedAt")
                }
            }
            try container.viewContext.save()
        }
        let store = try #require(container.persistentStoreCoordinator.persistentStores.first)
        try container.persistentStoreCoordinator.remove(store)
    }

    private func executeSQLite(_ sql: String, storeDirectory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [storeDirectory.appendingPathComponent("test.sqlite").path, sql]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    // SenderRule is retained solely for safe migration of existing local
    // stores; account removal must still clear its historical rows.
    private let accountScopedEntityNames = [
        "Thread", "Message", "MessageContent", "Attachment", "SenderRule",
        "SnoozedItem", "FollowUpReminder", "Draft", "UserAction", "Identity", "Meta",
        "MailOperationRecord",
    ]

    private func seedAccountRemovalFixture(
        _ controller: MailPersistenceController,
        accountIDs: [String] = ["acct-A", "acct-B"],
        activeAccountID: String = "acct-A"
    ) throws {
        for accountID in accountIDs {
            try controller.upsertAccount(
                Account(
                    id: accountID,
                    email: "\(accountID.lowercased())@example.com",
                    displayName: "Display \(accountID)",
                    avatarColor: accountID == "acct-A" ? "#AAAAAA" : "#BBBBBB"
                ),
                makeActive: accountID == activeAccountID
            )
        }

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            for (accountIndex, accountID) in accountIDs.enumerated() {
                let accountRequest = NSFetchRequest<NSManagedObject>(entityName: "Account")
                accountRequest.predicate = NSPredicate(format: "accountID == %@", accountID)
                accountRequest.fetchLimit = 1
                let account = try #require(try context.fetch(accountRequest).first)
                for (entityIndex, entityName) in accountScopedEntityNames.enumerated() {
                    let object = NSEntityDescription.insertNewObject(forEntityName: entityName, into: context)
                    object.setValue(accountID, forKey: "accountID")
                    let attributes = try #require(
                        controller.container.managedObjectModel.entitiesByName[entityName]?.attributesByName
                    )
                    for (attributeName, attribute) in attributes where attributeName != "accountID" {
                        let marker = "\(accountID)-\(entityName)-\(attributeName)"
                        switch attribute.attributeType {
                        case .stringAttributeType:
                            object.setValue(marker, forKey: attributeName)
                        case .booleanAttributeType:
                            object.setValue((accountIndex + entityIndex).isMultiple(of: 2), forKey: attributeName)
                        case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType:
                            object.setValue(Int64(100 + accountIndex * 20 + entityIndex), forKey: attributeName)
                        case .dateAttributeType:
                            object.setValue(
                                Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + accountIndex * 100 + entityIndex)),
                                forKey: attributeName
                            )
                        case .binaryDataAttributeType:
                            object.setValue(Data(marker.utf8), forKey: attributeName)
                        default:
                            Issue.record("Unhandled fixture attribute type for \(entityName).\(attributeName)")
                        }
                    }

                    // Gmail identifiers deliberately collide across accounts.
                    // Deleting by a remote identifier alone would erase B.
                    switch entityName {
                    case "Thread":
                        object.setValue("shared-thread", forKey: "threadID")
                    case "Message", "MessageContent":
                        object.setValue("shared-message", forKey: "gmailMessageID")
                        if entityName == "Message" {
                            object.setValue("shared-thread", forKey: "threadID")
                        }
                    case "Attachment":
                        object.setValue("shared-message", forKey: "gmailMessageID")
                        object.setValue("shared-attachment", forKey: "attachmentID")
                    case "SnoozedItem", "FollowUpReminder":
                        object.setValue("shared-thread", forKey: "threadID")
                    case "Draft":
                        object.setValue("shared-draft", forKey: "draftID")
                        object.setValue("unsynced \(accountID)", forKey: "bodyHTML")
                    case "UserAction":
                        // UserAction.actionID is globally unique in the current schema.
                        object.setValue("action-\(accountID)", forKey: "actionID")
                        object.setValue("pending-offline-\(accountID)", forKey: "payload")
                    case "Identity":
                        object.setValue("sender@example.com", forKey: "email")
                    case "Meta":
                        object.setValue("shared-key", forKey: "key")
                    case "MailOperationRecord":
                        object.setValue(account, forKey: "account")
                    case "SenderRule":
                        object.setValue("sender@example.com", forKey: "pattern")
                    default:
                        break
                    }
                }
            }

            let avatar = NSEntityDescription.insertNewObject(forEntityName: "DomainAvatar", into: context)
            avatar.setValue("example.com", forKey: "domain")
            avatar.setValue(Data([0x01, 0x02, 0x03]), forKey: "imageData")
            avatar.setValue(Date(timeIntervalSince1970: 1_700_001_000), forKey: "fetchedAt")
            try context.save()
        }
    }

    private func snapshot(
        _ controller: MailPersistenceController,
        entityNames: [String],
        predicate: NSPredicate? = nil
    ) throws -> [String: [[String: PersistenceSnapshotValue]]] {
        let context = controller.container.viewContext
        return try context.performAndWait {
            var result: [String: [[String: PersistenceSnapshotValue]]] = [:]
            for entityName in entityNames {
                let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
                request.predicate = predicate
                let attributes = try #require(
                    controller.container.managedObjectModel.entitiesByName[entityName]?.attributesByName
                )
                result[entityName] = try context.fetch(request).map { object in
                    try Dictionary(uniqueKeysWithValues: attributes.keys.map { name in
                        let value: PersistenceSnapshotValue
                        switch object.value(forKey: name) {
                        case let data as Data:
                            value = .data(data)
                        case let date as Date:
                            value = .date(date.timeIntervalSinceReferenceDate)
                        case let number as NSNumber:
                            value = .number(type: String(cString: number.objCType), value: number.stringValue)
                        case let string as String:
                            value = .string(string)
                        case nil:
                            value = .null
                        default:
                            throw CocoaError(.validationMissingMandatoryProperty)
                        }
                        return (name, value)
                    })
                }
            }
            return result
        }
    }

    @Test func removingAccountOnSQLiteIsAccountScopedCompleteMergedAndIdempotent() throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }
        try seedAccountRemovalFixture(controller)

        let bPredicate = NSPredicate(format: "accountID == %@", "acct-B")
        let bBefore = try snapshot(controller, entityNames: accountScopedEntityNames, predicate: bPredicate)
        let avatarBefore = try snapshot(controller, entityNames: ["DomainAvatar"])
        let viewContext = controller.container.viewContext
        let (registeredA, registeredB) = try viewContext.performAndWait {
            let aRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            aRequest.predicate = NSPredicate(format: "accountID == %@", "acct-A")
            let bRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            bRequest.predicate = bPredicate
            return (try #require(try viewContext.fetch(aRequest).first), try #require(try viewContext.fetch(bRequest).first))
        }

        #expect(try controller.removeAccount(id: "acct-A") == "acct-B")

        let aPredicate = NSPredicate(format: "accountID == %@", "acct-A")
        let aAfter = try snapshot(controller, entityNames: ["Account"] + accountScopedEntityNames, predicate: aPredicate)
        let removedEveryOwnedRow = aAfter.values.allSatisfy { $0.isEmpty }
        #expect(removedEveryOwnedRow, "Every account-owned row must be removed, including unsynced drafts/actions")
        #expect(try snapshot(controller, entityNames: accountScopedEntityNames, predicate: bPredicate) == bBefore)
        #expect(try snapshot(controller, entityNames: ["DomainAvatar"]) == avatarBefore)
        #expect(try controller.activeAccountID() == "acct-B")
        viewContext.performAndWait {
            #expect(registeredA.isDeleted || registeredA.managedObjectContext == nil)
            #expect(!registeredB.isDeleted)
            #expect(registeredB.value(forKey: "bodyHTML") as? String == "unsynced acct-B")
        }

        let afterFirstRemoval = try snapshot(
            controller,
            entityNames: ["Account"] + accountScopedEntityNames + ["DomainAvatar"]
        )
        #expect(try controller.removeAccount(id: "acct-A") == "acct-B")
        #expect(try snapshot(controller, entityNames: ["Account"] + accountScopedEntityNames + ["DomainAvatar"]) == afterFirstRemoval)
    }

    @Test func removingAccountsPreservesInactiveSelectionAndUsesPositionSuccessorWithWrap() throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }
        for id in ["acct-A", "acct-B", "acct-C"] {
            try controller.upsertAccount(
                Account(id: id, email: "\(id.lowercased())@example.com", displayName: id, avatarColor: "#505058"),
                makeActive: id == "acct-B"
            )
        }

        #expect(try controller.removeAccount(id: "acct-B") == "acct-C", "Active removal chooses the next stored position")
        #expect(try controller.removeAccount(id: "acct-C") == "acct-A", "The final stored position wraps to the first remaining account")
        #expect(try controller.removeAccount(id: "acct-A") == nil)

        let (inactiveController, inactiveDir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: inactiveDir) }
        try inactiveController.upsertAccount(
            Account(id: "acct-A", email: "a@example.com", displayName: "A", avatarColor: "#505058"),
            makeActive: true
        )
        try inactiveController.upsertAccount(
            Account(id: "acct-B", email: "b@example.com", displayName: "B", avatarColor: "#505058"),
            makeActive: false
        )
        #expect(
            try inactiveController.removeAccount(id: "acct-B") == "acct-A",
            "Removing an inactive account must preserve the active account"
        )
    }

    @Test func partialSQLiteBatchFailureMergesCommittedDeletesAndRemainsRetryable() throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }
        try seedAccountRemovalFixture(controller)

        let viewContext = controller.container.viewContext
        let registeredAObjects = try viewContext.performAndWait {
            try ["Thread", "Message"].map { entityName in
                let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
                request.predicate = NSPredicate(format: "accountID == %@", "acct-A")
                return try #require(try viewContext.fetch(request).first)
            }
        }
        try executeSQLite(
            "CREATE TRIGGER fail_message_content_delete BEFORE DELETE ON ZMESSAGECONTENT "
                + "BEGIN SELECT RAISE(FAIL, 'forced batch failure'); END;",
            storeDirectory: dir
        )

        do {
            _ = try controller.removeAccount(id: "acct-A")
            Issue.record("The injected later-entity batch failure should be surfaced")
        } catch {
            // Earlier SQLite batches are already committed. The Account row
            // intentionally remains so removing it can be retried safely.
        }

        let postFailureCounts = try viewContext.performAndWait {
            try ["Account", "Thread", "Message", "MessageContent"].map { entityName in
                let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
                request.predicate = NSPredicate(format: "accountID == %@", "acct-A")
                return try viewContext.count(for: request)
            }
        }
        #expect(postFailureCounts == [1, 0, 0, 1])
        viewContext.performAndWait {
            #expect(
                registeredAObjects.allSatisfy { $0.isDeleted || $0.managedObjectContext == nil },
                "Store-committed batch deletes must not remain live in viewContext when a later batch fails"
            )
        }

        try executeSQLite("DROP TRIGGER fail_message_content_delete;", storeDirectory: dir)
        #expect(try controller.removeAccount(id: "acct-A") == "acct-B")
    }

    @Test func accountRemovalFixedListMatchesTheModelSchema() throws {
        let model = MailPersistenceController.makeModel()
        try MailPersistenceController.validateAccountScopedModel(
            entityNames: MailPersistenceController.accountScopedEntityNames,
            model: model
        )
        #expect(!MailPersistenceController.accountScopedEntityNames.contains("DomainAvatar"))
    }

    @Test func accountScopedModelCheckThrowsForAMissingEntityListEntry() throws {
        let entityNames = MailPersistenceController.accountScopedEntityNames.filter {
            $0 != "Identity"
        }

        do {
            try MailPersistenceController.validateAccountScopedModel(
                entityNames: entityNames,
                model: MailPersistenceController.makeModel()
            )
            Issue.record("A missing account-scoped entity must fail startup model validation")
        } catch MailPersistenceError.invalidAccountScopedModel(let expected, let actual) {
            #expect(expected == entityNames.sorted())
            #expect(actual.contains("Identity"))
        }
    }

    @Test func accountScopedModelCheckThrowsForAnExtraModeledEntity() throws {
        let model = MailPersistenceController.makeModel()
        let extra = NSEntityDescription()
        extra.name = "UnexpectedAccountEntity"
        extra.managedObjectClassName = "NSManagedObject"
        let accountID = NSAttributeDescription()
        accountID.name = "accountID"
        accountID.attributeType = .stringAttributeType
        accountID.defaultValue = ""
        extra.properties = [accountID]
        model.entities.append(extra)

        do {
            try MailPersistenceController.validateAccountScopedModel(
                entityNames: MailPersistenceController.accountScopedEntityNames,
                model: model
            )
            Issue.record("An extra modeled account-scoped entity must fail startup validation")
        } catch MailPersistenceError.invalidAccountScopedModel(let expected, let actual) {
            #expect(expected == MailPersistenceController.accountScopedEntityNames.sorted())
            #expect(actual.contains("UnexpectedAccountEntity"))
        }
    }

    @Test func accountScopedModelCheckThrowsForADuplicateEntityListEntry() throws {
        let duplicated = MailPersistenceController.accountScopedEntityNames
            + [MailPersistenceController.accountScopedEntityNames[0]]

        do {
            try MailPersistenceController.validateAccountScopedModel(
                entityNames: duplicated,
                model: MailPersistenceController.makeModel()
            )
            Issue.record("A duplicate entry must fail in debug and release configurations")
        } catch MailPersistenceError.invalidAccountScopedModel(let expected, let actual) {
            #expect(expected == duplicated.sorted())
            #expect(actual.count == Set(actual).count)
        }
    }

    #if !DEBUG
    @Test func optimizedBuildStillExecutesTheThrowingModelCheck() throws {
        let duplicated = MailPersistenceController.accountScopedEntityNames
            + [MailPersistenceController.accountScopedEntityNames[0]]

        #expect(throws: MailPersistenceError.self) {
            try MailPersistenceController.validateAccountScopedModel(
                entityNames: duplicated,
                model: MailPersistenceController.makeModel()
            )
        }
    }
    #endif

    @Test func inMemoryAccountRemovalUsesTheSameIsolationAndIdempotencyContract() throws {
        let controller = try MailPersistenceController(inMemory: true)
        try seedAccountRemovalFixture(controller)
        let bPredicate = NSPredicate(format: "accountID == %@", "acct-B")
        let bBefore = try snapshot(controller, entityNames: accountScopedEntityNames, predicate: bPredicate)

        #expect(try controller.removeAccount(id: "acct-A") == "acct-B")
        #expect(try snapshot(controller, entityNames: accountScopedEntityNames, predicate: bPredicate) == bBefore)
        #expect(try controller.removeAccount(id: "acct-A") == "acct-B")
    }

    private func makeUserAction(
        actionID: String,
        accountID: String,
        dedupeKey: String,
        status: ActionStatus,
        in context: NSManagedObjectContext
    ) {
        let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
        action.setValue(actionID, forKey: "actionID")
        action.setValue(accountID, forKey: "accountID")
        action.setValue("archive", forKey: "kind")
        action.setValue("thread", forKey: "targetKind")
        action.setValue("thread-1", forKey: "targetID")
        action.setValue(status.rawValue, forKey: "status")
        action.setValue(0, forKey: "tryCount")
        action.setValue(dedupeKey, forKey: "dedupeKey")
        action.setValue(Date(), forKey: "createdAt")
        action.setValue(Date(), forKey: "updatedAt")
    }

    @Test func hasActiveActionIsTrueWhilePending() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.container.viewContext
        let isActive = try context.performAndWait {
            makeUserAction(actionID: "a1", accountID: "acct-1", dedupeKey: "archive:thread:t1", status: .pending, in: context)
            try context.save()
            return try controller.hasActiveAction(accountID: "acct-1", dedupeKey: "archive:thread:t1", in: context)
        }

        #expect(isActive == true)
    }

    @Test func hasActiveActionIsFalseAfterCompletion() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.container.viewContext
        let isActive = try context.performAndWait {
            makeUserAction(actionID: "a1", accountID: "acct-1", dedupeKey: "archive:thread:t1", status: .completed, in: context)
            try context.save()
            return try controller.hasActiveAction(accountID: "acct-1", dedupeKey: "archive:thread:t1", in: context)
        }

        #expect(isActive == false)
    }

    @Test func hasActiveActionIsScopedToAccount() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.container.viewContext
        let isActive = try context.performAndWait {
            makeUserAction(actionID: "a1", accountID: "acct-1", dedupeKey: "archive:thread:t1", status: .pending, in: context)
            try context.save()
            return try controller.hasActiveAction(accountID: "acct-2", dedupeKey: "archive:thread:t1", in: context)
        }

        #expect(isActive == false)
    }

    @Test func completedAndPendingActionsWithSameDedupeKeySaveCleanlyOnSQLite() throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = controller.container.viewContext

        let count = try context.performAndWait {
            makeUserAction(actionID: "a1", accountID: "acct-1", dedupeKey: "archive:thread:t1", status: .completed, in: context)
            makeUserAction(actionID: "a2", accountID: "acct-1", dedupeKey: "archive:thread:t1", status: .pending, in: context)
            try context.save()

            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            return try context.count(for: request)
        }
        #expect(count == 2)
    }

    @Test func upsertingSameThreadTwiceOnSQLiteYieldsOneRowWithNewerValues() throws {
        // Two separate contexts, as two real sync passes would use (each sync
        // iteration opens its own background context). Inserting a second
        // object with the same constraint key into the SAME still-resident
        // context as an unsaved prior insert is not what
        // NSMergeByPropertyObjectTrumpMergePolicy is built to resolve, and
        // can make Core Data's optimistic-locking retry loop fail to
        // converge. Cross-context conflict resolution (this test's shape) is
        // the documented, reliable use of the merge policy.
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }

        func makeThread(subject: String, in context: NSManagedObjectContext) throws {
            let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
            thread.setValue("acct-1", forKey: "accountID")
            thread.setValue("thread-1", forKey: "threadID")
            thread.setValue(subject, forKey: "subject")
            thread.setValue(false, forKey: "unread")
            thread.setValue(false, forKey: "starred")
            thread.setValue(false, forKey: "archived")
            thread.setValue(Date(), forKey: "lastMessageAt")
            thread.setValue(Date(), forKey: "updatedAt")
            try context.save()
        }

        try makeThread(subject: "Original", in: controller.newBackgroundContext())
        try makeThread(subject: "Updated", in: controller.newBackgroundContext())

        let context = controller.container.viewContext
        let rows = try context.performAndWait {
            context.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            return try context.fetch(request)
        }
        #expect(rows.count == 1)
        #expect(rows.first?.value(forKey: "subject") as? String == "Updated")
    }

    @Test func upsertingSameAccountTwicePreservesSyncFieldsOnSQLite() throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }

        let account = Account(id: "acct-1", email: "jordan@example.com", displayName: "Jordan", avatarColor: "#505058")
        try controller.upsertAccount(account, makeActive: true)

        let context = controller.newBackgroundContext()
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
            request.predicate = NSPredicate(format: "accountID == %@", "acct-1")
            let saved = try #require(try context.fetch(request).first)
            saved.setValue("history-1", forKey: "historyID")
            saved.setValue(true, forKey: "needsFullSync")
            try context.save()
        }

        try controller.upsertAccount(account, makeActive: true)

        let rows = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
            return try controller.container.viewContext.fetch(request)
        }
        #expect(rows.count == 1)
        #expect(rows.first?.value(forKey: "historyID") as? String == "history-1")
        #expect(rows.first?.value(forKey: "needsFullSync") as? Bool == true)
    }

    @Test func firstUpsertBecomesActiveEvenWhenMakeActiveIsFalse() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "jordan@example.com", displayName: "Jordan", avatarColor: "#505058")

        try controller.upsertAccount(account, makeActive: false)

        #expect(try controller.activeAccountID() == account.id)
    }

    @Test func upsertMakeActiveFalseKeepsCurrentActiveAccount() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "jordan@example.com", displayName: "Jordan", avatarColor: "#505058")

        try controller.upsertAccount(account, makeActive: true)
        try controller.upsertAccount(account, makeActive: false)

        #expect(try controller.activeAccountID() == account.id)
    }

    @Test func setActiveAccountUnknownIDKeepsCurrentActiveAccount() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let first = Account(id: "acct-1", email: "one@example.com", displayName: "One", avatarColor: "#505058")
        let second = Account(id: "acct-2", email: "two@example.com", displayName: "Two", avatarColor: "#505058")

        try controller.upsertAccount(first, makeActive: true)
        try controller.upsertAccount(second, makeActive: false)

        do {
            try controller.setActiveAccount(id: "missing-account")
            Issue.record("setActiveAccount should throw for an unknown account id")
        } catch MailPersistenceError.accountNotFound(let id) {
            #expect(id == "missing-account")
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        #expect(try controller.activeAccountID() == first.id)
    }

    @Test func concurrentActiveAccountUpsertsLeaveOnlyOneActiveAccountOnSQLite() async throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }

        let accounts = (0..<16).map { index in
            Account(
                id: "acct-\(index)",
                email: "jordan+\(index)@example.com",
                displayName: "Account \(index)",
                avatarColor: "#505058"
            )
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask {
                    try controller.upsertAccount(account, makeActive: true)
                }
            }
            try await group.waitForAll()
        }

        let rows = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
            return try controller.container.viewContext.fetch(request)
        }
        #expect(rows.count == accounts.count)
        #expect(rows.filter { ($0.value(forKey: "isActive") as? Bool) == true }.count == 1)
    }

    @Test func sameThreadIDUnderDifferentAccountsCoexistsOnSQLite() throws {
        let (controller, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = controller.container.viewContext

        func makeThread(accountID: String) {
            let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
            thread.setValue(accountID, forKey: "accountID")
            thread.setValue("thread-1", forKey: "threadID")
            thread.setValue("Subject", forKey: "subject")
            thread.setValue(false, forKey: "unread")
            thread.setValue(false, forKey: "starred")
            thread.setValue(false, forKey: "archived")
            thread.setValue(Date(), forKey: "lastMessageAt")
            thread.setValue(Date(), forKey: "updatedAt")
        }

        let count = try context.performAndWait {
            makeThread(accountID: "acct-1")
            makeThread(accountID: "acct-2")
            try context.save()

            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            return try context.count(for: request)
        }
        #expect(count == 2)
    }

    @Test func storeIsExcludedFromBackupAfterInit() throws {
        let (_, dir) = try makeSQLiteController()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")

        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func incompatibleStoreIsDestroyedAndRecreatedOnInit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")

        // Create a store on disk using a deliberately incompatible one-entity model.
        let incompatibleModel = NSManagedObjectModel()
        let oneOffEntity = NSEntityDescription()
        oneOffEntity.name = "SomeOtherEntity"
        oneOffEntity.managedObjectClassName = "NSManagedObject"
        let attribute = NSAttributeDescription()
        attribute.name = "value"
        attribute.attributeType = .stringAttributeType
        oneOffEntity.properties = [attribute]
        incompatibleModel.entities = [oneOffEntity]

        let container = NSPersistentContainer(name: "Incompatible", managedObjectModel: incompatibleModel)
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        container.persistentStoreDescriptions = [description]

        var setupError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        container.loadPersistentStores { _, error in
            setupError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let setupError {
            throw setupError
        }

        // Now init the real controller against the same URL. The on-disk store's
        // model is incompatible with ZenMail's model, so this must destroy +
        // recreate rather than throw.
        let controller = try MailPersistenceController(storeURL: url)
        #expect(controller.container.persistentStoreCoordinator.persistentStores.count == 1)
    }

    @Test func modelHasFetchIndexesForHotQueries() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let model = controller.container.managedObjectModel

        let thread = try #require(model.entitiesByName["Thread"])
        let threadIndexProperties = Set(
            thread.indexes.flatMap { $0.elements.compactMap { $0.property?.name } }
        )
        #expect(threadIndexProperties.isSuperset(of: ["accountID", "lastMessageAt"]))
        #expect(thread.indexes.contains { index in
            index.elements.compactMap { $0.property?.name } == ["accountID", "labels", "lastMessageAt"]
        })
        #expect(MailPersistenceController.threadProjectionFetchBatchSize == 50)

        let message = try #require(model.entitiesByName["Message"])
        #expect(message.indexes.contains { index in
            index.elements.compactMap { $0.property?.name } == ["accountID", "threadID", "date"]
        })

        let userAction = try #require(model.entitiesByName["UserAction"])
        let userActionIndexProperties = Set(
            userAction.indexes.flatMap { $0.elements.compactMap { $0.property?.name } }
        )
        #expect(userActionIndexProperties.isSuperset(of: ["status", "executeAfter"]))

        let snoozedItem = try #require(model.entitiesByName["SnoozedItem"])
        let snoozedItemIndexProperties = Set(
            snoozedItem.indexes.flatMap { $0.elements.compactMap { $0.property?.name } }
        )
        #expect(snoozedItemIndexProperties.contains("snoozedUntil"))
    }

    /// Account-scoping edge case: a past-due SnoozedItem under account B must
    /// never surface when sweeping account A, even though both threads would
    /// otherwise match on `snoozedUntil <= now` alone.
    @Test func expiredSnoozedThreadIDsReturnsOnlyPastDueRowsForRequestedAccount() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.newBackgroundContext()

        func makeSnoozedItem(accountID: String, threadID: String, snoozedUntil: Date, in context: NSManagedObjectContext) {
            let item = NSEntityDescription.insertNewObject(forEntityName: "SnoozedItem", into: context)
            item.setValue(accountID, forKey: "accountID")
            item.setValue(threadID, forKey: "threadID")
            item.setValue(snoozedUntil, forKey: "snoozedUntil")
            item.setValue(Date(), forKey: "createdAt")
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try context.performAndWait {
            makeSnoozedItem(accountID: "acct-A", threadID: "thread-past-due-A", snoozedUntil: now.addingTimeInterval(-60), in: context)
            makeSnoozedItem(accountID: "acct-A", threadID: "thread-future-A", snoozedUntil: now.addingTimeInterval(60), in: context)
            makeSnoozedItem(accountID: "acct-B", threadID: "thread-past-due-B", snoozedUntil: now.addingTimeInterval(-60), in: context)
            try context.save()
        }

        let expired = try controller.expiredSnoozedThreadIDs(accountID: "acct-A", now: now)

        #expect(expired == ["thread-past-due-A"])
    }

    @Test func pruneInboxThreadsSparesSnoozedThreads() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.newBackgroundContext()

        func makeThread(threadID: String, labels: [String], snoozedUntil: Date?, in context: NSManagedObjectContext) throws {
            let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
            thread.setValue("acct-1", forKey: "accountID")
            thread.setValue(threadID, forKey: "threadID")
            thread.setValue("Subject", forKey: "subject")
            thread.setValue(false, forKey: "unread")
            thread.setValue(false, forKey: "starred")
            thread.setValue(false, forKey: "archived")
            thread.setValue(Date(), forKey: "lastMessageAt")
            thread.setValue(Date(), forKey: "updatedAt")
            let labelsData = try JSONEncoder().encode(labels)
            let labelsString = String(data: labelsData, encoding: .utf8)
            thread.setValue(labelsString, forKey: "labels")
            if let snoozedUntil {
                thread.setValue(snoozedUntil, forKey: "snoozedUntil")
            }
        }

        func makeSnoozedItem(threadID: String, snoozedUntil: Date, in context: NSManagedObjectContext) {
            let item = NSEntityDescription.insertNewObject(forEntityName: "SnoozedItem", into: context)
            item.setValue("acct-1", forKey: "accountID")
            item.setValue(threadID, forKey: "threadID")
            item.setValue(snoozedUntil, forKey: "snoozedUntil")
            item.setValue(Date(), forKey: "createdAt")
        }

        let snoozedUntilTime = Date().addingTimeInterval(3600)

        var capturedError: Error?
        context.performAndWait {
            do {
                // Snoozed thread T (should NOT be pruned)
                try makeThread(threadID: "thread-snoozed", labels: ["INBOX"], snoozedUntil: snoozedUntilTime, in: context)
                makeSnoozedItem(threadID: "thread-snoozed", snoozedUntil: snoozedUntilTime, in: context)

                // Un-snoozed INBOX thread U (should BE pruned)
                try makeThread(threadID: "thread-unsnoozed", labels: ["INBOX"], snoozedUntil: nil, in: context)

                try context.save()
            } catch {
                capturedError = error
            }
        }
        if let capturedError {
            throw capturedError
        }

        // Call prune with empty keepingThreadIDs
        try controller.pruneInboxThreads(accountID: "acct-1", keepingThreadIDs: [])

        // Verify snoozed thread T still exists
        let viewContext = controller.container.viewContext
        let existingThreads = try viewContext.performAndWait {
            viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@", "acct-1")
            return try viewContext.fetch(request)
        }

        let snoozedThreadExists = existingThreads.contains { $0.value(forKey: "threadID") as? String == "thread-snoozed" }
        let unsnoozedThreadExists = existingThreads.contains { $0.value(forKey: "threadID") as? String == "thread-unsnoozed" }

        #expect(snoozedThreadExists == true, "Snoozed thread should NOT be pruned")
        #expect(unsnoozedThreadExists == false, "Un-snoozed INBOX thread should be pruned")
    }

    /// Data-loss window: `unsnoozeExpired` clears `Thread.snoozedUntil`
    /// optimistically before the remote unsnooze is confirmed; the durable
    /// SnoozedItem row is only removed after the remote call succeeds. If a
    /// full sync's prune runs inside that window (soft remote failure with a
    /// retry scheduled), the thread has `snoozedUntil == nil`, stale local
    /// labels still contain INBOX, and it is absent from `keepingThreadIDs`
    /// — so the prune must ALSO spare any thread that still has a
    /// SnoozedItem row.
    @Test func pruneInboxThreadsSparesThreadsWithPendingSnoozedItemRows() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let context = controller.newBackgroundContext()

        var capturedError: Error?
        context.performAndWait {
            do {
                // Thread in the post-optimistic-clear state: snoozedUntil is
                // nil, but its durable SnoozedItem row still exists.
                let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
                thread.setValue("acct-1", forKey: "accountID")
                thread.setValue("thread-pending-unsnooze", forKey: "threadID")
                thread.setValue("Subject", forKey: "subject")
                thread.setValue(false, forKey: "unread")
                thread.setValue(false, forKey: "starred")
                thread.setValue(false, forKey: "archived")
                thread.setValue(Date(), forKey: "lastMessageAt")
                thread.setValue(Date(), forKey: "updatedAt")
                let labelsData = try JSONEncoder().encode(["INBOX"])
                thread.setValue(String(data: labelsData, encoding: .utf8), forKey: "labels")

                let message = NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
                message.setValue("acct-1", forKey: "accountID")
                message.setValue("thread-pending-unsnooze", forKey: "threadID")
                message.setValue("msg-pending-unsnooze", forKey: "gmailMessageID")
                message.setValue(Date(), forKey: "date")

                let item = NSEntityDescription.insertNewObject(forEntityName: "SnoozedItem", into: context)
                item.setValue("acct-1", forKey: "accountID")
                item.setValue("thread-pending-unsnooze", forKey: "threadID")
                item.setValue(Date().addingTimeInterval(-60), forKey: "snoozedUntil")
                item.setValue(Date(), forKey: "createdAt")

                try context.save()
            } catch {
                capturedError = error
            }
        }
        if let capturedError {
            throw capturedError
        }

        try controller.pruneInboxThreads(accountID: "acct-1", keepingThreadIDs: [])

        let viewContext = controller.container.viewContext
        let (threadCount, messageCount) = try viewContext.performAndWait {
            viewContext.refreshAllObjects()
            let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            threadRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                "acct-1",
                "thread-pending-unsnooze"
            )
            let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
            messageRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                "acct-1",
                "thread-pending-unsnooze"
            )
            return (try viewContext.count(for: threadRequest), try viewContext.count(for: messageRequest))
        }

        #expect(threadCount == 1, "Thread with a pending SnoozedItem row must survive the prune")
        #expect(messageCount == 1, "Messages of a pending-snooze thread must survive the prune")
    }

    @Test func implementationArtifactsDoNotMentionExternalReferenceProduct() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let roots = [
            repo.appendingPathComponent("Sources/ZenMailNative"),
            repo.appendingPathComponent("Tests/ZenMailNativeTests"),
        ]
        let forbidden = ["mime", "stream"].joined()

        for root in roots {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" || $0.pathExtension == "js" || $0.pathExtension == "md" } ?? []
            for file in files {
                let contents = try String(contentsOf: file, encoding: .utf8)
                #expect(!contents.lowercased().contains(forbidden), "Forbidden reference in \(file.path)")
            }
        }
    }

    /// Regression lock for backward-compatible model evolution: a new
    /// required attribute must provide a default value, so rows written by a
    /// legacy import or older in-flight writer do not fail Core Data's non-nil
    /// validation on launch.
    @Test func everyRequiredAttributeHasADefaultValue() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let model = controller.container.managedObjectModel

        var violations: [String] = []
        for entity in model.entities {
            for (name, attribute) in entity.attributesByName where !attribute.isOptional {
                if attribute.defaultValue == nil {
                    violations.append("\(entity.name ?? "?").\(name)")
                }
            }
        }

        #expect(violations.isEmpty, "Required attributes missing a defaultValue: \(violations.sorted())")
    }

    /// The destroy-and-recreate fallback in `init` used to just delete an
    /// incompatible on-disk store. That store can hold data that isn't
    /// rebuildable from Gmail (unsynced drafts, pending offline actions), so
    /// destroying it silently loses user work. This locks in that the store
    /// file set is salvaged to a `.recovery` sibling before destruction.
    @Test func incompatibleStoreFilesAreSalvagedBeforeDestroy() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")

        // Seed a store on disk using a variant of ZenMail's real model where
        // "Account.position" is a string instead of an integer. Same entity
        // and attribute name (same table/column), incompatible type — a
        // change automatic lightweight migration cannot infer (unlike an
        // added optional attribute or a whole new entity, both of which Core
        // Data's SQLite migrator silently absorbs without ever calling this
        // controller's incompatible-store branch). This is what a real
        // schema-breaking change looks like on disk.
        let incompatibleModel = MailPersistenceController.makeModel()
        let accountEntity = try #require(incompatibleModel.entitiesByName["Account"])
        let positionAttribute = try #require(accountEntity.attributesByName["position"])
        positionAttribute.attributeType = .stringAttributeType
        positionAttribute.defaultValue = nil

        let seedContainer = NSPersistentContainer(name: "Incompatible", managedObjectModel: incompatibleModel)
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        seedContainer.persistentStoreDescriptions = [description]

        var setupError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        seedContainer.loadPersistentStores { _, error in
            setupError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let setupError {
            throw setupError
        }

        // Write a row so this stands in for real unsynced data (a dirty draft,
        // a pending offline action) rather than an empty file.
        let seedContext = seedContainer.viewContext
        try seedContext.performAndWait {
            let object = NSEntityDescription.insertNewObject(forEntityName: "Account", into: seedContext)
            object.setValue("acct-salvage", forKey: "accountID")
            object.setValue("salvage@example.com", forKey: "email")
            object.setValue("salvage-me", forKey: "position")
            object.setValue(true, forKey: "isActive")
            object.setValue(false, forKey: "needsFullSync")
            try seedContext.save()
        }

        let filesBefore = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        #expect(filesBefore.contains(url.lastPathComponent), "expected the seeded store file to exist before init")

        // Init the real controller against the same URL. The on-disk store's
        // model is incompatible, so this destroys + recreates — but must
        // salvage the original file set first.
        _ = try MailPersistenceController(storeURL: url)

        let filesAfter = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        for original in filesBefore {
            #expect(
                filesAfter.contains(original + ".recovery"),
                "expected \(original).recovery to exist after the destroy-and-recreate fallback ran"
            )
        }
        #expect(filesAfter.contains(url.lastPathComponent), "expected a freshly recreated store at the original path")
    }

    /// A live store file set can survive an interrupted replacement with
    /// metadata that claims the current model while its SQLite tables still
    /// have an older shape. Core Data then opens the store without migration,
    /// and `count(for:)` returns `NSNotFound` after the first mailbox query.
    /// Startup must detect that split-brain state before sync begins, salvage
    /// the store, and rebuild the Gmail-recoverable cache.
    @Test func currentMetadataWithMissingMailboxColumnsIsSalvagedAndRebuilt() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")

        let seedContainer = NSPersistentContainer(
            name: "StalePhysicalSchema",
            managedObjectModel: MailPersistenceController.makeModel()
        )
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        seedContainer.persistentStoreDescriptions = [description]

        var setupError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        seedContainer.loadPersistentStores { _, error in
            setupError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let setupError { throw setupError }

        let context = seedContainer.viewContext
        try context.performAndWait {
            let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: context)
            account.setValue("stale-account", forKey: "accountID")
            account.setValue("stale@example.com", forKey: "email")
            account.setValue(true, forKey: "isActive")
            try context.save()
        }

        let store = try #require(seedContainer.persistentStoreCoordinator.persistentStores.first)
        try seedContainer.persistentStoreCoordinator.remove(store)
        try executeSQLiteAtURL("ALTER TABLE ZTHREAD DROP COLUMN ZMAILBOXINDEXVERSION", url: url)

        let controller = try MailPersistenceController(storeURL: url)

        #expect(try controller.threadProjection(accountID: "stale-account", mailbox: .inbox).isEmpty)
        #expect(
            FileManager.default.fileExists(atPath: url.path + ".recovery"),
            "the physically stale store must be retained for recovery instead of silently discarded"
        )
    }

    @Test func ordinaryLegacyMailboxSchemaMigratesWithoutDiscardingLocalState() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")

        let legacyModel = MailPersistenceController.makeModel()
        let legacyThread = try #require(legacyModel.entitiesByName["Thread"])
        let mailboxProperties = Set([
            "mailboxIndexVersion", "inInbox", "inSent", "inDraft", "inSpam", "inTrash",
        ])
        legacyThread.properties = legacyThread.properties.filter { !mailboxProperties.contains($0.name) }
        legacyModel.entities = legacyModel.entities.filter { $0.name != "ContactIndex" }

        let legacy = NSPersistentContainer(name: "LegacyMailboxSchema", managedObjectModel: legacyModel)
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        legacy.persistentStoreDescriptions = [description]
        var setupError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        legacy.loadPersistentStores { _, error in
            setupError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let setupError { throw setupError }

        try legacy.viewContext.performAndWait {
            let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: legacy.viewContext)
            account.setValue("legacy-account", forKey: "accountID")
            account.setValue("legacy@example.com", forKey: "email")
            account.setValue(true, forKey: "isActive")
            try legacy.viewContext.save()
        }
        let store = try #require(legacy.persistentStoreCoordinator.persistentStores.first)
        try legacy.persistentStoreCoordinator.remove(store)

        let controller = try MailPersistenceController(storeURL: url)

        #expect(try controller.activeAccountID() == "legacy-account")
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".recovery"))
    }

    @Test func legacyInboxProjectionRepairUsesRemoteInboxLabelsForOldRowsWithoutRuleOrSender() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        try seedLegacyInboxProjectionStore(at: url, rows: [
            .init(
                threadID: "previously-denied",
                labels: ["INBOX", "UNREAD"],
                unread: false,
                archived: true,
                pendingAction: nil
            ),
        ])

        let controller = try MailPersistenceController(storeURL: url)
        // Construction is deliberately inert: Gmail metadata, not retained
        // rules or sender projections, decides whether to expose this row.
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox).isEmpty)
        #expect(try controller.metaValue(
            accountID: "",
            key: MailPersistenceController.legacyInboxProjectionRepairMetaKey
        ) == nil)

        let batch = try controller.legacyInboxProjectionRepairBatch()
        #expect(!batch.isComplete)
        #expect(batch.candidates.map(\.threadID) == ["previously-denied"])
        #expect(batch.candidates.first?.expectedLabelIDs == ["INBOX", "UNREAD"])

        // An offline/erroring remote request does not call apply, so a retry
        // gets the same unresolved candidate instead of a completed marker.
        let unresolvedRetry = try controller.legacyInboxProjectionRepairBatch()
        #expect(unresolvedRetry.markerValue == batch.markerValue)
        #expect(unresolvedRetry.candidates.map(\.threadID) == ["previously-denied"])

        let applied = try controller.applyLegacyInboxProjectionRepairBatch(
            batch,
            remoteStates: [.labels(["INBOX", "UNREAD"])]
        )
        #expect(applied.didAdvanceCursor)
        #expect(applied.updatedThreads.map(\.threadID) == ["previously-denied"])
        let inbox = try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox)
        #expect(inbox.map(\.id) == ["previously-denied"])
        #expect(inbox.first?.isUnread == true)
        #expect(try controller.unreadThreadCount(accountID: "legacy-account", mailbox: .inbox) == 1)

        let completion = try controller.legacyInboxProjectionRepairBatch()
        #expect(completion.isComplete)
        #expect(try controller.metaValue(
            accountID: "",
            key: MailPersistenceController.legacyInboxProjectionRepairMetaKey
        ) == "complete")
    }

    @Test func legacyInboxProjectionRepairKeepsV0CandidatesForLaterRemoteBatches() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        let rows = (0...20).map { index in
            LegacyInboxProjectionFixture(
                threadID: String(format: "candidate-%02d", index),
                labels: ["INBOX", "UNREAD"],
                unread: false,
                archived: true,
                mailboxIndexVersion: 0,
                pendingAction: nil
            )
        }
        try seedLegacyInboxProjectionStore(at: url, rows: rows)

        let controller = try MailPersistenceController(storeURL: url)
        let firstBatch = try controller.legacyInboxProjectionRepairBatch(batchLimit: 20)
        #expect(firstBatch.candidates.count == 20)
        #expect(firstBatch.candidates.last?.threadID == "candidate-19")
        _ = try controller.applyLegacyInboxProjectionRepairBatch(
            firstBatch,
            remoteStates: firstBatch.candidates.map { _ in .labels(["INBOX", "UNREAD"]) }
        )

        // The next v0 row remains hidden and eligible until its own Gmail
        // metadata request succeeds. Engine maintenance must not invoke the
        // mailbox-index migration between these two batches.
        let laterBatch = try controller.legacyInboxProjectionRepairBatch(batchLimit: 20)
        #expect(laterBatch.candidates.map(\.threadID) == ["candidate-20"])
        let state = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                "legacy-account",
                "candidate-20"
            )
            let row = try #require(try controller.container.viewContext.fetch(request).first)
            return (
                row.value(forKey: "archived") as? Bool,
                row.value(forKey: "mailboxIndexVersion") as? Int64
            )
        }
        #expect(state.0 == true)
        #expect(state.1 == 0)
    }

    @Test func legacyInboxProjectionRepairDoesNotUndoPendingMailboxActions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        try seedLegacyInboxProjectionStore(at: url, rows: [
            .init(
                threadID: "pending-archive",
                labels: ["INBOX", "UNREAD"],
                unread: true,
                archived: true,
                mailboxIndexVersion: 0,
                pendingAction: .archive
            ),
            .init(
                threadID: "pending-mark-read",
                labels: ["INBOX", "UNREAD"],
                unread: false,
                archived: true,
                pendingAction: .markRead
            ),
            .init(
                threadID: "pending-mark-unread",
                labels: ["INBOX"],
                unread: true,
                archived: true,
                pendingAction: .markUnread
            ),
        ])

        let controller = try MailPersistenceController(storeURL: url)
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox).isEmpty)

        let batch = try controller.legacyInboxProjectionRepairBatch()
        let remoteStates = batch.candidates.map { candidate -> LegacyInboxProjectionRemoteState in
            switch candidate.threadID {
            case "pending-archive":
                return .labels(["ALL_MAIL"])
            case "pending-mark-read":
                return .labels(["INBOX", "UNREAD"])
            default:
                return .labels(["INBOX"])
            }
        }
        let applied = try controller.applyLegacyInboxProjectionRepairBatch(
            batch,
            remoteStates: remoteStates
        )
        #expect(!applied.didAdvanceCursor)
        #expect(applied.updatedThreads.isEmpty)
        // A same-launch retry is deliberately blocked: it must wait for a new
        // maintenance lifetime rather than racing the user's optimistic action.
        let blockedRetry = try controller.legacyInboxProjectionRepairBatch()
        #expect(!blockedRetry.isComplete)
        #expect(blockedRetry.candidates.isEmpty)
        // Even if another maintenance caller asks for index migration now,
        // unresolved INBOX/archive rows remain hidden until Gmail answers.
        #expect(try controller.advanceMailboxIndexMigration() == false)
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox).isEmpty)

        let preserved = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@", "legacy-account")
            return try controller.container.viewContext.fetch(request).reduce(into: [String: (Bool, Bool)]()) { rows, row in
                guard let threadID = row.value(forKey: "threadID") as? String else { return }
                rows[threadID] = (
                    row.value(forKey: "archived") as? Bool ?? false,
                    row.value(forKey: "unread") as? Bool ?? false
                )
            }
        }
        #expect(preserved["pending-archive"]?.0 == true)
        #expect(preserved["pending-archive"]?.1 == true)
        #expect(preserved["pending-mark-read"]?.0 == true)
        #expect(preserved["pending-mark-read"]?.1 == false)
        #expect(preserved["pending-mark-unread"]?.0 == true)
        #expect(preserved["pending-mark-unread"]?.1 == true)
        let pendingArchiveVersion = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                "legacy-account",
                "pending-archive"
            )
            return try controller.container.viewContext.fetch(request).first?
                .value(forKey: "mailboxIndexVersion") as? Int64
        }
        #expect(pendingArchiveVersion == 0)
    }

    @Test func legacyInboxProjectionRepairUsesRemoteNoInboxLabelsForCompletedArchives() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        try seedLegacyInboxProjectionStore(at: url, rows: [
            .init(
                threadID: "completed-normal-archive",
                labels: ["INBOX", "UNREAD"],
                unread: true,
                archived: true,
                pendingAction: nil,
                completedAction: .archive
            ),
        ])

        let controller = try MailPersistenceController(storeURL: url)
        let batch = try controller.legacyInboxProjectionRepairBatch()
        let applied = try controller.applyLegacyInboxProjectionRepairBatch(
            batch,
            remoteStates: [.labels(["ALL_MAIL"])]
        )
        #expect(applied.didAdvanceCursor)
        #expect(applied.updatedThreads.map(\.threadID) == ["completed-normal-archive"])
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox).isEmpty)

        let state = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                "legacy-account",
                "completed-normal-archive"
            )
            let row = try #require(try controller.container.viewContext.fetch(request).first)
            let labels = try JSONDecoder().decode(
                [String].self,
                from: try #require((row.value(forKey: "labels") as? String)?.data(using: .utf8))
            )
            return (
                row.value(forKey: "archived") as? Bool,
                row.value(forKey: "unread") as? Bool,
                labels
            )
        }
        #expect(state.0 == true)
        #expect(state.1 == false)
        #expect(state.2 == ["ALL_MAIL"])
    }

    @Test func legacyInboxProjectionRepairDeletesConfirmedMissingV0ThreadBeforeIndexCompletion() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        try seedLegacyInboxProjectionStore(at: url, rows: [
            .init(
                threadID: "remote-404",
                labels: ["INBOX", "UNREAD"],
                unread: false,
                archived: true,
                mailboxIndexVersion: 0,
                pendingAction: nil
            ),
        ])

        let controller = try MailPersistenceController(storeURL: url)
        let batch = try controller.legacyInboxProjectionRepairBatch()
        let applied = try controller.applyLegacyInboxProjectionRepairBatch(
            batch,
            remoteStates: [.missing]
        )
        #expect(applied.didAdvanceCursor)
        #expect(applied.updatedThreads.map(\.threadID) == ["remote-404"])
        #expect(try controller.legacyInboxProjectionRepairBatch().isComplete)
        #expect(try controller.advanceMailboxIndexMigration())
        #expect(try controller.threadProjection(
            accountID: "legacy-account",
            threadID: "remote-404"
        ) == nil)
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .allMail).isEmpty)
    }

    @Test func legacyInboxProjectionRepairDoesNotOverwriteAThreadChangedDuringRemoteFetch() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        try seedLegacyInboxProjectionStore(at: url, rows: [
            .init(
                threadID: "changed-during-fetch",
                labels: ["INBOX", "UNREAD"],
                unread: true,
                archived: true,
                mailboxIndexVersion: 0,
                pendingAction: nil
            ),
        ])

        let controller = try MailPersistenceController(storeURL: url)
        let batch = try controller.legacyInboxProjectionRepairBatch()
        // A mark-read staged while the repair's Gmail fetch is in flight. Its
        // updatedAt guard must prevent the in-flight repair from rolling it
        // back, and it must not resolve the ambiguous row into the Inbox.
        #expect(try controller.stageMailboxIntent(
            accountID: "legacy-account",
            kind: .markRead,
            dedupeKey: "markRead:changed-during-fetch",
            payload: NativeUserActionPayload(
                threadID: "changed-during-fetch",
                messageIDs: try controller.messageIDsForThread(
                    accountID: "legacy-account", threadID: "changed-during-fetch"
                ),
                until: nil
            ),
            operationRequestID: UUID()
        )?.didChangeThread == true)
        let applied = try controller.applyLegacyInboxProjectionRepairBatch(
            batch,
            remoteStates: [.labels(["INBOX", "UNREAD"])]
        )
        #expect(!applied.didAdvanceCursor)
        #expect(applied.updatedThreads.isEmpty)
        let blockedRetry = try controller.legacyInboxProjectionRepairBatch()
        #expect(!blockedRetry.isComplete)
        #expect(blockedRetry.candidates.isEmpty)
        #expect(try controller.metaValue(
            accountID: "",
            key: MailPersistenceController.legacyInboxProjectionRepairMetaKey
        ) != "complete")
        #expect(try controller.advanceMailboxIndexMigration() == false)
        #expect(try controller.threadProjection(accountID: "legacy-account", mailbox: .inbox).isEmpty)
        let state = try controller.container.viewContext.performAndWait {
            controller.container.viewContext.refreshAllObjects()
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                "legacy-account",
                "changed-during-fetch"
            )
            let row = try #require(try controller.container.viewContext.fetch(request).first)
            return (
                row.value(forKey: "archived") as? Bool,
                row.value(forKey: "unread") as? Bool,
                row.value(forKey: "mailboxIndexVersion") as? Int64
            )
        }
        #expect(state.0 == true)
        #expect(state.1 == false)
        #expect(state.2 == 0)

        // The blocked wrapper protects this controller lifetime only. A new
        // launch gets a fresh cutoff and retries the same cursor against Gmail.
        let reopened = try MailPersistenceController(storeURL: url)
        let nextLifetimeBatch = try reopened.legacyInboxProjectionRepairBatch()
        #expect(!nextLifetimeBatch.isComplete)
        #expect(nextLifetimeBatch.candidates.map(\.threadID) == ["changed-during-fetch"])
    }

    @Test func sendDispatchReservationIsAccountScopedAndNilDraftHasNoReservation() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let draftID = "shared-draft"

        try controller.reserveSendDispatch(
            accountID: "account-a",
            draftID: draftID,
            intentKey: MailPersistenceController.sentReconciliationMetaKeyPrefix + "<a@example.test>",
            intentValue: #"{"draftID":"shared-draft","rfcMessageID":"<a@example.test>","status":"dispatching"}"#
        )
        try controller.reserveSendDispatch(
            accountID: "account-b",
            draftID: draftID,
            intentKey: MailPersistenceController.sentReconciliationMetaKeyPrefix + "<b@example.test>",
            intentValue: #"{"draftID":"shared-draft","rfcMessageID":"<b@example.test>","status":"dispatching"}"#
        )
        try controller.reserveSendDispatch(
            accountID: "account-a",
            draftID: nil,
            intentKey: MailPersistenceController.sentReconciliationMetaKeyPrefix + "<nil@example.test>",
            intentValue: #"{"rfcMessageID":"<nil@example.test>","status":"dispatching"}"#
        )

        let accountAReservations = try controller.metaValues(
            accountID: "account-a",
            keyPrefix: MailPersistenceController.sentDraftReservationMetaKeyPrefix
        )
        let accountBReservations = try controller.metaValues(
            accountID: "account-b",
            keyPrefix: MailPersistenceController.sentDraftReservationMetaKeyPrefix
        )
        #expect(accountAReservations.count == 1)
        #expect(accountBReservations.count == 1)
        #expect(accountAReservations[0].value.hasPrefix(MailPersistenceController.sentReconciliationMetaKeyPrefix))
        #expect(try controller.metaValues(
            accountID: "account-a",
            keyPrefix: MailPersistenceController.sentReconciliationMetaKeyPrefix
        ).count == 2)
    }

    @Test func sendDispatchClearRemovesMatchingIntentAndReservationTogether() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let accountID = "account-clear"
        let draftID = "draft-clear"
        let intentKey = MailPersistenceController.sentReconciliationMetaKeyPrefix + "<clear@example.test>"
        try controller.reserveSendDispatch(
            accountID: accountID,
            draftID: draftID,
            intentKey: intentKey,
            intentValue: #"{"draftID":"draft-clear","rfcMessageID":"<clear@example.test>","status":"dispatching"}"#
        )

        try controller.clearSendDispatch(
            accountID: accountID,
            draftID: draftID,
            intentKey: intentKey
        )

        #expect(try controller.metaValues(
            accountID: accountID,
            keyPrefix: MailPersistenceController.sentReconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try controller.metaValues(
            accountID: accountID,
            keyPrefix: MailPersistenceController.sentDraftReservationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func mismatchedSendDispatchClearFailsClosedWithoutDeletingEitherRecord() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let accountID = "account-mismatch"
        let draftID = "draft-mismatch"
        let reservedIntentKey = MailPersistenceController.sentReconciliationMetaKeyPrefix + "<reserved@example.test>"
        let otherIntentKey = MailPersistenceController.sentReconciliationMetaKeyPrefix + "<other@example.test>"
        try controller.reserveSendDispatch(
            accountID: accountID,
            draftID: draftID,
            intentKey: reservedIntentKey,
            intentValue: #"{"draftID":"draft-mismatch","rfcMessageID":"<reserved@example.test>","status":"dispatching"}"#
        )
        try controller.reserveSendDispatch(
            accountID: accountID,
            draftID: nil,
            intentKey: otherIntentKey,
            intentValue: #"{"rfcMessageID":"<other@example.test>","status":"dispatching"}"#
        )

        #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try controller.clearSendDispatch(
                accountID: accountID,
                draftID: draftID,
                intentKey: otherIntentKey
            )
        }

        #expect(try controller.metaValues(
            accountID: accountID,
            keyPrefix: MailPersistenceController.sentReconciliationMetaKeyPrefix
        ).count == 2)
        #expect(try controller.metaValues(
            accountID: accountID,
            keyPrefix: MailPersistenceController.sentDraftReservationMetaKeyPrefix
        ).count == 1)
    }
}

private final class SaveTimeAttachmentCollisionInjector: @unchecked Sendable {
    private let controller: MailPersistenceController
    private let lock = NSLock()
    private var injected = false

    init(controller: MailPersistenceController) {
        self.controller = controller
    }

    func injectOnce() {
        lock.lock()
        guard !injected else {
            lock.unlock()
            return
        }
        injected = true
        lock.unlock()

        let context = controller.container.newBackgroundContext()
        context.mergePolicy = NSErrorMergePolicy
        context.performAndWait {
            let row = NSEntityDescription.insertNewObject(forEntityName: "Attachment", into: context)
            row.setValue("acct-1", forKey: "accountID")
            row.setValue("msg-1", forKey: "gmailMessageID")
            row.setValue("fresh-id", forKey: "attachmentID")
            row.setValue("competitor.bin", forKey: "filename")
            row.setValue("application/octet-stream", forKey: "mimeType")
            row.setValue(Int64(77), forKey: "sizeBytes")
            row.setValue("competitor@example.test", forKey: "contentID")
            row.setValue("/competitor/path", forKey: "downloadedPath")
            row.setValue(false, forKey: "inline")
            try! context.save()
        }
    }
}

private func makeAttachmentRepairPersistence(includeCollision: Bool = false) throws -> MailPersistenceController {
    let controller = try MailPersistenceController(inMemory: true)
    for account in [
        Account(id: "acct-1", email: "one@example.test", displayName: nil, avatarColor: "#505058"),
        Account(id: "acct-2", email: "two@example.test", displayName: nil, avatarColor: "#505058"),
    ] {
        try controller.upsertAccount(account, makeActive: account.id == "acct-1")
    }
    try controller.upsertSyncedThread(attachmentRepairSnapshot(accountID: "acct-1", messageID: "msg-1", attachmentID: "stale-id", includeCollision: includeCollision))
    try controller.upsertSyncedThread(attachmentRepairSnapshot(accountID: "acct-1", messageID: "msg-2", attachmentID: "stale-id"))
    try controller.upsertSyncedThread(attachmentRepairSnapshot(accountID: "acct-2", messageID: "msg-1", attachmentID: "stale-id"))

    let context = controller.container.viewContext
    try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
        request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@", "acct-1", "msg-1", "stale-id")
        let row = try #require(context.fetch(request).first)
        row.setValue("/safe/existing", forKey: "downloadedPath")
        try context.save()
    }
    return controller
}

private func attachmentRepairSnapshot(
    accountID: String,
    messageID: String,
    attachmentID: String,
    includeCollision: Bool = false
) -> MailSyncThreadSnapshot {
    let attachments = [
        MailSyncAttachmentSnapshot(
            gmailMessageID: messageID,
            attachmentID: attachmentID,
            filename: " Report.PDF ",
            mimeType: "Application/PDF",
            sizeBytes: 1_337,
            contentID: " CID:%3CFoo%40Bar%3E ",
            inline: true
        ),
    ] + (includeCollision ? [
        MailSyncAttachmentSnapshot(
            gmailMessageID: messageID,
            attachmentID: "owned-id",
            filename: "other.pdf",
            mimeType: "application/pdf",
            sizeBytes: 42,
            contentID: nil,
            inline: false
        ),
    ] : [])
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: "thread-\(accountID)-\(messageID)",
        historyID: "1",
        subject: "Attachment repair",
        snippet: "Attachment",
        labels: ["INBOX"],
        categories: [],
        unread: false,
        starred: false,
        archived: false,
        lastMessageAt: Date(timeIntervalSince1970: 1),
        messages: [MailSyncMessageSnapshot(
            gmailMessageID: messageID,
            threadID: "thread-\(accountID)-\(messageID)",
            rfcMessageID: nil,
            inReplyTo: nil,
            references: [],
            senderName: nil,
            senderEmail: "sender@example.test",
            recipients: [],
            date: Date(timeIntervalSince1970: 1),
            subject: "Attachment repair",
            bodyPreview: "Attachment",
            bodyHTML: "",
            bodyText: nil,
            sanitizedHTML: "",
            labels: ["INBOX"]
        )],
        attachments: attachments
    )
}
