// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Store Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

private struct RegressionWaitTimeout: Error, CustomStringConvertible, Sendable {
    let description: String
}

/// Creates a deterministic newest-to-oldest mailbox large enough to exercise paging.
///
/// - Parameter count: Number of unique chronological rows to create.
/// - Returns: Rows with descending timestamps and stable zero-padded IDs.
private func makePagedMailboxThreads(count: Int) -> [MailThread] {
    (0..<count).map { index in
        MailThread(
            id: String(format: "paged-%04d", index),
            sender: "Sender \(index)",
            senderEmail: "sender-\(index)@example.com",
            subject: "Subject \(index)",
            snippet: "Snippet \(index)",
            dateLabel: "",
            categories: index.isMultiple(of: 2) ? ["Updates"] : [],
            avatarText: "S",
            isUnread: index.isMultiple(of: 3),
            isStarred: false,
            bodyPreview: "Snippet \(index)",
            bodyHTML: "",
            date: Date(timeIntervalSince1970: TimeInterval(count - index)),
            messageCount: 1,
            attachmentNames: [],
            labelIDs: ["INBOX"]
        )
    }
}

private final class CountingMailEngine: ZenMailEngine, @unchecked Sendable {
    nonisolated(unsafe) var calls: [Mailbox.ID: Int] = [:]
    var threadsByMailbox: [Mailbox.ID: [MailThread]]

    init(threadsByMailbox: [Mailbox.ID: [MailThread]]) {
        self.threadsByMailbox = threadsByMailbox
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        calls[mailbox.id, default: 0] += 1
        return threadsByMailbox[mailbox.id] ?? []
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private final class BatchedReadingPaneEngine: ZenMailEngine, @unchecked Sendable {
    let thread = makePagedMailboxThreads(count: 1)[0]
    nonisolated(unsafe) private(set) var readingPaneCalls = 0
    nonisolated(unsafe) private(set) var individualAttachmentCalls = 0

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [thread] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func readingPane(threadID: String) async throws -> ReadingPaneSnapshot {
        readingPaneCalls += 1
        let message = MailMessage(
            id: "message",
            threadID: threadID,
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Subject",
            timestamp: 1,
            bodyHTML: "<p>Body</p>",
            bodyText: "Body"
        )
        return ReadingPaneSnapshot(
            messages: [message],
            attachmentsByMessageID: [
                message.id: [MessageAttachment(
                    id: "attachment",
                    messageID: message.id,
                    filename: "report.pdf",
                    mimeType: "application/pdf",
                    sizeBytes: 42
                )],
            ]
        )
    }
    func attachments(messageID: String) async throws -> [MessageAttachment] {
        individualAttachmentCalls += 1
        return []
    }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private actor StaleLocalReadingPaneEngine: ZenMailEngine {
    let thread = makePagedMailboxThreads(count: 1)[0]
    private var localCalls = 0
    private var remoteCalls = 0

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [thread] }
    func messages(threadID: String) async throws -> [MailMessage] {
        [message(threadID: threadID, body: "current")]
    }
    func readingPane(threadID: String) async throws -> ReadingPaneSnapshot {
        remoteCalls += 1
        let current = message(threadID: threadID, body: "current")
        return ReadingPaneSnapshot(
            messages: [current],
            attachmentsByMessageID: [current.id: []]
        )
    }
    func locallyAvailableReadingPane(
        threadID: String
    ) async throws -> ReadingPaneSnapshot? {
        localCalls += 1
        let legacy = message(threadID: threadID, body: "legacy")
        return ReadingPaneSnapshot(
            messages: [legacy],
            attachmentsByMessageID: [legacy.id: []],
            requiresContentRefresh: true
        )
    }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func observedCallCounts() -> (local: Int, remote: Int) {
        (localCalls, remoteCalls)
    }

    private func message(threadID: String, body: String) -> MailMessage {
        MailMessage(
            id: "message",
            threadID: threadID,
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Subject",
            timestamp: 1,
            bodyHTML: "<p>\(body)</p>",
            bodyText: body
        )
    }
}

private actor GatedTrashMailEngine: ZenMailEngine {
    private let original: MailThread
    private let succeeds: Bool
    private var threadsByMailbox: [Mailbox.ID: [MailThread]]
    private var trashStarted = false
    private var trashContinuation: CheckedContinuation<Void, Never>?

    init(thread: MailThread, succeeds: Bool = true) {
        original = thread
        self.succeeds = succeeds
        threadsByMailbox = [
            Mailbox.inbox.id: [thread],
            Mailbox.allMail.id: [thread],
            Mailbox.trash.id: [],
        ]
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        threadsByMailbox[mailbox.id] ?? []
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func trash(
        threadID: String,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        trashStarted = true
        await withCheckedContinuation { trashContinuation = $0 }
        guard succeeds else { throw CancellationError() }
        var trashed = original
        var labels = Set(trashed.labelIDs)
        labels.remove("INBOX")
        labels.remove("SPAM")
        labels.insert("TRASH")
        trashed.labelIDs = labels.sorted()
        threadsByMailbox[Mailbox.inbox.id] = []
        threadsByMailbox[Mailbox.allMail.id] = []
        threadsByMailbox[Mailbox.trash.id] = [trashed]
        return .completed
    }

    func waitUntilTrashStarted() async throws {
        for _ in 0..<200 {
            if trashStarted { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(description: "Timed out waiting for trash operation")
    }

    func finishTrash() {
        trashContinuation?.resume()
        trashContinuation = nil
    }
}

private actor GatedSnoozeMailEngine: ZenMailEngine {
    private let original: MailThread
    private let succeeds: Bool
    private var threadsByMailbox: [Mailbox.ID: [MailThread]]
    private var snoozeStarted = false
    private var snoozeContinuation: CheckedContinuation<Void, Never>?

    init(thread: MailThread, succeeds: Bool = true) {
        original = thread
        self.succeeds = succeeds
        threadsByMailbox = [
            Mailbox.inbox.id: [thread],
            Mailbox.allMail.id: [thread],
            Mailbox.snoozed.id: [],
        ]
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        threadsByMailbox[mailbox.id] ?? []
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func snooze(threadID: String, until: Int64) async throws {
        snoozeStarted = true
        await withCheckedContinuation { snoozeContinuation = $0 }
        guard succeeds else { throw CancellationError() }
        threadsByMailbox[Mailbox.inbox.id] = []
        threadsByMailbox[Mailbox.allMail.id] = []
        threadsByMailbox[Mailbox.snoozed.id] = [original]
    }

    func waitUntilSnoozeStarted() async throws {
        for _ in 0..<200 {
            if snoozeStarted { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(description: "Timed out waiting for snooze operation")
    }

    func finishSnooze() {
        snoozeContinuation?.resume()
        snoozeContinuation = nil
    }
}

private final class ReloadingMailEngine: ZenMailEngine, @unchecked Sendable {
    private let callLock = NSLock()
    nonisolated(unsafe) var threadsByMailbox: [Mailbox.ID: [MailThread]]
    nonisolated(unsafe) var messagesByThread: [MailThread.ID: [MailMessage]]
    nonisolated(unsafe) var exactThreadsByID: [MailThread.ID: MailThread] = [:]
    nonisolated(unsafe) var exactThreadBatchCalls = 0
    nonisolated(unsafe) var mailboxCallCounts: [Mailbox.ID: Int] = [:]
    nonisolated(unsafe) var messageCallCounts: [MailThread.ID: Int] = [:]
    nonisolated(unsafe) var failingMessageThreadIDs: Set<MailThread.ID> = []

    init(
        threadsByMailbox: [Mailbox.ID: [MailThread]],
        messagesByThread: [MailThread.ID: [MailMessage]]
    ) {
        self.threadsByMailbox = threadsByMailbox
        self.messagesByThread = messagesByThread
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        callLock.withLock { mailboxCallCounts[mailbox.id, default: 0] += 1 }
        return threadsByMailbox[mailbox.id] ?? []
    }
    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        (threadsByMailbox[mailbox.id] ?? []).lazy.filter(\.isUnread).count
    }
    func thread(id: String, accountID: String) async throws -> MailThread? {
        exactThreadsByID[id]
    }
    func threads(ids: [String], accountID: String) async throws -> [MailThread] {
        callLock.withLock { exactThreadBatchCalls += 1 }
        return ids.compactMap { exactThreadsByID[$0] }
    }
    func messages(threadID: String) async throws -> [MailMessage] {
        callLock.withLock { messageCallCounts[threadID, default: 0] += 1 }
        if failingMessageThreadIDs.contains(threadID) { throw CancellationError() }
        return messagesByThread[threadID] ?? []
    }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private actor OutOfOrderMailEngine: ZenMailEngine {
    private var continuations: [Int: CheckedContinuation<[MailThread], Never>] = [:]
    private var callCount = 0

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        callCount += 1
        let call = callCount
        return await withCheckedContinuation { continuations[call] = $0 }
    }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func waitForCallCount(_ expected: Int) async throws {
        for _ in 0 ..< 200 {
            if callCount >= expected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(
            description: "Timed out waiting for \(expected) mailbox calls; observed \(callCount)"
        )
    }

    func resolve(call: Int, with threads: [MailThread]) {
        continuations.removeValue(forKey: call)?.resume(returning: threads)
    }
}

private actor OutOfOrderMessageEngine: ZenMailEngine {
    let thread: MailThread
    private var continuations: [Int: CheckedContinuation<[MailMessage], Never>] = [:]
    private var callCount = 0

    init(thread: MailThread) {
        self.thread = thread
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [thread] }
    func messages(threadID: String) async throws -> [MailMessage] {
        callCount += 1
        let call = callCount
        return await withCheckedContinuation { continuations[call] = $0 }
    }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func waitForCallCount(_ expected: Int) async throws {
        for _ in 0 ..< 200 {
            if callCount >= expected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(
            description: "Timed out waiting for \(expected) message calls; observed \(callCount)"
        )
    }

    func resolve(call: Int, with messages: [MailMessage]) {
        continuations.removeValue(forKey: call)?.resume(returning: messages)
    }

    func observedCallCount() -> Int {
        callCount
    }
}

private actor GatedMailboxPrefetchEngine: ZenMailEngine {
    private let allMailThreads = PreviewData.threads(for: .allMail)
    private var allMailContinuations: [CheckedContinuation<[MailThread], Never>] = []
    private var allMailCallCount = 0

    func start() async throws {}

    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        switch mailbox {
        case .inbox:
            return PreviewData.threads(for: .inbox)
        case .allMail:
            allMailCallCount += 1
            return await withCheckedContinuation {
                allMailContinuations.append($0)
            }
        default:
            return []
        }
    }

    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func waitForAllMailCall() async throws {
        for _ in 0 ..< 200 {
            if allMailCallCount > 0 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(description: "Timed out waiting for All Mail prefetch")
    }

    func observedAllMailCallCount() -> Int {
        allMailCallCount
    }

    func resolveAllMailCalls() {
        let continuations = allMailContinuations
        allMailContinuations.removeAll()
        continuations.forEach { $0.resume(returning: allMailThreads) }
    }
}

private actor DelayedNotificationEngine: ZenMailEngine {
    let threads: [MailThread]
    private var targetContinuation: CheckedContinuation<MailThread?, Never>?
    private var lookupStarted = false

    init(threads: [MailThread]) {
        self.threads = threads
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { threads }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func thread(id: String, accountID: String) async throws -> MailThread? {
        lookupStarted = true
        return await withCheckedContinuation { targetContinuation = $0 }
    }

    func waitForLookup() async throws {
        for _ in 0 ..< 200 {
            if lookupStarted { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(description: "Timed out waiting for notification lookup to start")
    }

    func resolveLookup(with thread: MailThread?) {
        targetContinuation?.resume(returning: thread)
        targetContinuation = nil
    }
}

private actor SlowLocalProjectionEngine: ZenMailEngine {
    private let delay: Duration
    private var messageCalls: [MailThread.ID: Int] = [:]

    init(delay: Duration = .milliseconds(75)) {
        self.delay = delay
    }

    func start() async throws {}

    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        try await Task.sleep(for: delay)
        return PreviewData.threads(for: mailbox)
    }

    func messages(threadID: String) async throws -> [MailMessage] {
        messageCalls[threadID, default: 0] += 1
        try await Task.sleep(for: delay)
        guard let thread = PreviewData.threads.first(where: { $0.id == threadID }) else { return [] }
        return [MailMessage(
            id: "message-\(threadID)",
            threadID: threadID,
            senderName: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            timestamp: 1,
            bodyHTML: thread.bodyHTML,
            bodyText: thread.bodyPreview
        )]
    }

    func messageCallCount(for threadID: MailThread.ID) -> Int {
        messageCalls[threadID, default: 0]
    }

    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private actor LocalFirstMailboxEngine: ZenMailEngine {
    private(set) var localPageCalls = 0
    private(set) var demandPageCalls = 0

    func start() async throws {}

    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        PreviewData.threads(for: mailbox)
    }

    func localThreadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        localPageCalls += 1
        let threads = Array(PreviewData.threads(for: mailbox).prefix(limit))
        return MailThreadPage(threads: threads, hasMore: false)
    }

    func threadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        demandPageCalls += 1
        throw CancellationError()
    }

    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private actor PrefetchPolicyEngine: ZenMailEngine {
    let threads = makePagedMailboxThreads(count: 8)
    private var demandThreadIDs: [MailThread.ID] = []
    private var localThreadIDs: [MailThread.ID] = []

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { threads }

    func messages(threadID: String) async throws -> [MailMessage] {
        demandThreadIDs.append(threadID)
        return [message(for: threadID)]
    }

    func locallyAvailableReadingPane(
        threadID: String
    ) async throws -> ReadingPaneSnapshot? {
        localThreadIDs.append(threadID)
        return ReadingPaneSnapshot(
            messages: [message(for: threadID)],
            attachmentsByMessageID: [:]
        )
    }

    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func observedDemandThreadIDs() -> [MailThread.ID] {
        demandThreadIDs
    }

    func observedLocalThreadIDs() -> [MailThread.ID] {
        localThreadIDs
    }

    private func message(for threadID: MailThread.ID) -> MailMessage {
        MailMessage(
            id: "message-\(threadID)",
            threadID: threadID,
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Subject",
            timestamp: 1,
            bodyHTML: "<p>Body</p>",
            bodyText: "Body"
        )
    }
}

private actor CancellablePrefetchEngine: ZenMailEngine {
    let thread = makePagedMailboxThreads(count: 1)[0]
    private var messageReadStarted = false
    private var messageReadCancelled = false

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [thread] }

    func messages(threadID: String) async throws -> [MailMessage] {
        messageReadStarted = true
        do {
            try await Task.sleep(for: .seconds(30))
            return []
        } catch is CancellationError {
            messageReadCancelled = true
            throw CancellationError()
        }
    }

    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func waitForMessageRead() async throws {
        for _ in 0..<200 {
            if messageReadStarted { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(description: "Timed out waiting for speculative message read")
    }

    func waitForCancellation() async throws {
        for _ in 0..<200 {
            if messageReadCancelled { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RegressionWaitTimeout(description: "Timed out waiting for speculative message cancellation")
    }
}

private actor MailStoreDraftAutosaveEngine: ZenMailEngine {
    enum Call: Equatable, Sendable {
        case begin(accountID: String, draftID: String, slot: DraftEditorSlot, takeover: Bool)
        case stage(DraftAutosaveSnapshot, DraftAutosaveSession)
        case observe(DraftAutosaveSession)
        case flush(DraftAutosaveSession)
        case fenceAccount(String)
        case prepareSend(DraftAutosaveSnapshot, DraftAutosaveSession)
        case retire(DraftAutosaveSession, DraftAutosaveRetirementReason)
    }

    private let coordinator = DraftAutosaveCoordinator(
        persistLocal: { _, _ in },
        synchronizeRemote: { _, _ in }
    )
    private var calls: [Call] = []
    private var beginStarted = false
    private var beginWaiters: [CheckedContinuation<Void, Never>] = []
    private var beginContinuation: CheckedContinuation<Void, Never>?

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    nonisolated func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool
    ) async -> DraftAutosaveBeginResult {
        calls.append(.begin(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        ))
        beginStarted = true
        let waiters = beginWaiters
        beginWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { beginContinuation = $0 }
        return await coordinator.begin(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        )
    }

    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        calls.append(.stage(snapshot, session))
        return true
    }

    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus> {
        calls.append(.observe(session))
        return AsyncStream { $0.finish() }
    }

    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult {
        calls.append(.flush(session))
        return .noSnapshot
    }

    func fenceDraftAutosaves(accountID: String) async {
        calls.append(.fenceAccount(accountID))
    }

    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        calls.append(.prepareSend(snapshot, session))
        return true
    }

    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool {
        calls.append(.retire(session, reason))
        return true
    }

    func waitForBegin() async {
        if beginStarted { return }
        await withCheckedContinuation { beginWaiters.append($0) }
    }

    func releaseBegin() {
        beginContinuation?.resume()
        beginContinuation = nil
    }

    func recordedCalls() -> [Call] {
        calls
    }
}

@MainActor
@Test func draftAutosaveBeginAndAccountFenceCaptureTheVisibleAccountBeforeSuspension() async throws {
    let engine = MailStoreDraftAutosaveEngine()
    let store = makeTestMailStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")

    let begin = Task { @MainActor in
        await store.beginDraftAutosave(
            draftID: "draft-shared",
            slot: .compose
        )
    }
    await engine.waitForBegin()
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    await engine.releaseBegin()
    guard case .opened(let session) = await begin.value else {
        Issue.record("Expected the captured account to open a session")
        return
    }
    #expect(session.key.accountID == "account-a")

    let fence = store.fenceVisibleAccountDraftAutosaves()
    store.handleActiveAccountChange(id: "account-c", email: "c@example.com")
    await fence.value

    #expect(await engine.recordedCalls() == [
        .begin(
            accountID: "account-a",
            draftID: "draft-shared",
            slot: .compose,
            takeover: false
        ),
        .fenceAccount("account-b"),
    ])
}

@MainActor
@Test func draftAutosaveSessionAdaptersForwardTheCompleteCapturedSnapshotWithoutActiveAccountLookup() async throws {
    let engine = MailStoreDraftAutosaveEngine()
    let store = makeTestMailStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    let begin = Task { @MainActor in
        await store.beginDraftAutosave(draftID: "draft-a", slot: .compose)
    }
    await engine.waitForBegin()
    await engine.releaseBegin()
    guard case .opened(let session) = await begin.value else {
        Issue.record("Expected an autosave session")
        return
    }
    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")
    let snapshot = DraftAutosaveSnapshot(
        request: DraftSaveRequest(
            draftID: "draft-a",
            mode: .compose,
            threadID: "thread-a",
            replyToRFCMessageID: "<reply@example.com>",
            to: ["to@example.com"],
            cc: ["cc@example.com"],
            bcc: ["bcc@example.com"],
            subject: "Complete",
            bodyHTML: "<p>Complete</p>"
        ),
        revision: 11
    )

    #expect(await store.stageDraftAutosave(snapshot, in: session))
    _ = await store.observeDraftAutosaveStatus(for: session)
    #expect(await store.flushDraftAutosave(session) == .noSnapshot)
    #expect(await store.prepareDraftAutosaveForSend(snapshot, in: session))
    #expect(await store.retireDraftAutosave(session, reason: .delete))

    #expect(await engine.recordedCalls().dropFirst() == [
        .stage(snapshot, session),
        .observe(session),
        .flush(session),
        .prepareSend(snapshot, session),
        .retire(session, .delete),
    ])
}

@MainActor
@Test func tutorialModeCannotBeginOrStageDraftAutosavePersistence() async throws {
    let engine = MailStoreDraftAutosaveEngine()
    let store = makeTestMailStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")

    let begin = Task { @MainActor in
        await store.beginDraftAutosave(draftID: "draft-a", slot: .compose)
    }
    await engine.waitForBegin()
    await engine.releaseBegin()
    guard case .opened(let session) = await begin.value else {
        Issue.record("Expected a session before entering tutorial mode")
        return
    }
    store.isTutorialMode = true
    let snapshot = DraftAutosaveSnapshot(
        request: DraftSaveRequest(
            draftID: "draft-a",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["friend@example.com"],
            cc: [],
            bcc: [],
            subject: "Tutorial",
            bodyHTML: "<p>Not durable</p>"
        ),
        revision: 1
    )

    #expect(await store.beginDraftAutosave(draftID: "tutorial", slot: .compose) == .unavailable)
    #expect(!(await store.stageDraftAutosave(snapshot, in: session)))
    #expect(await engine.recordedCalls() == [
        .begin(
            accountID: "account-a",
            draftID: "draft-a",
            slot: .compose,
            takeover: false
        ),
    ])
}

@MainActor
@Test func archivingSelectedThreadSelectsNextThread() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()

    let first = store.selectedThreadID
    store.archiveSelected()

    #expect(store.selectedThreadID != first)
    #expect(store.threads.count == PreviewData.threads.count - 1)
}

@MainActor
@Test func bulkSelectionBuildsOneContiguousRangeFromItsFirstShiftClick() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let visible = Array(store.threads.prefix(5).map(\.id))

    store.selectBulkRange(through: visible[1], orderedThreadIDs: visible)
    #expect(store.bulkSelectedThreadIDs == Set([visible[1]]))

    store.selectBulkRange(through: visible[4], orderedThreadIDs: visible)
    #expect(store.bulkSelectedThreadIDs == Set(visible[1...4]))

    store.selectBulkRange(through: visible[2], orderedThreadIDs: visible)
    #expect(store.bulkSelectedThreadIDs == Set(visible[1...2]))
}

@MainActor
@Test func bulkArchiveRemovesEverySelectedThreadOptimistically() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let selected = Array(store.threads.prefix(3).map(\.id))
    let initialCount = store.threads.count

    store.selectBulkRange(through: selected[0], orderedThreadIDs: selected)
    store.selectBulkRange(through: selected[2], orderedThreadIDs: selected)
    store.archiveBulkSelection()

    #expect(!store.hasBulkSelection)
    #expect(store.threads.count == initialCount - selected.count)
    #expect(store.threads.allSatisfy { !selected.contains($0.id) })
}

@MainActor
@Test func accountSwitchClearsBulkSelectionBeforeRowsCanBeReused() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine(), reloadDebounce: 60)
    await store.load()
    let firstID = try #require(store.threads.first?.id)
    store.selectBulkRange(through: firstID, orderedThreadIDs: [firstID])

    store.handleActiveAccountChange(id: "other-account", email: "other@example.com")

    #expect(!store.hasBulkSelection)
}

@MainActor
@Test func readingNavigationSwapsIDAndBodyWithinTheVisibleProjection() async throws {
    let candidates = Array(PreviewData.threads.prefix(3))
    let messages = Dictionary(uniqueKeysWithValues: candidates.map { thread in
        (thread.id, [MailMessage(
            id: "message-\(thread.id)",
            threadID: thread.id,
            senderName: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            timestamp: 1,
            bodyHTML: "<p>body-\(thread.id)</p>",
            bodyText: "body-\(thread.id)"
        )])
    })
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: candidates],
        messagesByThread: messages
    )
    let store = makeTestMailStore(engine: engine)
    await store.load()
    let first = candidates[0]
    let visibleNext = candidates[2]

    store.open(first)
    try await waitUntil { store.openedMessages.first?.threadID == first.id }
    store.openNextThread(in: [first, visibleNext])

    #expect(store.openedThreadID == visibleNext.id)
    #expect(store.selectedThreadID == visibleNext.id)
    #expect(store.openedMessages.allSatisfy { $0.threadID == visibleNext.id })
    try await waitUntil { store.openedMessages.first?.threadID == visibleNext.id }

    store.openPreviousThread(in: [first, visibleNext])
    #expect(store.openedThreadID == first.id)
    #expect(store.openedMessages.allSatisfy { $0.threadID == first.id })
}

@MainActor
@Test func listSelectionCannotRemainOnAHiddenCategoryRow() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let visible = Array(store.threads.suffix(2))

    store.reconcileSelection(among: visible)
    #expect(store.selectedThreadID == visible.first?.id)
    store.selectNext(in: visible)
    #expect(store.selectedThreadID == visible.last?.id)
}

@MainActor
@Test func readingNavigationReturnsToTheVisibleProjectionFromAnExternalResult() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let visible = Array(store.threads.suffix(2))
    let outsideProjection = store.threads[0]

    store.open(outsideProjection)
    store.openNextThread(in: visible)
    #expect(store.openedThreadID == visible.first?.id)

    store.open(outsideProjection)
    store.openPreviousThread(in: visible)
    #expect(store.openedThreadID == visible.last?.id)
}

@MainActor
@Test func tutorialModeUsesDemoMailboxAndInterceptsActions() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()

    #expect(store.isTutorialMode)
    #expect(store.threads.map(\.id) == ["tut-amazon", "tut-sarah", "tut-uber", "tut-airbnb"])
    #expect(store.threadListProjection.tabs.isEmpty)
    #expect(store.threadListProjection.rows(
        mailbox: .inbox,
        activeCategory: "Priority"
    ).ids == store.threads.map(\.id))
    #expect(store.selectedThreadID == "tut-amazon")

    store.archiveSelected()
    #expect(store.threads.map(\.id) == ["tut-sarah", "tut-uber", "tut-airbnb"])
    #expect(store.tutorialStepIndex == 0)

    store.tutorialAddIncomingEmail()
    #expect(store.selectedThreadID == "tut-bill")
    store.snoozeSelected(until: 0)
    store.selectMailbox(.snoozed)
    #expect(store.threads.map(\.id) == ["tut-bill"])

    let reply = OutgoingEmail(
        to: ["sarah@example.com"],
        subject: "Re: Quick question about this weekend",
        bodyHTML: "<p>See you there</p>",
        threadID: "tut-sarah"
    )
    store.selectMailbox(.inbox)
    store.open(store.threads[0])
    _ = try? await store.send(reply)
    #expect(store.openedMessages.contains { $0.bodyHTML == "<p>See you there</p>" })

    _ = try? await store.send(OutgoingEmail(to: ["friend@example.com"], subject: "Hello", bodyHTML: "<p>Hi</p>"))
    store.selectMailbox(.sent)
    #expect(store.threads.first?.subject == "Hello")

    store.finishTutorial()
    #expect(store.isTutorialMode == false)
}

@MainActor
@Test func tutorialStepsMatchSvelteTutorialVerbatim() {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    // Mirrors TUTORIAL_STEPS in src/lib/stores/tutorial.svelte.ts — the two
    // clients must teach the identical sequence with identical copy.
    let expected: [(TutorialStepID, String?, String, String?)] = [
        (.navDown, "j", "Press J to move down the inbox", "J"),
        (.navUp, "k", "Press K to move back up", "K"),
        (.archive, "e", "Press E to archive this email", "E"),
        (.reply, "r", "Press R to reply to Sarah", "R"),
        (.sendReply, nil, "Type a reply, then ⌘Enter to send", nil),
        (.closeReply, "Escape", "Press Esc to close the reply", "Esc"),
        (.replyAll, "Enter", "Sarah replied — press Enter to reply all", "Enter"),
        (.closeReplyAll, "Escape", "Press Esc to close the reply", "Esc"),
        (.newEmail, nil, "A new email just arrived", nil),
        (.snooze, "h", "Press H to snooze it for later", "H"),
        (.compose, "c", "Press C to compose a new email", "C"),
        (.sendCompose, nil, "Type a message, then ⌘Enter to send", nil),
        (.zenMode, "z", "Press Z for Zen Mode — full-screen triage", "Z"),
        (.done, nil, "You're all set!", nil),
    ]
    #expect(store.tutorialSteps.count == expected.count)
    for (step, exp) in zip(store.tutorialSteps, expected) {
        #expect(step.id == exp.0)
        #expect(step.key == exp.1)
        #expect(step.label == exp.2)
        #expect(step.display == exp.3)
    }
}

@MainActor
@Test func tutorialFullWalkthroughReachesDoneAndFinishes() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()

    func waitFor(_ id: TutorialStepID, timeoutMs: Int = 5_000) async throws {
        var waited = 0
        while store.currentTutorialStep.id != id, waited < timeoutMs {
            try await Task.sleep(for: .milliseconds(25))
            waited += 25
        }
        #expect(store.currentTutorialStep.id == id, "expected step \(id), got \(store.currentTutorialStep.id)")
    }

    // nav-down: J
    #expect(store.selectedThreadID == "tut-amazon")
    store.selectNext(); store.advanceTutorialStep()
    try await waitFor(.navUp)
    #expect(store.selectedThreadID == "tut-sarah")

    // nav-up: K
    store.selectPrevious(); store.advanceTutorialStep()
    try await waitFor(.archive)
    #expect(store.selectedThreadID == "tut-amazon")

    // archive: E (advances internally)
    store.archiveSelected()
    try await waitFor(.reply)
    #expect(!store.threads.contains { $0.id == "tut-amazon" })
    #expect(store.selectedThreadID == "tut-sarah")

    // reply: R
    store.tutorialOpenReply()
    try await waitFor(.sendReply)

    // send-reply: ⌘Enter
    try await store.send(OutgoingEmail(
        to: ["sarah@example.com"], subject: "Re: Quick question about this weekend",
        bodyHTML: "<p>See you there</p>", threadID: "tut-sarah"))
    try await waitFor(.closeReply)
    #expect(store.openedMessages.contains { $0.bodyHTML == "<p>See you there</p>" })

    // close-reply: Esc — simulates Sarah's reply, advances
    store.tutorialCloseReply()
    try await waitFor(.replyAll)
    #expect(store.openedMessages.contains { $0.id == "msg-sarah-2" })

    // reply-all: Enter — opens reply-all card after 500 ms
    store.tutorialReplyAllRequested()
    try await waitFor(.closeReplyAll)
    #expect(store.replyMode == .replyAll)

    // close-reply-all: Esc — incoming bill email lands after 800 ms
    store.tutorialCloseReply()
    try await waitFor(.snooze)
    #expect(store.selectedThreadID == "tut-bill")

    // snooze: H then confirm (advances internally)
    store.snoozeSelected(until: 0)
    try await waitFor(.compose)

    // compose: C
    store.tutorialDidOpenCompose()
    try await waitFor(.sendCompose)

    // send-compose: ⌘Enter
    try await store.send(OutgoingEmail(to: ["friend@example.com"], subject: "Hello", bodyHTML: "<p>Hi</p>"))
    try await waitFor(.zenMode)

    // zen-mode: Z
    store.startZenSession(); store.advanceTutorialStep(animated: false)
    try await waitFor(.done)
    #expect(store.isTutorialCelebrating)

    // done: Esc
    store.finishTutorial()
    #expect(store.isTutorialMode == false)
    #expect(store.isTutorialCelebrating == false)
}

@MainActor
@Test func tutorialSarahReplySendAdvancesExactlyOnce() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    for _ in 0..<4 { store.advanceTutorialStep(animated: false) }
    #expect(store.currentTutorialStep.id == .sendReply)

    let sarahReply = OutgoingEmail(
        to: ["sarah@example.com"],
        subject: "Re: Quick question about this weekend",
        bodyHTML: "<p>See you there</p>",
        threadID: "tut-sarah"
    )
    _ = try await store.send(sarahReply)
    _ = try await store.send(sarahReply)

    #expect(store.currentTutorialStep.id == .closeReply)
    #expect(store.tutorialStepIndex == 5)
}

@MainActor
@Test func tutorialReplyAlwaysReanchorsToSarahBeforeOpeningTheEditor() throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    try advanceTutorial(store, to: .reply)
    store.selectedThreadID = "tut-uber"

    store.tutorialOpenReply()

    #expect(store.selectedThreadID == "tut-sarah")
    #expect(store.openedThreadID == "tut-sarah")
    #expect(store.replyContext?.threadID == "tut-sarah")
    #expect(store.currentTutorialStep.id == .sendReply)
}

@MainActor
@Test func tutorialOnlyAllowsPointerInputForEditorsAndTheSnoozePicker() {
    #expect(TutorialInteractionPolicy.allowsUnderlyingPointerInput(
        step: .sendReply,
        replyEditorVisible: true,
        composeEditorVisible: false,
        snoozePickerVisible: false
    ))
    #expect(TutorialInteractionPolicy.allowsUnderlyingPointerInput(
        step: .sendCompose,
        replyEditorVisible: false,
        composeEditorVisible: true,
        snoozePickerVisible: false
    ))
    #expect(TutorialInteractionPolicy.allowsUnderlyingPointerInput(
        step: .snooze,
        replyEditorVisible: false,
        composeEditorVisible: false,
        snoozePickerVisible: true
    ))
    #expect(!TutorialInteractionPolicy.allowsUnderlyingPointerInput(
        step: .snooze,
        replyEditorVisible: false,
        composeEditorVisible: false,
        snoozePickerVisible: false
    ))
    #expect(!TutorialInteractionPolicy.allowsUnderlyingPointerInput(
        step: .navDown,
        replyEditorVisible: true,
        composeEditorVisible: true,
        snoozePickerVisible: true
    ))
}

@MainActor
@Test func tutorialCompletionCancelsDelayedReplyAllPresentation() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    try advanceTutorial(store, to: .replyAll)

    store.tutorialReplyAllRequested()
    store.cancelTutorialPendingTransitions()

    try await Task.sleep(for: .milliseconds(600))
    #expect(store.currentTutorialStep.id == .replyAll)
    #expect(store.replyMode == nil)
    #expect(!store.isReplyCardVisible)
}

@MainActor
@Test func closingReplyAllUsesOneDeterministicArrivalTransition() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    try advanceTutorial(store, to: .closeReplyAll)

    store.tutorialCloseReply()

    #expect(store.currentTutorialStep.id == .newEmail)
    #expect(!store.threads.contains(where: { $0.id == "tut-bill" }))

    try await Task.sleep(for: .milliseconds(900))
    #expect(store.currentTutorialStep.id == .snooze)
    #expect(store.selectedThreadID == "tut-bill")
    #expect(store.threads.first?.id == "tut-bill")
}

@MainActor
@Test func tutorialOwnsReplySendAndEscapeRecoverySynchronously() async throws {
    let engine = PreviewZenMailEngine()
    let store = MailStore(
        engine: engine,
        operations: TestMailOperationUIOperations(engine: engine),
        visibleAccountID: "test-account"
    )
    store.startTutorial()

    // Reach Reply with Sarah selected. The real paid capability remains
    // locked until the walkthrough completes.
    for _ in 0..<3 { store.advanceTutorialStep(animated: false) }
    store.selectNext()
    #expect(store.currentTutorialStep.id == .reply)
    #expect(store.selectedThreadID == "tut-sarah")

    store.tutorialOpenReply()
    #expect(store.currentTutorialStep.id == .sendReply)
    #expect(store.isReplyCardVisible)
    #expect(store.replyContext?.to == ["sarah@example.com"])

    let sendOwner = ComposeAttachmentCompletionContext(
        generation: UUID(), accountID: "test-account", draftID: "reply:tut-sarah"
    )
    #expect(store.beginComposeSend(sendOwner))
    store.finishComposeSend(sendOwner)

    store.tutorialCancelEditor()
    #expect(store.currentTutorialStep.id == .reply)
    #expect(!store.isReplyCardVisible)

    store.tutorialOpenReply()
    _ = try await store.send(OutgoingEmail(
        to: ["sarah@example.com"],
        subject: "Re: Quick question about this weekend",
        bodyHTML: "<p>See you there</p>",
        threadID: "tut-sarah"
    ))
    #expect(store.currentTutorialStep.id == .closeReply)
    #expect(store.openedMessages.contains { $0.bodyHTML == "<p>See you there</p>" })
}

@MainActor
@Test func tutorialComposeEscapeRewindsToAReopenableStep() throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    try advanceTutorial(store, to: .compose)

    store.tutorialDidOpenCompose()
    #expect(store.currentTutorialStep.id == .sendCompose)
    store.tutorialCancelEditor()
    #expect(store.currentTutorialStep.id == .compose)
    store.tutorialDidOpenCompose()
    #expect(store.currentTutorialStep.id == .sendCompose)
}

@MainActor
@Test func tutorialReplyStepOnlyAcceptsTheSarahThread() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    for _ in 0..<4 { store.advanceTutorialStep(animated: false) }

    _ = try await store.send(OutgoingEmail(
        to: ["someone@example.com"],
        subject: "Wrong thread",
        bodyHTML: "<p>Hello</p>",
        threadID: "tut-uber"
    ))
    try await Task.sleep(for: .milliseconds(450))

    #expect(store.currentTutorialStep.id == .sendReply)
    #expect(store.tutorialStepIndex == 4)
}

@Test func replyCardPrefillsWhenInitiallyMountedVisible() throws {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let source = try String(
        contentsOf: testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/ReadingPaneView.swift"),
        encoding: .utf8
    )

    #expect(source.contains(".onChange(of: isVisible, initial: true)"))
}

@MainActor
@Test func finishTutorialRestoresCachedInboxImmediately() async {
    // finishTutorial() cleared the tutorial arrays but left `threads` holding
    // tut-* rows and only fired an async `load(force: true)`. Until that
    // network call returned, the real UI showed tutorial threads against the
    // live backend — pressing E would archive a "tut-..." id for real.
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load() // warms threadCache[.inbox] with the real inbox list
    let cachedInbox = store.threads

    store.startTutorial()
    store.selectMailbox(.snoozed) // strand the user away from inbox

    store.finishTutorial()

    // Assert synchronously — before awaiting any reload — that the view has
    // already snapped back to a safe, non-tutorial state.
    #expect(store.mailbox == .inbox)
    #expect(!store.threads.contains { $0.id.hasPrefix("tut-") })
    #expect(store.threads.map(\.id) == cachedInbox.map(\.id))
}

@Test func loadPreservesSelectionWhenThreadStillPresent() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let second = store.threads[safe: 1]?.id
    store.selectedThreadID = second
    // A reload (e.g. from a background sync event) must keep the selection,
    // not jump back to the first thread.
    await store.load()
    #expect(second != nil)
    #expect(store.selectedThreadID == second)
}

@MainActor
@Test func openingAndClosingThreadTracksOnePaneDetail() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()

    store.openSelectedThread()
    #expect(store.openedThreadID == store.selectedThreadID)

    store.closeThread()
    #expect(store.openedThreadID == nil)
}

@Test func repeatedMailboxLoadUsesStoreCache() async {
    let engine = CountingMailEngine(threadsByMailbox: [
        Mailbox.inbox.id: PreviewData.threads
    ])
    let store = makeTestMailStore(engine: engine)

    await store.load()
    await store.load()

    #expect(engine.calls[Mailbox.inbox.id] == 1)
}

@MainActor
@Test func prefetchedAllMailSwitchesSynchronously() async {
    let engine = SlowLocalProjectionEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load()
    await store.prefetchMailboxes()

    let clock = ContinuousClock()
    let started = clock.now
    store.selectMailbox(.allMail)
    let elapsed = started.duration(to: clock.now)

    #expect(store.threads.map(\.id) == PreviewData.threads(for: .allMail).map(\.id))
    #expect(
        elapsed < .milliseconds(30),
        "A warm sidebar view must render synchronously; backend refresh belongs after navigation"
    )
}

@MainActor
@Test func prefetchedMessageBodyIsVisibleOnTheFirstOpenFrame() async throws {
    let engine = SlowLocalProjectionEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load()
    await store.prefetchMessages(for: store.threads)
    let thread = try #require(store.threads.first)
    let callsBeforeOpen = await engine.messageCallCount(for: thread.id)

    let clock = ContinuousClock()
    let started = clock.now
    store.open(thread)
    let elapsed = started.duration(to: clock.now)

    #expect(store.openedMessages.map(\.id) == ["message-\(thread.id)"])
    #expect(
        elapsed < .milliseconds(30),
        "Opening a warmed message must not wait for persistence or WebKit preparation"
    )
    #expect(await engine.messageCallCount(for: thread.id) == callsBeforeOpen)

    let revisionAfterOpen = store.openedDocumentRevision
    await Task.yield()
    await Task.yield()
    #expect(
        store.openedDocumentRevision == revisionAfterOpen,
        "Reusing cached messages must not republish the same reading document"
    )
}

@MainActor
@Test func localOnlyStartupReadsThePersistedPageWithoutDemandPaging() async throws {
    let engine = LocalFirstMailboxEngine()
    let store = makeTestMailStore(engine: engine)

    await store.load(localOnly: true)

    #expect(!store.threads.isEmpty)
    #expect(await engine.localPageCalls == 1)
    #expect(await engine.demandPageCalls == 0)
}

@MainActor
@Test func openingThreadJoinsAnActiveMessagePrefetch() async throws {
    // Opening a row while its speculative read is already running must await
    // that exact read. A duplicate Core Data/Gmail request spends CPU, battery,
    // and network precisely on the latency-sensitive interaction path.
    let thread = PreviewData.threads[0]
    let engine = OutOfOrderMessageEngine(thread: thread)
    let store = makeTestMailStore(engine: engine)
    let message = MailMessage(
        id: "prefetched-message",
        threadID: thread.id,
        senderName: thread.sender,
        senderEmail: thread.senderEmail,
        subject: thread.subject,
        timestamp: 1,
        bodyHTML: "<p>Ready</p>",
        bodyText: "Ready"
    )

    await store.load(force: true)
    let prefetch = Task { @MainActor in
        await store.prefetchMessages(for: [thread])
    }
    try await engine.waitForCallCount(1)

    store.open(thread)
    try await Task.sleep(for: .milliseconds(75))
    let callsBeforeResolution = await engine.observedCallCount()
    for call in 1...callsBeforeResolution {
        await engine.resolve(call: call, with: [message])
    }
    await prefetch.value
    try await waitUntil { store.openedMessages.map(\.id) == [message.id] }

    #expect(
        callsBeforeResolution == 1,
        "Demand opening must join the active message prefetch instead of duplicating the read"
    )
}

@MainActor
@Test func selectingMailboxJoinsAnActiveMailboxPrefetch() async throws {
    // Sidebar selection should promote an in-flight prefetch, not start a
    // second page query that competes for persistence and network resources.
    let engine = GatedMailboxPrefetchEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)

    let prefetch = Task { @MainActor in
        await store.prefetchMailboxes()
    }
    try await engine.waitForAllMailCall()

    store.selectMailbox(.allMail)
    try await Task.sleep(for: .milliseconds(75))
    let callsBeforeResolution = await engine.observedAllMailCallCount()
    await engine.resolveAllMailCalls()
    await prefetch.value
    try await waitUntil {
        store.threads.map(\.id) == PreviewData.threads(for: .allMail).map(\.id)
    }

    #expect(
        callsBeforeResolution == 1,
        "Demand mailbox selection must join the active prefetch instead of duplicating the page query"
    )
}

@MainActor
@Test func openingThreadUsesOneReadingPaneSnapshotWithoutAttachmentNPlusOne() async throws {
    let engine = BatchedReadingPaneEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load()

    store.open(engine.thread)
    try await waitUntil { store.openedMessages.map(\.id) == ["message"] }

    #expect(engine.readingPaneCalls == 1)
    #expect(engine.individualAttachmentCalls == 0)
    #expect(store.attachments(forMessage: "message").map(\.id) == ["attachment"])
}

@MainActor
@Test func openingLegacyCachedContentShowsItImmediatelyThenRefreshesFromGmail() async throws {
    let engine = StaleLocalReadingPaneEngine()
    let store = makeTestMailStore(engine: engine)
    store.handleNetworkPath(.init(
        isOnline: false,
        isExpensive: false,
        isConstrained: false
    ))

    await store.prefetchMessages(for: [engine.thread])
    store.open(engine.thread)

    #expect(store.openedMessages.first?.bodyText == "legacy")
    try await waitUntil { store.openedMessages.first?.bodyText == "current" }
    let calls = await engine.observedCallCounts()
    #expect(calls.local == 1)
    #expect(calls.remote == 1)
}

@MainActor
@Test func viewportPrefetchCandidatesStartWithActuallyVisibleRows() async throws {
    let allThreads = makePagedMailboxThreads(count: 80)
    let engine = CountingMailEngine(threadsByMailbox: [Mailbox.inbox.id: allThreads])
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)
    let visible = Array(store.threads[20...24])

    let candidates = store.threadListViewportChanged(
        visibleThreadIDs: Set(visible.map(\.id))
    )

    #expect(Array(candidates.prefix(visible.count)).map(\.id) == visible.map(\.id))
    #expect(candidates.dropFirst(visible.count).first?.id == store.threads[25].id)
}

@MainActor
@Test func viewportPrefetchFollowsDownwardScrollVelocityWithOnlySmallReverseGuardBand() async throws {
    let allThreads = makePagedMailboxThreads(count: 80)
    let engine = CountingMailEngine(threadsByMailbox: [Mailbox.inbox.id: allThreads])
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)
    let visible = Array(store.threads[20...24])

    store.threadListScrollPhaseChanged(isIdle: false, velocityY: 1_200)
    let candidates = store.threadListViewportChanged(visibleThreadIDs: Set(visible.map(\.id)))

    #expect(Array(candidates.prefix(visible.count)).map(\.id) == visible.map(\.id))
    #expect(Array(candidates.dropFirst(visible.count).prefix(12)).map(\.id) == store.threads[25...36].map(\.id))
    #expect(Array(candidates.suffix(2)).map(\.id) == [store.threads[19].id, store.threads[18].id])
}

@MainActor
@Test func viewportPrefetchReversesImmediatelyWithUpwardScrollVelocity() async throws {
    let allThreads = makePagedMailboxThreads(count: 80)
    let engine = CountingMailEngine(threadsByMailbox: [Mailbox.inbox.id: allThreads])
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)
    let visible = Array(store.threads[20...24])

    store.threadListScrollPhaseChanged(isIdle: false, velocityY: -1_200)
    let candidates = store.threadListViewportChanged(visibleThreadIDs: Set(visible.map(\.id)))

    #expect(Array(candidates.prefix(visible.count)).map(\.id) == visible.map(\.id))
    #expect(Array(candidates.dropFirst(visible.count).prefix(12)).map(\.id) == stride(from: 19, through: 8, by: -1).map { store.threads[$0].id })
    #expect(Array(candidates.suffix(2)).map(\.id) == [store.threads[25].id, store.threads[26].id])
}

@MainActor
@Test func unrestrictedPrefetchHydratesOnlyTwoNearRowsRemotely() async {
    // Network hydration is the expensive tier. Two near rows keep the next
    // click warm; the wider guard band must remain local-only.
    let engine = PrefetchPolicyEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)
    store.handleNetworkPath(.init(isOnline: true, isExpensive: false, isConstrained: false))

    await store.prefetchMessages(for: store.threads)

    #expect(Set(await engine.observedDemandThreadIDs()) == Set(store.threads.prefix(2).map(\.id)))
    #expect(Set(await engine.observedLocalThreadIDs()) == Set(store.threads.dropFirst(2).prefix(6).map(\.id)))
}

@MainActor
@Test func meteredPrefetchNeverHydratesBodiesRemotely() async {
    // Demand remains unrestricted, but speculative Gmail body downloads should
    // not spend a user's metered data or radio energy.
    let engine = PrefetchPolicyEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)
    store.handleNetworkPath(.init(isOnline: true, isExpensive: true, isConstrained: false))

    await store.prefetchMessages(for: store.threads)

    #expect(await engine.observedDemandThreadIDs().isEmpty)
    #expect(Set(await engine.observedLocalThreadIDs()) == Set(store.threads.prefix(8).map(\.id)))
}

@MainActor
@Test func memoryPressureRetainsTheOpenDocumentAndBoundsSpeculativeMessages() async {
    // Memory pressure should discard reconstructible look-ahead first while
    // preserving the document under the user's eyes.
    let threads = makePagedMailboxThreads(count: 20)
    let messages = Dictionary(uniqueKeysWithValues: threads.map { thread in
        (thread.id, [MailMessage(
            id: "message-\(thread.id)",
            threadID: thread.id,
            senderName: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            timestamp: 1,
            bodyHTML: "<p>\(thread.id)</p>",
            bodyText: thread.id
        )])
    })
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: threads],
        messagesByThread: messages
    )
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)
    await store.prefetchMessages(for: Array(threads.prefix(12)))
    await store.prefetchMessages(for: Array(threads.suffix(8)))
    store.open(threads[0])
    #expect(store.debugCachedMessageThreadIDs.count == 16)

    store.handleMemoryPressure(.warning)
    #expect(store.debugCachedMessageThreadIDs.count == 16)
    #expect(store.debugCachedMessageThreadIDs.contains(threads[0].id))

    store.handleMemoryPressure(.critical)
    #expect(store.debugCachedMessageThreadIDs == [threads[0].id])
}

@MainActor
@Test func messageCacheEvictsByRetainedBytesBeforeItsCountLimit() async {
    // A few newsletter/legal threads can retain far more memory than dozens
    // of short conversations. Count-only eviction therefore cannot protect
    // the user's working set from pathological but valid email bodies.
    let threads = makePagedMailboxThreads(count: 20)
    let largeBody = String(repeating: "0123456789abcdef", count: 262_144)
    let messages = Dictionary(uniqueKeysWithValues: threads.map { thread in
        (thread.id, [MailMessage(
            id: "message-\(thread.id)",
            threadID: thread.id,
            senderName: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            timestamp: 1,
            bodyHTML: "\(thread.id)\(largeBody)",
            bodyText: nil
        )])
    })
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: threads],
        messagesByThread: messages
    )
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)

    await store.prefetchMessages(for: Array(threads.prefix(12)))
    await store.prefetchMessages(for: Array(threads.suffix(8)))

    #expect(
        store.debugCachedMessageThreadIDs.count < threads.count,
        "The normal cache byte budget must evict large speculative bodies before the 64-thread cap"
    )
}

@MainActor
@Test func occlusionCancelsSpeculativeViewportWorkWithoutDroppingWarmData() async {
    let thread = makePagedMailboxThreads(count: 1)[0]
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: [thread]],
        messagesByThread: [:]
    )
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)

    store.prefetchThreadListViewport([thread], darkMode: false)
    #expect(store.debugHasViewportPrefetchTask)
    store.handleApplicationVisibility(false)

    #expect(!store.debugHasViewportPrefetchTask)
}

@MainActor
@Test func occlusionCancelsTheSharedSpeculativeReadBehindViewportWork() async throws {
    // Cancelling only the viewport coordinator leaves its unstructured shared
    // read consuming persistence/network resources after every window hides.
    let engine = CancellablePrefetchEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load(force: true)

    store.prefetchThreadListViewport([engine.thread], darkMode: false)
    try await engine.waitForMessageRead()
    store.handleApplicationVisibility(false)

    try await engine.waitForCancellation()
}

/// Scroll paging must cap resident rows while allowing both chronological directions.
@MainActor
@Test func threadListMaintainsAThreePageBidirectionalWindow() async throws {
    let allThreads = makePagedMailboxThreads(count: 220)
    let engine = CountingMailEngine(threadsByMailbox: [Mailbox.inbox.id: allThreads])
    let store = makeTestMailStore(engine: engine)

    await store.load(force: true)
    #expect(store.threads.map(\.id) == allThreads.prefix(50).map(\.id))

    for expectedCount in [100, 150] {
        store.threadListViewportChanged(
            visibleThreadIDs: Set(store.threads.suffix(10).map(\.id))
        )
        try await waitUntil { store.threads.count == expectedCount }
    }

    store.threadListViewportChanged(
        visibleThreadIDs: Set(store.threads.suffix(10).map(\.id))
    )
    try await waitUntil {
        store.threads.count == MailStore.threadWindowLimit
            && store.threads.first?.id == allThreads[50].id
            && store.threads.last?.id == allThreads[199].id
    }

    store.threadListViewportChanged(
        visibleThreadIDs: Set(store.threads.prefix(10).map(\.id))
    )
    try await waitUntil {
        store.threads.count == MailStore.threadWindowLimit
            && store.threads.first?.id == allThreads[0].id
            && store.threads.last?.id == allThreads[149].id
    }
}

@MainActor
@Test func pointerOpenDoesNotRequestARedundantListRecentering() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let first = try #require(store.threads.first)

    store.open(first)
    #expect(store.selectionScrollTargetID == nil)

    store.openNextThread()
    #expect(store.selectionScrollTargetID == store.selectedThreadID)
}

@Test func emailDocumentWrapsPreviewHTMLWithoutDroppingBody() {
    let html = EmailHTMLDocument.make(bodyHTML: "<h1>Hello</h1><p>Body</p>")

    #expect(html.contains("<h1>Hello</h1><p>Body</p>"))
    // This body declares no colors, so it adapts to the app's appearance.
    // (Author-styled emails keep a white canvas — covered in DatePolishTests.)
    #expect(html.contains("color-scheme: light dark"))
}

@Test func selectMailboxLoadsSentThreads() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.selectMailbox(.sent)
    await store.load(force: true)

    #expect(store.threads.count == PreviewData.threads(for: .sent).count)
    #expect(store.mailbox == .sent)
    #expect(store.selectedThreadID == store.threads.first?.id)
}

@Test func selectMailboxTrashIsEmptyAndClearsSelection() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    // Load inbox first so there's a selection to clear
    await store.load()
    #expect(store.selectedThreadID != nil)

    store.selectMailbox(.trash)
    await store.load(force: true)

    #expect(store.threads.isEmpty)
    #expect(store.selectedThreadID == nil)
}

@MainActor
@Test func trashedThreadAppearsImmediatelyInAlreadyWarmedTrashMailbox() async throws {
    let target = PreviewData.threads[0]
    let engine = GatedTrashMailEngine(thread: target)
    let store = makeTestMailStore(engine: engine)
    await store.load()
    await store.prefetchMailboxes()

    let operation = store.trashThread(id: target.id)
    try await engine.waitUntilTrashStarted()
    #expect(!store.threads.contains { $0.id == target.id })

    // The backend operation is still blocked. Trash must nevertheless render
    // the optimistic destination row from memory on this exact frame.
    store.selectMailbox(.trash)
    #expect(store.threads.map(\.id) == [target.id])
    #expect(store.threads.first?.labelIDs.contains("TRASH") == true)

    await engine.finishTrash()
    guard case .success = await operation.value else {
        Issue.record("expected the trash operation to succeed")
        return
    }
    #expect(store.threads.map(\.id) == [target.id])
    #expect(store.threads.first?.labelIDs.contains("TRASH") == true)
}

@MainActor
@Test func failedTrashRemovesDestinationProjectionAndRestoresSourceCache() async throws {
    let target = PreviewData.threads[0]
    let engine = GatedTrashMailEngine(thread: target, succeeds: false)
    let store = makeTestMailStore(engine: engine)
    await store.load()
    await store.prefetchMailboxes()

    let operation = store.trashThread(id: target.id)
    try await engine.waitUntilTrashStarted()
    store.selectMailbox(.trash)
    #expect(store.threads.map(\.id) == [target.id])

    await engine.finishTrash()
    guard case .executorFailure = await operation.value else {
        Issue.record("expected the trash operation to fail")
        return
    }
    #expect(store.threads.isEmpty)

    store.selectMailbox(.inbox)
    #expect(store.threads.map(\.id) == [target.id])
}

@MainActor
@Test func snoozedThreadAppearsImmediatelyInAlreadyWarmedSnoozedMailbox() async throws {
    let target = PreviewData.threads[0]
    let engine = GatedSnoozeMailEngine(thread: target)
    let store = makeTestMailStore(engine: engine)
    await store.load()
    await store.prefetchMailboxes()

    let operation = store.snoozeThread(id: target.id, until: 1_800_000_000)
    try await engine.waitUntilSnoozeStarted()
    #expect(!store.threads.contains { $0.id == target.id })

    store.selectMailbox(.snoozed)
    #expect(store.threads.map(\.id) == [target.id])

    await engine.finishSnooze()
    guard case .success = await operation.value else {
        Issue.record("expected the snooze operation to succeed")
        return
    }
    #expect(store.threads.map(\.id) == [target.id])
}

@MainActor
@Test func failedSnoozeRemovesDestinationProjectionAndRestoresSourceCache() async throws {
    let target = PreviewData.threads[0]
    let engine = GatedSnoozeMailEngine(thread: target, succeeds: false)
    let store = makeTestMailStore(engine: engine)
    await store.load()
    await store.prefetchMailboxes()

    let operation = store.snoozeThread(id: target.id, until: 1_800_000_000)
    try await engine.waitUntilSnoozeStarted()
    store.selectMailbox(.snoozed)
    #expect(store.threads.map(\.id) == [target.id])

    await engine.finishSnooze()
    guard case .executorFailure = await operation.value else {
        Issue.record("expected the snooze operation to fail")
        return
    }
    #expect(store.threads.isEmpty)

    store.selectMailbox(.inbox)
    #expect(store.threads.map(\.id) == [target.id])
}

@Test func selectMailboxAllMailHasMoreThreadsThanInbox() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.selectMailbox(.allMail)
    await store.load(force: true)

    #expect(store.threads.count > PreviewData.threads.count)
}

@MainActor
@Test func selectMailboxClosesOpenedThread() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    store.openSelectedThread()
    #expect(store.openedThreadID != nil)

    store.selectMailbox(.sent)

    #expect(store.openedThreadID == nil)
}

@MainActor
@Test func emailUpdatedReloadsOpenedThreadMessagesWhenThreadIsOpen() async throws {
    let originalThread = MailThread(
        id: "thread-1",
        sender: "Friend",
        senderEmail: "friend@example.com",
        subject: "Status",
        snippet: "Earlier message",
        dateLabel: "Now",
        categories: [],
        avatarText: "F",
        isUnread: false,
        bodyPreview: "Earlier message",
        bodyHTML: "<p>Earlier message</p>",
        date: Date(timeIntervalSince1970: 1)
    )
    let updatedThread = MailThread(
        id: "thread-1",
        sender: "Friend",
        senderEmail: "friend@example.com",
        subject: "Status",
        snippet: "Done",
        dateLabel: "Now",
        categories: [],
        avatarText: "F",
        isUnread: false,
        bodyPreview: "Done",
        bodyHTML: "<p>Done</p>",
        date: Date(timeIntervalSince1970: 2)
    )
    let originalMessage = MailMessage(
        id: "msg-1",
        threadID: "thread-1",
        senderName: "Friend",
        senderEmail: "friend@example.com",
        subject: "Status",
        timestamp: 1,
        bodyHTML: "<p>Earlier message</p>",
        bodyText: "Earlier message"
    )
    let replyMessage = MailMessage(
        id: "msg-2",
        threadID: "thread-1",
        senderName: "You",
        senderEmail: "me@example.com",
        subject: "Re: Status",
        timestamp: 2,
        bodyHTML: "<p>Done</p>",
        bodyText: "Done"
    )
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: [originalThread]],
        messagesByThread: ["thread-1": [originalMessage]]
    )
    // Short debounce: the forced reload of `threads` below is coalesced and
    // fires after `reloadDebounce`, separately from the immediate targeted
    // `loadMessages(for:)` call for the opened thread.
    let store = makeTestMailStore(engine: engine, reloadDebounce: 0.01)

    await store.load(force: true)
    store.open(originalThread)
    try await waitUntil { store.openedMessages.map { $0.id } == ["msg-1"] }

    engine.threadsByMailbox[Mailbox.inbox.id] = [updatedThread]
    engine.exactThreadsByID[updatedThread.id] = updatedThread
    engine.messagesByThread["thread-1"] = [originalMessage, replyMessage]

    store.handleEngineEvent(EngineEvent(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: "thread-1",
        newCount: nil
    ))

    try await waitUntil { store.openedMessages.map { $0.id } == ["msg-1", "msg-2"] }
    #expect(store.openedMessages.last?.bodyHTML == "<p>Done</p>")
    try await waitUntil { store.threads.first?.snippet == "Done" }
}

@MainActor
@Test func rejectedActionRestoresRowAndExplainsWhy() async throws {
    // Gmail refused an archive after the row already left. Persistence has rolled the thread
    // back; the in-memory overlay must not keep hiding it, and the user needs a reason naming the
    // change, or the reappearing row reads as a glitch.
    let threads = makePagedMailboxThreads(count: 3)
    let archived = threads[0]
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: threads],
        messagesByThread: [:]
    )
    engine.exactThreadsByID[archived.id] = archived
    let store = makeTestMailStore(engine: engine, reloadDebounce: 0.01)
    await store.load(force: true)

    _ = await store.archiveThread(id: archived.id).value
    #expect(!store.threads.contains { $0.id == archived.id })

    var rejection = EngineEvent(kind: .actionRejected, accountID: "test-account", threadID: archived.id, newCount: nil)
    rejection.rejectedActionKind = .archive
    store.handleEngineEvent(rejection)

    try await waitUntil { store.threads.contains { $0.id == archived.id } }
    #expect(store.mailboxActionRejectionNotice == "Archive not saved")

    // A sync completing moments later must not hide the reason before it can be read.
    store.handleEngineEvent(EngineEvent(kind: .syncCompleted, accountID: "test-account", threadID: nil, newCount: 0))
    #expect(store.mailboxActionRejectionNotice == "Archive not saved")
}

@MainActor
@Test func rejectionInAnotherAccountIsStillExplainedAndThenClears() async throws {
    // The user acted in that account before switching; losing the reason because the account is
    // no longer visible would make the change silently vanish.
    let store = MailStore(
        engine: ReloadingMailEngine(threadsByMailbox: [:], messagesByThread: [:]),
        operations: TestMailOperationUIOperations(engine: ReloadingMailEngine(threadsByMailbox: [:], messagesByThread: [:])),
        visibleAccountID: "test-account",
        actionRejectionNoticeDuration: 0.05
    )
    var rejection = EngineEvent(kind: .actionRejected, accountID: "other-account", threadID: "t", newCount: nil)
    rejection.rejectedActionKind = .star
    store.handleEngineEvent(rejection)

    #expect(store.mailboxActionRejectionNotice == "Star not saved")
    try await waitUntil { store.mailboxActionRejectionNotice == nil }
}

@MainActor
@Test func emailUpdatedReconcilesDirtyThreadWithoutReloadingTheMailboxPage() async throws {
    // A sync event already identifies the changed thread. Re-fetching and
    // rebuilding the entire 50-row page burns frame time and invalidates many
    // unaffected SwiftUI rows, so the event path must use one bounded delta.
    let original = makePagedMailboxThreads(count: 3)[0]
    let updated = MailThread(
        id: original.id,
        sender: original.sender,
        senderEmail: original.senderEmail,
        subject: original.subject,
        snippet: "Updated projection",
        dateLabel: original.dateLabel,
        categories: original.categories,
        avatarText: original.avatarText,
        isUnread: original.isUnread,
        isStarred: original.isStarred,
        bodyPreview: "Updated projection",
        bodyHTML: original.bodyHTML,
        date: original.date,
        messageCount: original.messageCount,
        attachmentNames: original.attachmentNames,
        labelIDs: original.labelIDs
    )
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: [original]],
        messagesByThread: [:]
    )
    let store = makeTestMailStore(engine: engine, reloadDebounce: 0.01)
    await store.load(force: true)
    let pageCalls = engine.mailboxCallCounts[Mailbox.inbox.id, default: 0]
    engine.exactThreadsByID[updated.id] = updated

    store.handleEngineEvent(.init(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: updated.id,
        newCount: nil
    ))

    try await waitUntil { store.threads.first?.snippet == "Updated projection" }
    #expect(engine.mailboxCallCounts[Mailbox.inbox.id, default: 0] == pageCalls)
    #expect(engine.exactThreadBatchCalls == 1)
}

@MainActor
@Test func emailUpdatesEvictSentAndDraftRowsFromWarmAllMailWithoutPageReload() async throws {
    // A send or autosave can change mailbox membership while All Mail is
    // already visible. The bounded delta must remove that row immediately;
    // waiting for a later full refresh leaves outgoing content painted in the
    // received-history surface.
    var received = makePagedMailboxThreads(count: 2)
    received[0].labelIDs = ["IMPORTANT"]
    received[1].labelIDs = ["CATEGORY_UPDATES"]
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.allMail.id: received],
        messagesByThread: [:]
    )
    let store = makeTestMailStore(engine: engine, reloadDebounce: 0.01)
    store.selectMailbox(.allMail)
    await store.load(force: true)
    let pageCalls = engine.mailboxCallCounts[Mailbox.allMail.id, default: 0]

    var sent = received[0]
    sent.labelIDs = ["SENT"]
    var draft = received[1]
    draft.labelIDs = ["DRAFT"]
    engine.exactThreadsByID = [sent.id: sent, draft.id: draft]

    for thread in [sent, draft] {
        store.handleEngineEvent(.init(
            kind: .emailUpdated,
            accountID: "test-account",
            threadID: thread.id,
            newCount: nil
        ))
    }

    try await waitUntil { store.threads.isEmpty }
    #expect(engine.mailboxCallCounts[Mailbox.allMail.id, default: 0] == pageCalls)
    #expect(engine.exactThreadBatchCalls == 1)
}

@MainActor
@Test func failedForcedMessageRefreshKeepsTheCachedOpenedDocument() async throws {
    let thread = PreviewData.threads[0]
    let message = MailMessage(
        id: "stable-message",
        threadID: thread.id,
        senderName: thread.sender,
        senderEmail: thread.senderEmail,
        subject: thread.subject,
        timestamp: 1,
        bodyHTML: "<p>Keep this body</p>",
        bodyText: "Keep this body"
    )
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: [thread]],
        messagesByThread: [thread.id: [message]]
    )
    let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
    await store.load(force: true)
    store.open(thread)
    try await waitUntil { store.openedMessages.map(\.id) == [message.id] }
    let callsBeforeRefresh = engine.messageCallCounts[thread.id, default: 0]
    engine.failingMessageThreadIDs = [thread.id]

    store.handleEngineEvent(.init(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: thread.id,
        newCount: nil
    ))

    try await waitUntil {
        engine.messageCallCounts[thread.id, default: 0] > callsBeforeRefresh
    }
    #expect(store.openedMessages == [message])
    store.closeThread()
    store.open(thread)
    #expect(
        store.openedMessages == [message],
        "A transient forced read must retain the warm document for the next instant open"
    )
}

@MainActor
@Test func notificationTargetForcesInboxRefreshAndBecomesANormalOpenedRow() async throws {
    let target = PreviewData.threads[0]
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: []],
        messagesByThread: [target.id: []]
    )
    engine.exactThreadsByID[target.id] = target
    let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
    await store.load(force: true)
    let callsBeforeOpen = engine.mailboxCallCounts[Mailbox.inbox.id, default: 0]
    engine.threadsByMailbox[Mailbox.inbox.id] = [target]

    #expect(await store.openNotificationThread(accountID: "test-account", threadID: target.id))
    try await waitUntil {
        engine.mailboxCallCounts[Mailbox.inbox.id, default: 0] > callsBeforeOpen
            && store.threads.map(\.id) == [target.id]
    }
    #expect(store.openedThreadID == target.id)

    // Promotion matters when a later authoritative refresh removes the row:
    // it should close like any normal inbox document, not remain exempt as an
    // eternal external search/notification hit.
    engine.threadsByMailbox[Mailbox.inbox.id] = []
    await store.load(force: true)
    #expect(store.openedThreadID == nil)
}

@MainActor
@Test func delayedNotificationLookupCannotHijackNewerManualNavigation() async throws {
    let notificationTarget = PreviewData.threads[0]
    let manuallyOpened = PreviewData.threads[1]
    let engine = DelayedNotificationEngine(threads: [notificationTarget, manuallyOpened])
    let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
    await store.load(force: true)

    let notification = Task {
        await store.openNotificationThread(
            accountID: "test-account",
            threadID: notificationTarget.id
        )
    }
    try await engine.waitForLookup()
    store.open(manuallyOpened)
    await engine.resolveLookup(with: notificationTarget)

    #expect(await notification.value == false)
    #expect(store.openedThreadID == manuallyOpened.id)
}

@MainActor
@Test func notificationCannotReplaceTheTutorialMailboxOrCurrentStep() async {
    let target = PreviewData.threads[0]
    let engine = ReloadingMailEngine(
        threadsByMailbox: [Mailbox.inbox.id: PreviewData.threads],
        messagesByThread: [target.id: []]
    )
    engine.exactThreadsByID[target.id] = target
    let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
    store.startTutorial()
    store.advanceTutorialStep(animated: false)

    let tutorialThreadIDs = store.threads.map(\.id)
    let tutorialStep = store.currentTutorialStep.id

    let didOpenNotification = await store.openNotificationThread(
        accountID: "test-account",
        threadID: target.id
    )

    #expect(!didOpenNotification)
    #expect(store.isTutorialMode)
    #expect(store.threads.map(\.id) == tutorialThreadIDs)
    #expect(store.currentTutorialStep.id == tutorialStep)
    #expect(store.openedThreadID == nil)
}

@MainActor
@Test func burstOfEmailUpdatedEventsCoalescesIntoAtMostTwoForcedReloads() async throws {
    // A sync pass emits one .emailUpdated per changed thread — 10 changed
    // threads must not mean 10 full mailbox reloads on the main actor.
    let engine = CountingMailEngine(threadsByMailbox: [Mailbox.inbox.id: PreviewData.threads])
    let store = makeTestMailStore(engine: engine, reloadDebounce: 0.05)
    await store.load(force: true)
    let baseline = engine.calls[Mailbox.inbox.id] ?? 0

    for i in 0..<10 {
        store.handleEngineEvent(EngineEvent(
            kind: .emailUpdated,
            accountID: "test-account",
            threadID: "thread-\(i)",
            newCount: nil
        ))
    }

    // Give the debounce window plenty of room to fire, then settle further to
    // make sure no additional forced loads trickle in afterwards.
    try await waitUntil(timeoutMs: 1_000) { (engine.calls[Mailbox.inbox.id] ?? 0) > baseline }
    try await Task.sleep(for: .milliseconds(200))

    let forcedLoads = (engine.calls[Mailbox.inbox.id] ?? 0) - baseline
    #expect(forcedLoads >= 1)
    #expect(forcedLoads <= 2, "expected at most 2 forced reloads for a burst of 10 events, got \(forcedLoads)")
}

@MainActor
@Test func olderForcedMailboxLoadCannotOverwriteANewerResult() async throws {
    let engine = OutOfOrderMailEngine()
    let store = makeTestMailStore(engine: engine)
    let older = PreviewData.threads[0]
    let newer = PreviewData.threads[1]

    let first = Task { await store.load(force: true) }
    try await engine.waitForCallCount(1)
    let second = Task { await store.load(force: true) }
    try await engine.waitForCallCount(2)
    await engine.resolve(call: 2, with: [newer])
    await second.value
    await engine.resolve(call: 1, with: [older])
    await first.value

    #expect(store.threads.map(\.id) == [newer.id])
}

@MainActor
@Test func olderSameThreadMessageLoadCannotOverwriteAReopenedPane() async throws {
    let thread = PreviewData.threads[0]
    let engine = OutOfOrderMessageEngine(thread: thread)
    let store = makeTestMailStore(engine: engine)
    let older = MailMessage(
        id: "older-message",
        threadID: thread.id,
        senderName: "Older",
        senderEmail: "older@example.com",
        subject: thread.subject,
        timestamp: 1,
        bodyHTML: "<p>Older</p>",
        bodyText: "Older"
    )
    let newer = MailMessage(
        id: "newer-message",
        threadID: thread.id,
        senderName: "Newer",
        senderEmail: "newer@example.com",
        subject: thread.subject,
        timestamp: 2,
        bodyHTML: "<p>Newer</p>",
        bodyText: "Newer"
    )

    await store.load(force: true)
    store.open(thread)
    try await engine.waitForCallCount(1)
    store.closeThread()
    store.open(thread)
    try await engine.waitForCallCount(2)
    await engine.resolve(call: 2, with: [newer])
    try await waitUntil { store.openedMessages.map(\.id) == [newer.id] }
    await engine.resolve(call: 1, with: [older])
    for _ in 0 ..< 100 { await Task.yield() }

    #expect(store.openedMessages.map(\.id) == [newer.id])
}

@MainActor
@Test func olderZenMessageLoadCannotOverwriteANewerLoadForTheSameThread() async throws {
    let thread = PreviewData.threads[0]
    let engine = OutOfOrderMessageEngine(thread: thread)
    let store = makeTestMailStore(engine: engine)
    let older = MailMessage(
        id: "older-zen-message",
        threadID: thread.id,
        senderName: "Older",
        senderEmail: "older@example.com",
        subject: thread.subject,
        timestamp: 1,
        bodyHTML: "<p>Older</p>",
        bodyText: "Older"
    )
    let newer = MailMessage(
        id: "newer-zen-message",
        threadID: thread.id,
        senderName: "Newer",
        senderEmail: "newer@example.com",
        subject: thread.subject,
        timestamp: 2,
        bodyHTML: "<p>Newer</p>",
        bodyText: "Newer"
    )

    await store.load(force: true)
    let first = Task { await store.loadZenMessages() }
    try await engine.waitForCallCount(1)
    let second = Task { await store.loadZenMessages() }
    try await engine.waitForCallCount(2)
    await engine.resolve(call: 2, with: [newer])
    await second.value
    await engine.resolve(call: 1, with: [older])
    await first.value

    #expect(store.zenMessages.map(\.id) == [newer.id])
}

@MainActor
@Test func accountHandoffAndMandatoryEngineEventCoalesceIntoOneReload() async throws {
    let engine = CountingMailEngine(threadsByMailbox: [Mailbox.inbox.id: PreviewData.threads])
    let store = makeTestMailStore(engine: engine, reloadDebounce: 0.05)
    await store.load(force: true)
    let baseline = engine.calls[Mailbox.inbox.id] ?? 0

    store.handleActiveAccountChange(id: "next-account", email: "next@example.com")
    #expect(store.activeAccountEmail == "next@example.com")
    #expect(store.threads.isEmpty, "old-account rows must disappear synchronously")
    store.handleEngineEvent(.init(
        kind: .emailUpdated,
        accountID: "next-account",
        threadID: nil,
        newCount: nil
    ))

    try await waitUntil { (engine.calls[Mailbox.inbox.id] ?? 0) > baseline }
    try await Task.sleep(for: .milliseconds(150))
    // One immediate local reconcile of the new account (no debounce), plus
    // one forced refresh that the handoff and the engine event share.
    #expect((engine.calls[Mailbox.inbox.id] ?? 0) - baseline == 2)
}

@MainActor
@Test func shouldReloadTreatsPositiveNewCountAsChangeAndZeroAsNoChange() {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())

    #expect(store.shouldReload(for: EngineEvent(kind: .syncCompleted, accountID: "a", threadID: nil, newCount: 3)))
    #expect(!store.shouldReload(for: EngineEvent(kind: .syncCompleted, accountID: "a", threadID: nil, newCount: 0)))

    // A full-sync backfill must still reload the store (it changed) even
    // though it never fires a new-mail notification.
    #expect(store.shouldReload(for: EngineEvent(kind: .syncCompleted, accountID: "a", threadID: nil, newCount: 3, isFullSync: true)))
}

@MainActor
private func advanceTutorial(
    _ store: MailStore,
    to expectedStep: TutorialStepID
) throws {
    for _ in 0 ... store.tutorialSteps.count {
        if store.currentTutorialStep.id == expectedStep { return }
        store.advanceTutorialStep(animated: false)
    }
    throw RegressionWaitTimeout(
        description: "Tutorial never reached \(expectedStep); stopped at \(store.currentTutorialStep.id)"
    )
}

@MainActor
private func waitUntil(
    timeoutMs: Int = 1_000,
    condition: @escaping @MainActor () -> Bool
) async throws {
    var waited = 0
    while !condition() {
        if waited >= timeoutMs {
            Issue.record("condition timed out after \(timeoutMs) ms")
            break
        }
        try await Task.sleep(for: .milliseconds(25))
        waited += 25
    }
    #expect(condition())
}
