// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Follow Up Reminder Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Follow-up reminders")
struct FollowUpReminderTests {
    @Test func reminderPersistsAcrossRelaunchAndRemainsAccountScopedAndIdempotent() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-follow-up-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let reminder = FollowUpReminder(
            accountID: "account-a",
            threadID: "thread-1",
            createdAt: Date(timeIntervalSince1970: 100),
            dueAt: Date(timeIntervalSince1970: 200),
            senderIdentity: "me@example.com"
        )

        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertFollowUpReminder(reminder)
            try persistence.upsertFollowUpReminder(reminder)
            #expect(try persistence.dueFollowUpReminders(
                accountID: "account-a",
                now: Date(timeIntervalSince1970: 201),
                limit: 10
            ) == [reminder])
            #expect(try persistence.followUpReminder(accountID: "account-b", threadID: "thread-1") == nil)
        }

        let relaunched = try MailPersistenceController(storeURL: storeURL)
        #expect(try relaunched.followUpReminder(accountID: "account-a", threadID: "thread-1") == reminder)
    }

    @Test func cancellationRemovesOnlyTheExactAccountsReminder() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let reminderA = reminder(accountID: "account-a")
        let reminderB = reminder(accountID: "account-b")
        try persistence.upsertFollowUpReminder(reminderA)
        try persistence.upsertFollowUpReminder(reminderB)

        try persistence.removeFollowUpReminder(accountID: "account-a", threadID: "thread-1")

        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") == nil)
        #expect(try persistence.followUpReminder(accountID: "account-b", threadID: "thread-1") == reminderB)
    }

    @Test func newerInboundReplySuppressesButOwnSentMessagesDoNot() {
        let reminder = reminder(accountID: "account-a")
        let ownNewer = message(id: "own", sender: "ME@example.com", timestamp: 150)
        let inboundOlder = message(id: "old", sender: "friend@example.com", timestamp: 99)
        let inboundNewer = message(id: "reply", sender: "friend@example.com", timestamp: 151)

        #expect(!FollowUpReminderPolicy.hasNewerInboundReply(reminder, messages: [ownNewer, inboundOlder]))
        #expect(FollowUpReminderPolicy.hasNewerInboundReply(reminder, messages: [ownNewer, inboundNewer]))
    }

    @Test func dueResurfaceProjectsFollowUpImmediatelyAndCanRollBackExactly() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertSyncedThread(snapshot(labels: ["SENT"]))
        let reminder = reminder(accountID: "account-a")
        try persistence.upsertFollowUpReminder(reminder)

        let prepared = try persistence.prepareFollowUpResurface(
            reminder,
            messageIDs: try persistence.messageIDsForThread(accountID: "account-a", threadID: "thread-1"),
            requestID: UUID()
        )
        let rollback = try #require(prepared)
        let resurfaced = try #require(
            persistence.threadProjection(accountID: "account-a", mailbox: .inbox).first
        )
        #expect(resurfaced.isFollowUp)

        try persistence.rollbackFollowUpResurface(rollback)
        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .inbox).isEmpty)
        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") == reminder)
    }

    @Test func stableOperationSchedulesIdempotentlyAndCancelsThroughExactThreadScope() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(id: "account-a", email: "me@example.com", displayName: "Me", avatarColor: "gray"),
            makeActive: true
        )
        try persistence.upsertSyncedThread(snapshot(labels: ["SENT"]))
        let engine = NativeZenMailEngine(persistence: persistence)
        let executor = MailOperationExecutor(
            engine: engine,
            persistence: persistence,
            approvalStore: RequestScopedMailOperationApprovalStore(),
            auditHasher: HMACMailOperationAuditHasher(keyData: Data(repeating: 7, count: 32))
        )
        let requestID = UUID()
        let context = MailOperationContext(
            accountID: "account-a",
            requestID: requestID,
            actor: .user,
            grantedScope: .thread(accountID: "account-a", threadID: "thread-1")
        )
        let dueAt = Int64(Date().timeIntervalSince1970) + 3_600
        let input = try JSONEncoder().encode(SetFollowUpReminderInput(
            schemaVersion: 1,
            threadID: "thread-1",
            dueAt: dueAt
        ))

        let first = await executor.execute(id: "setFollowUpReminder", input: input, context: context)
        let persisted = try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1")
        let reminder = try #require(persisted)
        let replay = await executor.execute(id: "setFollowUpReminder", input: input, context: context)

        #expect(first == replay)
        #expect(reminder.dueAt == Date(timeIntervalSince1970: TimeInterval(dueAt)))
        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") == reminder)
        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .sent).first?.followUpDueAt == reminder.dueAt)

        let cancellation = try JSONEncoder().encode(SetFollowUpReminderInput(
            schemaVersion: 1,
            threadID: "thread-1",
            dueAt: nil
        ))
        _ = await executor.execute(
            id: "setFollowUpReminder",
            input: cancellation,
            context: MailOperationContext(
                accountID: "account-a",
                requestID: UUID(),
                actor: .user,
                grantedScope: .thread(accountID: "account-a", threadID: "thread-1")
            )
        )
        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") == nil)
        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .sent).first?.followUpDueAt == nil)
    }

    @Test func dueReminderReusesUnsnoozeQueueAndFinalizesTheFollowUpProjection() async throws {
        let persistence = try duePersistence()
        let account = try #require(persistence.accounts().first)
        let queue = RecordingFollowUpQueue()
        let engine = NativeZenMailEngine(persistence: persistence, actionQueue: queue)

        try await engine.processDueFollowUpReminders(
            account: account,
            now: Date(timeIntervalSince1970: 201)
        )

        #expect(await queue.kinds == [.unsnooze])
        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") == nil)
        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .inbox).first?.isFollowUp == true)
    }

    @Test func queueFailureRollsBackTheExactDueResurfaceAndKeepsTheReminder() async throws {
        let persistence = try duePersistence()
        let account = try #require(persistence.accounts().first)
        let queue = RecordingFollowUpQueue(shouldFail: true)
        let engine = NativeZenMailEngine(persistence: persistence, actionQueue: queue)

        await #expect(throws: FollowUpQueueError.failed) {
            try await engine.processDueFollowUpReminders(
                account: account,
                now: Date(timeIntervalSince1970: 201)
            )
        }

        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .inbox).isEmpty)
        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") != nil)
    }

    @Test func dueSweepSuppressesAThreadWithANewerInboundReplyWithoutQueueing() async throws {
        let persistence = try duePersistence(inboundReply: true)
        let account = try #require(persistence.accounts().first)
        let queue = RecordingFollowUpQueue()
        let engine = NativeZenMailEngine(persistence: persistence, actionQueue: queue)

        try await engine.processDueFollowUpReminders(
            account: account,
            now: Date(timeIntervalSince1970: 201)
        )

        #expect(await queue.kinds.isEmpty)
        #expect(try persistence.followUpReminder(accountID: "account-a", threadID: "thread-1") == nil)
        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .inbox).isEmpty)
    }

    @MainActor @Test func storeSchedulesOptimisticallyAndRollsBackOnlyTheFailedTransition() async throws {
        let operations = RecordingFollowUpOperations(shouldFail: true)
        let store = MailStore(
            engine: PreviewZenMailEngine(),
            operations: operations,
            visibleAccountID: "account-a"
        )
        store.threads = [MailThread(
            id: "thread-1",
            sender: "Me",
            senderEmail: "me@example.com",
            subject: "Subject",
            snippet: "Body",
            dateLabel: "Now",
            categories: [],
            avatarText: "M",
            isUnread: false,
            bodyPreview: "Body",
            bodyHTML: "<p>Body</p>"
        )]
        let dueAt: Int64 = 2_000_000_000

        let operation = store.setFollowUpReminder(threadID: "thread-1", dueAt: dueAt)
        #expect(store.threads[0].followUpDueAt == Date(timeIntervalSince1970: TimeInterval(dueAt)))
        switch await operation.value {
        case .executorFailure: break
        default: Issue.record("Expected the executor failure to reach the store")
        }
        #expect(store.threads[0].followUpDueAt == nil)

        let captured = try #require(await operations.input)
        #expect(captured == SetFollowUpReminderInput(
            schemaVersion: 1,
            threadID: "thread-1",
            dueAt: dueAt
        ))
        #expect(await operations.context?.grantedScope == .thread(
            accountID: "account-a",
            threadID: "thread-1"
        ))
    }

    @MainActor @Test func twoFailedFollowUpTransitionsReturnToTheirSharedBaseline() async throws {
        let operations = BlockingFollowUpFailureOperations()
        let store = MailStore(
            engine: PreviewZenMailEngine(),
            operations: operations,
            visibleAccountID: "account-a"
        )
        store.threads = [MailThread(
            id: "thread-1",
            sender: "Me",
            senderEmail: "me@example.com",
            subject: "Subject",
            snippet: "Body",
            dateLabel: "Now",
            categories: [],
            avatarText: "M",
            isUnread: false,
            bodyPreview: "Body",
            bodyHTML: "<p>Body</p>"
        )]

        let first = store.setFollowUpReminder(threadID: "thread-1", dueAt: 2_000_000_000)
        let second = store.setFollowUpReminder(threadID: "thread-1", dueAt: nil)
        try await operations.waitForCalls(1)
        await operations.releaseAll()
        _ = await first.value
        try await operations.waitForCalls(2)
        await operations.releaseAll()
        _ = await second.value

        #expect(store.threads[0].followUpDueAt == nil)
        #expect(!store.threads[0].isFollowUp)
    }

    @Test func readingPaneReusesTheSnoozePickerAndShowsOnlyResurfacedFollowUps() throws {
        let reading = try source("Views/ReadingPaneView.swift")
        let content = try source("Views/ContentView.swift")
        #expect(reading.contains("thread.isFollowUp"))
        #expect(reading.contains("FollowUpChip"))
        #expect(reading.contains("ui.showFollowUpPicker = true"))
        #expect(content.contains("if ui.showFollowUpPicker"))
        #expect(content.contains("store.setFollowUpReminder"))
        #expect(content.contains("SnoozePickerView("))
    }

    @Test func inboxPruningPreservesAQueuedFollowUpProjection() throws {
        let persistence = try duePersistence()
        let reminder = try #require(
            persistence.dueFollowUpReminders(
                accountID: "account-a",
                now: Date(timeIntervalSince1970: 201),
                limit: 1
            ).first
        )
        _ = try persistence.prepareFollowUpResurface(
            reminder,
            messageIDs: try persistence.messageIDsForThread(accountID: "account-a", threadID: "thread-1"),
            requestID: UUID()
        )
        try persistence.removeFollowUpReminder(
            accountID: "account-a",
            threadID: "thread-1",
            clearResurfacedFlag: false
        )

        try persistence.pruneInboxThreads(accountID: "account-a", keepingThreadIDs: [])

        #expect(try persistence.threadProjection(accountID: "account-a", mailbox: .inbox).first?.isFollowUp == true)
    }

    private func reminder(accountID: String) -> FollowUpReminder {
        FollowUpReminder(
            accountID: accountID,
            threadID: "thread-1",
            createdAt: Date(timeIntervalSince1970: 100),
            dueAt: Date(timeIntervalSince1970: 200),
            senderIdentity: "me@example.com"
        )
    }

    private func message(id: String, sender: String, timestamp: Int64) -> MailMessage {
        MailMessage(
            id: id,
            threadID: "thread-1",
            senderName: nil,
            senderEmail: sender,
            subject: "Subject",
            timestamp: timestamp,
            bodyHTML: "<p>Body</p>",
            bodyText: "Body",
            recipients: []
        )
    }

    private func snapshot(labels: [String], inboundReply: Bool = false) -> MailSyncThreadSnapshot {
        let message = MailSyncMessageSnapshot(
            gmailMessageID: "message-1",
            threadID: "thread-1",
            rfcMessageID: "<message-1@example.test>",
            inReplyTo: nil,
            references: [],
            senderName: "Me",
            senderEmail: "me@example.com",
            recipients: [],
            date: Date(timeIntervalSince1970: 90),
            subject: "Subject",
            bodyPreview: "Body",
            bodyHTML: "<p>Body</p>",
            bodyText: "Body",
            sanitizedHTML: "<p>Body</p>",
            labels: labels
        )
        let messages = inboundReply
            ? [message, MailSyncMessageSnapshot(
                gmailMessageID: "message-2",
                threadID: "thread-1",
                rfcMessageID: "<message-2@example.test>",
                inReplyTo: "<message-1@example.test>",
                references: ["<message-1@example.test>"],
                senderName: "Friend",
                senderEmail: "friend@example.com",
                recipients: [],
                date: Date(timeIntervalSince1970: 150),
                subject: "Re: Subject",
                bodyPreview: "Reply",
                bodyHTML: "<p>Reply</p>",
                bodyText: "Reply",
                sanitizedHTML: "<p>Reply</p>",
                labels: labels
            )]
            : [message]
        return MailSyncThreadSnapshot(
            accountID: "account-a",
            threadID: "thread-1",
            historyID: "1",
            subject: "Subject",
            snippet: "Body",
            labels: labels,
            categories: [],
            unread: false,
            starred: false,
            archived: !labels.contains("INBOX"),
            lastMessageAt: messages.last?.date ?? message.date,
            messages: messages,
            attachments: []
        )
    }

    private func duePersistence(inboundReply: Bool = false) throws -> MailPersistenceController {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(id: "account-a", email: "me@example.com", displayName: "Me", avatarColor: "gray"),
            makeActive: true
        )
        try persistence.upsertSyncedThread(snapshot(labels: ["SENT"], inboundReply: inboundReply))
        try persistence.upsertFollowUpReminder(reminder(accountID: "account-a"))
        return persistence
    }

    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/ZenMailNative/\(relativePath)")
            .standardizedFileURL
        return try String(contentsOf: url, encoding: .utf8)
    }
}

private enum FollowUpQueueError: Error {
    case failed
}

private actor RecordingFollowUpQueue: NativeMailboxActionQueue {
    private(set) var kinds: [NativeActionKind] = []
    let shouldFail: Bool

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        throw FollowUpQueueError.failed
    }

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail? {
        throw FollowUpQueueError.failed
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws {
        kinds.append(kind)
        if shouldFail { throw FollowUpQueueError.failed }
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        kinds.append(kind)
        if shouldFail { throw FollowUpQueueError.failed }
        return NativeQueuedActionReceipt(actionID: "follow-up", status: .pending, inserted: true, dedupeReason: .new)
    }

    func drainReadyActions(account: Account) async {}
}

private actor RecordingFollowUpOperations: MailOperationUIOperating {
    private(set) var input: SetFollowUpReminderInput?
    private(set) var context: MailOperationContext?
    let shouldFail: Bool

    init(shouldFail: Bool) {
        self.shouldFail = shouldFail
    }

    func execute(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        self.input = try? JSONDecoder().decode(SetFollowUpReminderInput.self, from: input)
        self.context = context
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: shouldFail
                ? .failure(.init(code: .executionFailed, reason: "testFailure", field: nil))
                : .success(
                    outputSchema: .init(name: "setFollowUpReminder.output", version: 1),
                    output: .mailboxMutation(disposition: .accepted)
                )
        )
    }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        fatalError("unused")
    }
}

private actor BlockingFollowUpFailureOperations: MailOperationUIOperating {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var callCount = 0

    func execute(
        id: String,
        input: Data,
        context: MailOperationContext
    ) async -> MailOperationEnvelope {
        callCount += 1
        await withCheckedContinuation { continuations.append($0) }
        return MailOperationEnvelope(
            operationID: id,
            requestID: context.requestID,
            outcome: .failure(.init(code: .executionFailed, reason: "testFailure", field: nil))
        )
    }

    func executeDirectUserDelete(
        draftID: String,
        accountID: String,
        requestID: UUID
    ) async -> MailOperationEnvelope {
        fatalError("unused")
    }

    func waitForCalls(_ expected: Int) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while callCount < expected, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard callCount >= expected else {
            throw FollowUpDispatchWaitError.timedOut(expected: expected, observed: callCount)
        }
    }

    func releaseAll() {
        let waiting = continuations
        continuations.removeAll()
        waiting.forEach { $0.resume() }
    }
}

private enum FollowUpDispatchWaitError: Error {
    case timedOut(expected: Int, observed: Int)
}
