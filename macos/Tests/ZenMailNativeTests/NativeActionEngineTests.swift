// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Action Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeActionEngineTests {
    @Test func scheduledSendUsesExplicitAccountAndCanBeCancelledBeforeDispatch() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(
            id: "send-account",
            email: "sender@example.com",
            displayName: nil,
            avatarColor: "gray"
        )
        try persistence.upsertAccount(account, makeActive: true)
        let queue = RecordingScheduledSendQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("scheduled-send"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )
        let email = OutgoingEmail(
            to: ["recipient@example.com"],
            subject: "Review",
            bodyHTML: "<p>Ready</p>",
            draftID: "draft-1"
        )
        let executeAfter = Date(timeIntervalSince1970: 2_000_000_010)
        let requestID = UUID()

        let receipt = try await engine.scheduleSend(
            email,
            executeAfter: executeAfter,
            accountID: account.id,
            requestID: requestID
        )

        #expect(receipt == PendingSendReceipt(actionID: "scheduled-action", executeAfter: executeAfter))
        #expect(await queue.enqueuedEmail == email)
        #expect(await queue.enqueuedAccount == account)
        #expect(await queue.enqueuedExecuteAfter == executeAfter)
        #expect(await queue.enqueuedRequestID == requestID)
        #expect(try await engine.cancelScheduledSend(actionID: receipt.actionID, accountID: account.id) == email)
        #expect(await queue.cancelledAccountID == account.id)
        #expect(await queue.cancelledActionID == receipt.actionID)
    }

    @Test(arguments: ExplicitMailboxAction.allCases)
    func correlatedQueueStatusMapsTruthfully(variant: ExplicitMailboxAction) async throws {
        for status in [ActionStatus.pending, .running, .retrying, .completed, .failedPermanent, .cancelled] {
            let persistence = try MailPersistenceController(inMemory: true)
            let account = Account(id: "status", email: "status@example.com", displayName: nil, avatarColor: "gray")
            try persistence.upsertAccount(account, makeActive: true)
            let labels = variant == .markRead ? ["INBOX", "UNREAD"] : ["INBOX"]
            try persistence.upsertSyncedThread(
                makeSyncSnapshot(accountID: account.id, threadID: "thread", messageID: "message", labels: labels)
            )
            let queue = RecordingActionQueue(status: status)
            let engine = makeExplicitEngine(persistence: persistence, queue: queue, tag: "queue-status")

            switch status {
            case .pending, .running, .retrying:
                #expect(
                    try await variant.run(engine: engine, threadID: "thread", accountID: account.id, requestID: UUID())
                        == .accepted
                )
            case .completed:
                #expect(
                    try await variant.run(engine: engine, threadID: "thread", accountID: account.id, requestID: UUID())
                        == .completed
                )
            case .failedPermanent, .cancelled:
                await #expect(throws: ZenMailExplicitOperationError.previousActionFailed) {
                    _ = try await variant.run(
                        engine: engine,
                        threadID: "thread",
                        accountID: account.id,
                        requestID: UUID()
                    )
                }
            }
        }
    }
    @Test(arguments: ExplicitMailboxAction.allCases)
    func everyExplicitMailboxActionIsBoundedAndCorrelated(variant: ExplicitMailboxAction) async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let queue = RecordingActionQueue()
        let engine = makeExplicitEngine(persistence: persistence, queue: queue, tag: "all-actions")
        await #expect(throws: ZenMailExplicitOperationError.accountNotFound) {
            _ = try await variant.run(engine: engine, threadID: "thread", accountID: "missing", requestID: UUID())
        }
        let account = Account(id: "account", email: "account@example.com", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: account.id, threadID: "empty", messageID: "unused", labels: ["INBOX"], messageCount: 0))
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: account.id, threadID: "large", messageID: "large", labels: ["INBOX"], messageCount: 1_001))
        await #expect(throws: ZenMailExplicitOperationError.resourceNotFound) {
            _ = try await variant.run(engine: engine, threadID: "absent", accountID: account.id, requestID: UUID())
        }
        await #expect(throws: ZenMailExplicitOperationError.threadHasNoMessages) {
            _ = try await variant.run(engine: engine, threadID: "empty", accountID: account.id, requestID: UUID())
        }
        await #expect(throws: ZenMailExplicitOperationError.tooManyThreadMessages) {
            _ = try await variant.run(engine: engine, threadID: "large", accountID: account.id, requestID: UUID())
        }
        let labels = variant == .markRead ? ["INBOX", "UNREAD"] : ["INBOX"]
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: account.id, threadID: "thread", messageID: "message", labels: labels))
        let requestID = UUID()
        #expect(try await variant.run(engine: engine, threadID: "thread", accountID: account.id, requestID: requestID) == .accepted)
        let entry = try #require(await queue.entries.first)
        #expect(entry.kind == variant.kind)
        #expect(entry.account.id == account.id)
        #expect(entry.payload.messageIDs == ["message"])
        #expect(entry.requestID == requestID)
    }

    @Test func concurrentExplicitAccountsIgnoreWrongActiveAccountAndPreserveCorrelation() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "account-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "account-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: accountA.id, threadID: "same", messageID: "a-message", labels: ["INBOX"]))
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: accountB.id, threadID: "same", messageID: "b-message", labels: ["INBOX"]))
        let queue = RecordingActionQueue()
        let engine = makeExplicitEngine(persistence: persistence, queue: queue, tag: "concurrent")
        async let messagesA = engine.messages(threadID: "same", limit: 1, accountID: accountA.id)
        async let messagesB = engine.messages(threadID: "same", limit: 1, accountID: accountB.id)
        #expect(try await messagesA.map(\.id) == ["a-message"])
        #expect(try await messagesB.map(\.id) == ["b-message"])
        let requestA = UUID()
        let requestB = UUID()
        async let archiveA = engine.archive(threadID: "same", accountID: accountA.id, requestID: requestA)
        async let archiveB = engine.archive(threadID: "same", accountID: accountB.id, requestID: requestB)
        #expect(try await archiveA == .accepted)
        #expect(try await archiveB == .accepted)
        let entries = await queue.entries.sorted { $0.account.id < $1.account.id }
        #expect(entries.map(\.requestID) == [requestA, requestB])
        #expect(entries.map(\.payload.messageIDs) == [["a-message"], ["b-message"]])
        #expect(try persistence.activeAccountID() == accountA.id)
    }

    @Test func explicitReadsAndDraftLookupAreAccountScopedWhileAmbientBehaviorIsPreserved() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "read-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "read-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: accountA.id, threadID: "a-thread", messageID: "a-message", labels: ["INBOX"]))
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: accountB.id, threadID: "thread", messageID: "message", labels: ["INBOX"], messageCount: 51))
        _ = try persistence.upsertDraft(accountID: accountA.id, request: makeExplicitDraft(id: "same", subject: "A"), syncState: .dirty)
        _ = try persistence.upsertDraft(accountID: accountB.id, request: makeExplicitDraft(id: "same", subject: "B"), syncState: .dirty)
        let engine = makeExplicitEngine(persistence: persistence, queue: RecordingActionQueue(), tag: "reads")
        #expect(try await engine.thread(id: "thread", accountID: accountB.id)?.id == "thread")
        #expect(try await engine.thread(id: "thread", accountID: accountA.id) == nil)
        #expect(try await engine.messages(threadID: "thread", limit: 50, accountID: accountB.id).count == 50)
        #expect(try await engine.searchThreads(query: "Chart", pageToken: nil).threads.map(\.id) == ["a-thread"])
        #expect(try await engine.searchThreads(query: "Chart", pageToken: nil, limit: 1, accountID: accountB.id).threads.map(\.id) == ["thread"])
        #expect(try await engine.draft(id: "same")?.subject == "A")
        #expect(try await engine.draft(id: "same", accountID: accountB.id)?.subject == "B")
        #expect(try await engine.searchThreads(
            query: "x", pageToken: "next", limit: 1, accountID: accountB.id
        ) == SearchPage(threads: [], nextPageToken: nil))
        await #expect(throws: ZenMailExplicitOperationError.accountNotFound) {
            _ = try await engine.thread(id: "thread", accountID: "missing")
        }
        #expect(try persistence.activeAccountID() == accountA.id)
    }

    @Test func ambientMessagesRemainUnboundedWhileExplicitMessagesApplyLimit() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "limit", email: "limit@example.com", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: account.id, threadID: "thread", messageID: "message", labels: ["INBOX"], messageCount: 51))
        let engine = makeExplicitEngine(persistence: persistence, queue: RecordingActionQueue(), tag: "limit")
        #expect(try await engine.messages(threadID: "thread").count == 51)
        #expect(try await engine.messages(threadID: "thread", limit: 50, accountID: account.id).count == 50)
    }

    @Test func explicitMessagesRejectMissingThreadBeforeReturningAnEmptyArray() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "missing-thread", email: "missing@example.com", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(account, makeActive: true)
        let engine = makeExplicitEngine(persistence: persistence, queue: RecordingActionQueue(), tag: "missing-thread")

        await #expect(throws: ZenMailExplicitOperationError.resourceNotFound) {
            _ = try await engine.messages(threadID: "absent", limit: 50, accountID: account.id)
        }
    }

    @Test func everyExplicitReadRejectsMissingAccountDirectly() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let engine = makeExplicitEngine(persistence: persistence, queue: RecordingActionQueue(), tag: "missing-account")

        await #expect(throws: ZenMailExplicitOperationError.accountNotFound) {
            _ = try await engine.messages(threadID: "thread", limit: 50, accountID: "missing")
        }
        await #expect(throws: ZenMailExplicitOperationError.accountNotFound) {
            _ = try await engine.searchThreads(query: "query", pageToken: nil, limit: 1, accountID: "missing")
        }
        await #expect(throws: ZenMailExplicitOperationError.accountNotFound) {
            _ = try await engine.draft(id: "draft", accountID: "missing")
        }
    }

    @Test func alreadyDesiredArchiveReportsLatestAccountScopedActionTruthfully() async throws {
        for status in [nil, .pending, .retrying, .completed, .failedPermanent, .cancelled] as [ActionStatus?] {
            let persistence = try MailPersistenceController(inMemory: true)
            let account = Account(id: "truth", email: "truth@example.com", displayName: nil, avatarColor: "gray")
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(makeSyncSnapshot(accountID: account.id, threadID: "thread", messageID: "message", labels: []))
            if status == nil {
                let collidingAccount = Account(id: "other", email: "other@example.com", displayName: nil, avatarColor: "gray")
                try persistence.upsertAccount(collidingAccount, makeActive: false)
                _ = try persistence.enqueueAction(
                    accountID: collidingAccount.id,
                    kind: .archive,
                    targetID: "thread",
                    dedupeKey: "archive:thread",
                    payload: .init(threadID: "thread", messageIDs: ["other-message"], until: nil)
                )
            }
            if let status {
                _ = try persistence.enqueueAction(accountID: account.id, kind: .archive, targetID: "thread", dedupeKey: "archive:thread", payload: .init(threadID: "thread", messageIDs: ["message"], until: nil))
                if status != .pending {
                    let action = try #require(persistence.claimReadyActions(now: Date(), limit: 1).first)
                    switch status {
                    case .completed: try persistence.completeAction(action)
                    case .retrying: try persistence.retryAction(action, after: Date().addingTimeInterval(60), error: "retry")
                    case .failedPermanent: try persistence.failAction(action, error: "failed")
                    case .cancelled: try setActionCancelled(action, in: persistence)
                    default: break
                    }
                }
            }
            let queue = RecordingActionQueue()
            let engine = makeExplicitEngine(persistence: persistence, queue: queue, tag: "truth")
            switch status {
            case .pending, .retrying:
                #expect(try await engine.archive(threadID: "thread", accountID: account.id, requestID: UUID()) == .accepted)
            case .completed:
                #expect(try await engine.archive(threadID: "thread", accountID: account.id, requestID: UUID()) == .completed)
            case .failedPermanent, .cancelled:
                await #expect(throws: ZenMailExplicitOperationError.previousActionFailed) {
                    _ = try await engine.archive(threadID: "thread", accountID: account.id, requestID: UUID())
                }
            case nil:
                #expect(try await engine.archive(threadID: "thread", accountID: account.id, requestID: UUID()) == .alreadyInDesiredState)
            default: break
            }
            #expect(await queue.entries.isEmpty)
        }
    }

    @Test func nativeArchiveClearsLocalSnoozeStateImmediatelyAndQueuesAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX"]))
        try persistence.upsertSnoozedItem(
            accountID: testAccount.id,
            threadID: "thread-1",
            until: Date(timeIntervalSince1970: 1_800_000_600)
        )
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("archive-clears-snooze"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.archive(threadID: "thread-1")

        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .snoozed).isEmpty)
        #expect(try persistedSnoozedUntil(in: persistence, threadID: "thread-1") == nil)
        let entry = try #require(await queue.entries.first)
        #expect(entry.kind == .archive)
        #expect(entry.payload == .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil))
    }

    @Test func nativeArchiveRemovesThreadFromInboxImmediatelyAndQueuesAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX", "UNREAD"]))
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("archive"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.archive(threadID: "thread-1")

        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).isEmpty)
        let entry = try #require(await queue.entries.first)
        #expect(entry.kind == .archive)
        #expect(entry.targetID == "thread-1")
        #expect(entry.dedupeKey == "archive:thread-1")
        #expect(entry.payload == .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil))
        #expect(entry.account.id == testAccount.id)
    }

    @Test func nativeSnoozeMovesThreadToSnoozedImmediatelyAndQueuesAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX"]))
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("snooze"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.snooze(threadID: "thread-1", until: 1_800_000_600)

        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).isEmpty)
        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .snoozed).map(\.id) == ["thread-1"])
        let entry = try #require(await queue.entries.first)
        #expect(entry.kind == .snooze)
        #expect(entry.dedupeKey == "snooze:thread-1")
        #expect(entry.payload == .init(threadID: "thread-1", messageIDs: ["msg-1"], until: 1_800_000_600))
    }

    @Test func nativeMarkReadUpdatesUnreadStateImmediatelyAndQueuesAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX", "UNREAD"]))
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("mark-read"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.markRead(threadID: "thread-1")

        let thread = try #require(persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).first)
        #expect(thread.isUnread == false)
        let entry = try #require(await queue.entries.first)
        #expect(entry.kind == .markRead)
        #expect(entry.dedupeKey == "markRead:thread-1")
    }

    @Test func nativeMarkUnreadUpdatesUnreadStateImmediatelyAndQueuesAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX"]))
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("mark-unread"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.markUnread(threadID: "thread-1")

        let thread = try #require(persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).first)
        #expect(thread.isUnread == true)
        let entry = try #require(await queue.entries.first)
        #expect(entry.kind == .markUnread)
        #expect(entry.dedupeKey == "markUnread:thread-1")
    }

    @Test func nativeMailboxActionsTreatUnknownThreadAsNoOp() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("unknown-thread"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.archive(threadID: "missing-thread")
        try await engine.markRead(threadID: "missing-thread")
        try await engine.markUnread(threadID: "missing-thread")
        try await engine.snooze(threadID: "missing-thread", until: 1_800_000_600)

        #expect(await queue.entries.isEmpty)
    }

    @Test func unsnoozeExpiredWakesThreadRunsRemoteActionAndEmitsEvent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(makeSyncSnapshot(threadID: "thread-1", messageID: "msg-1", labels: ["INBOX"]))
        try persistence.upsertSnoozedItem(
            accountID: testAccount.id,
            threadID: "thread-1",
            until: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let service = RecordingActionEngineGmailServiceStub()
        // No explicit `actionQueue:` -- this exercises the real NativeActionQueue
        // end-to-end (remote batchModify + SnoozedItem removal), which the
        // idempotency assertion below depends on.
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("unsnooze-expired"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let events = RecordedEngineEvents()
        engine.observeEvents { event in events.record(event) }

        let now = Date(timeIntervalSince1970: 1_800_000_600)
        try await engine.unsnoozeExpired(account: testAccount, now: now)

        // (a) thread re-enters the inbox projection (snoozedUntil cleared).
        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).map(\.id) == ["thread-1"])
        // (b) a .unsnooze action ran against the fake Gmail action service.
        let call = try #require(await service.calls.first)
        #expect(call.addLabelIDs == ["INBOX"])
        #expect(call.removeLabelIDs.isEmpty)
        #expect(await service.calls.count == 1)
        // (c) an .emailUnsnoozed event was emitted.
        #expect(events.events == [
            EngineEvent(kind: .emailUnsnoozed, accountID: testAccount.id, threadID: "thread-1", newCount: nil),
        ])
        // (d) the SnoozedItem row was removed.
        #expect(try persistedSnoozedUntil(in: persistence, threadID: "thread-1") == nil)

        // Idempotency: the expired-scan naturally finds nothing the second
        // time (the SnoozedItem row is already gone), so no second remote
        // mutation is enqueued.
        try await engine.unsnoozeExpired(account: testAccount, now: now)
        #expect(await service.calls.count == 1)
    }

    @Test func unsnoozeExpiredReapsOnlyOldExpiredRowsWithoutMailArtifacts() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let now = Date()
        let expired = now.addingTimeInterval(-60)
        for threadID in ["old-orphan", "recent-orphan", "existing-thread"] {
            try persistence.upsertSnoozedItem(
                accountID: testAccount.id,
                threadID: threadID,
                until: expired
            )
        }
        try seedSnoozeReapingFixtures(in: persistence, now: now)
        let queue = RecordingActionQueue()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeActionTestTokenStore("reap-orphaned-snoozes"),
            oauthClient: unusedActionOAuthClient(),
            gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
            actionQueue: queue
        )

        try await engine.unsnoozeExpired(account: testAccount, now: now)

        #expect(try persistedSnoozedUntil(in: persistence, threadID: "old-orphan") == nil)
        #expect(try persistedSnoozedUntil(in: persistence, threadID: "recent-orphan") == expired)
        #expect(try persistedSnoozedUntil(in: persistence, threadID: "existing-thread") == expired)
        #expect(await queue.entries.isEmpty)
    }
}

enum ExplicitMailboxAction: CaseIterable, Sendable {
    case archive, markRead, markUnread, snooze

    var kind: NativeActionKind {
        switch self {
        case .archive: .archive
        case .markRead: .markRead
        case .markUnread: .markUnread
        case .snooze: .snooze
        }
    }

    func run(engine: NativeZenMailEngine, threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        switch self {
        case .archive: try await engine.archive(threadID: threadID, accountID: accountID, requestID: requestID)
        case .markRead: try await engine.markRead(threadID: threadID, accountID: accountID, requestID: requestID)
        case .markUnread: try await engine.markUnread(threadID: threadID, accountID: accountID, requestID: requestID)
        case .snooze: try await engine.snooze(threadID: threadID, until: 2_000_000_000, accountID: accountID, requestID: requestID)
        }
    }
}

private actor RecordingActionQueue: NativeMailboxActionQueue {
    struct Entry: Equatable, Sendable {
        let kind: NativeActionKind
        let targetID: String
        let dedupeKey: String
        let payload: NativeUserActionPayload
        let account: Account
        let requestID: UUID
    }

    private(set) var entries: [Entry] = []
    private let status: ActionStatus

    init(status: ActionStatus = .pending) {
        self.status = status
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws {
        _ = try await enqueueAndRun(kind: kind, targetID: targetID, dedupeKey: dedupeKey, payload: payload, account: account, requestID: UUID())
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        entries.append(.init(
            kind: kind,
            targetID: targetID,
            dedupeKey: dedupeKey,
            payload: payload,
            account: account,
            requestID: requestID
        ))
        return NativeQueuedActionReceipt(
            actionID: "recorded-action",
            status: status,
            inserted: true,
            dedupeReason: .new
        )
    }
}

private actor RecordingScheduledSendQueue: NativeMailboxActionQueue {
    private(set) var enqueuedEmail: OutgoingEmail?
    private(set) var enqueuedAccount: Account?
    private(set) var enqueuedExecuteAfter: Date?
    private(set) var enqueuedRequestID: UUID?
    private(set) var cancelledAccountID: String?
    private(set) var cancelledActionID: String?

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws {}

    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        enqueuedEmail = email
        enqueuedAccount = account
        enqueuedExecuteAfter = executeAfter
        enqueuedRequestID = requestID
        return NativeQueuedActionReceipt(
            actionID: "scheduled-action",
            status: .pending,
            inserted: true,
            dedupeReason: .new
        )
    }

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail? {
        cancelledAccountID = accountID
        cancelledActionID = actionID
        return enqueuedEmail
    }
}

private struct NativeActionEngineGmailServiceStub: NativeGmailAccountService {
    let account: Account

    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": "person@local.test",
            "historyId": "12345",
        ])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "INBOX", "type": "system"],
            ]
        ])
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        if query != nil {
            let threadID = account.id == "read-a" ? "a-thread" : "thread"
            return try decodeActionEngineThreadPage(
                nextPageToken: pageToken == nil ? "next" : nil,
                threadIDs: pageToken == nil ? [threadID] : []
            )
        }
        return try decodeActionEngineThreadPage(nextPageToken: nil, threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        makeRawThread(
            id: id,
            historyID: "search-history-\(id)",
            messageID: "search-message-\(id)",
            labels: ["INBOX"],
            internalDate: "1718114400000",
            dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
        )
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeActionEngineHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil)
    }
}

/// Like `NativeActionEngineGmailServiceStub`, but also conforms to
/// `NativeGmailActionService` and records `batchModifyMessages` calls, so the
/// engine's default (real) `NativeActionQueue` construction resolves a usable
/// action-executing service instead of `UnavailableNativeGmailActionService`.
private actor RecordingActionEngineGmailServiceStub: NativeGmailAccountService, NativeGmailActionService {
    struct Call: Equatable, Sendable {
        let ids: [String]
        let addLabelIDs: [String]
        let removeLabelIDs: [String]
    }

    private(set) var calls: [Call] = []

    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": "person@local.test",
            "historyId": "12345",
        ])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "INBOX", "type": "system"],
            ]
        ])
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeActionEngineThreadPage(nextPageToken: nil, threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw CancellationError()
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeActionEngineHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil)
    }

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        calls.append(.init(ids: ids, addLabelIDs: addLabelIDs, removeLabelIDs: removeLabelIDs))
    }
}

private final class RecordedEngineEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [EngineEvent] = []

    func record(_ event: EngineEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    var events: [EngineEvent] {
        lock.lock()
        let events = storage
        lock.unlock()
        return events
    }
}

private func makeActionTestTokenStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "native-action-test-access-\(tag)-\(run)",
        refreshService: "native-action-test-refresh-\(tag)-\(run)"
    )
}

private func makeExplicitEngine(
    persistence: MailPersistenceController,
    queue: RecordingActionQueue,
    tag: String
) -> NativeZenMailEngine {
    NativeZenMailEngine(
        persistence: persistence,
        tokenStore: makeActionTestTokenStore(tag),
        oauthClient: unusedActionOAuthClient(),
        gmailServiceFactory: { NativeActionEngineGmailServiceStub(account: $0) },
        actionQueue: queue
    )
}

private func makeExplicitDraft(id: String, subject: String) -> DraftSaveRequest {
    DraftSaveRequest(
        draftID: id,
        mode: .compose,
        threadID: nil,
        replyToRFCMessageID: nil,
        to: ["person@example.com"],
        cc: [],
        bcc: [],
        subject: subject,
        bodyHTML: "<p>Body</p>"
    )
}

private func setActionCancelled(_ action: NativeUserAction, in persistence: MailPersistenceController) throws {
    let context = persistence.container.viewContext
    try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(format: "actionID == %@", action.actionID)
        request.fetchLimit = 1
        let object = try #require(context.fetch(request).first)
        object.setValue(ActionStatus.cancelled.rawValue, forKey: "status")
        try context.save()
    }
}

private func unusedActionOAuthClient() -> NativeOAuthClient {
    NativeOAuthClient(
        tokenStore: makeActionTestTokenStore("unused-oauth"),
        configuration: .init(clientID: "native-action-tests-client-id")
    ) { _ in
        throw CancellationError()
    }
}

private func decodeActionEngineThreadPage(nextPageToken: String?, threadIDs: [String]) throws -> GmailRawThreadPage {
    var json: [String: Any] = [
        "threads": threadIDs.map { ["id": $0] },
    ]
    if let nextPageToken {
        json["nextPageToken"] = nextPageToken
    }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawThreadPage.self, from: data)
}

private func decodeActionEngineHistoryPage(historyID: String, nextPageToken: String?) throws -> GmailRawHistoryPage {
    var json: [String: Any] = [
        "historyId": historyID,
        "history": [],
    ]
    if let nextPageToken {
        json["nextPageToken"] = nextPageToken
    }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawHistoryPage.self, from: data)
}

private func makeSyncSnapshot(
    accountID: String = testAccount.id,
    threadID: String,
    messageID: String,
    labels: [String],
    messageCount: Int = 1
) -> MailSyncThreadSnapshot {
    let timestamp = Date(timeIntervalSince1970: 1_718_114_400)
    return MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: threadID,
        historyID: "history-\(threadID)",
        subject: "Chart",
        snippet: "Inline chart",
        labels: labels,
        categories: ["Priority"],
        unread: labels.contains("UNREAD"),
        starred: labels.contains("STARRED"),
        archived: !labels.contains("INBOX") && !labels.contains("SENT") && !labels.contains("DRAFT"),
        lastMessageAt: timestamp,
        messages: (0..<messageCount).map { index in
            MailSyncMessageSnapshot(
                gmailMessageID: messageCount == 1 ? messageID : "\(messageID)-\(index)",
                threadID: threadID,
                rfcMessageID: "<\(messageID)@local.test>",
                inReplyTo: nil,
                references: [],
                senderName: "Ada Lovelace",
                senderEmail: "ada@local.test",
                recipients: [
                    MessageRecipient(name: "Grace Hopper", email: "grace@local.test", kind: "to")
                ],
                date: timestamp,
                subject: "Chart",
                bodyPreview: "Inline chart",
                bodyHTML: "<p>Inline chart</p>",
                bodyText: "Inline chart",
                sanitizedHTML: "<p>Inline chart</p>",
                labels: labels
            )
        },
        attachments: []
    )
}

private func persistedSnoozedUntil(in persistence: MailPersistenceController, threadID: String) throws -> Date? {
    let context = persistence.container.viewContext
    return try context.performAndWait {
        context.refreshAllObjects()
        let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
        request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", testAccount.id, threadID)
        request.fetchLimit = 1
        return try context.fetch(request).first?.value(forKey: "snoozedUntil") as? Date
    }
}

private func seedSnoozeReapingFixtures(
    in persistence: MailPersistenceController,
    now: Date
) throws {
    let context = persistence.newBackgroundContext()
    try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
        request.predicate = NSPredicate(format: "accountID == %@", testAccount.id)
        for item in try context.fetch(request) {
            let threadID = item.value(forKey: "threadID") as? String
            let age: TimeInterval = threadID == "recent-orphan" ? 24 * 60 * 60 : 8 * 24 * 60 * 60
            item.setValue(now.addingTimeInterval(-age), forKey: "createdAt")
        }

        let thread = NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
        thread.setValue(testAccount.id, forKey: "accountID")
        thread.setValue("existing-thread", forKey: "threadID")
        try context.save()
    }
}
