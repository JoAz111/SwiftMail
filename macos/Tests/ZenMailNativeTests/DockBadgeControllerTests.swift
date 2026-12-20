// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Dock Badge Controller Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Dock badge controller")
struct DockBadgeControllerTests {
    @Test func badgeShowsUnreadCountAndClearsAtZero() {
        let badge = RecordingDockBadge()
        let controller = DockBadgeController(badge: badge)

        controller.update(unreadCount: 3)
        controller.update(unreadCount: 0)

        #expect(badge.labels == ["3", nil])
    }

    @MainActor
    @Test func unreadInboxHookPublishesPostReloadCount() async throws {
        let initialThread = makeThread(id: "thread-1", isUnread: false)
        let reloadedThread = makeThread(id: "thread-1", isUnread: true)
        let engine = ReloadingInboxEngine(inboxThreads: [initialThread])
        let store = makeTestMailStore(engine: engine)
        var counts: [Int] = []

        store.onUnreadInboxCountChanged = { counts.append($0) }

        await store.load(force: true)
        #expect(counts == [0])

        engine.inboxThreads = [reloadedThread]
        store.handleEngineEvent(EngineEvent(
            kind: .emailUpdated,
            accountID: "test-account",
            threadID: "thread-1",
            newCount: nil
        ))

        try await waitUntil { counts == [0, 1] }
        #expect(store.unreadInboxCount == 1)
    }

    @MainActor
    @Test func authoritativeUnreadCountDrivesTheBadgeBeyondTheCachedInboxPage() async {
        let cachedThreads = (0..<50).map { makeThread(id: "thread-\($0)", isUnread: true) }
        let engine = ReloadingInboxEngine(
            inboxThreads: cachedThreads,
            authoritativeUnreadCount: 137
        )
        let store = makeTestMailStore(engine: engine)
        var counts: [Int] = []
        store.onUnreadInboxCountChanged = { counts.append($0) }

        await store.load(force: true)

        #expect(store.threads.count == 50)
        #expect(store.unreadInboxCount == 137)
        #expect(counts.last == 137)
    }

    @MainActor
    @Test func unchangedForcedReloadDoesNotRepublishTheSameBadge() async {
        let thread = makeThread(id: "thread-1", isUnread: true)
        let engine = ReloadingInboxEngine(inboxThreads: [thread])
        let store = makeTestMailStore(engine: engine)
        var counts: [Int] = []

        store.onUnreadInboxCountChanged = { counts.append($0) }
        await store.load(force: true)
        await store.load(force: true)

        #expect(
            counts == [1],
            "An unchanged background refresh must not repeatedly redraw the Dock badge"
        )
    }

    @MainActor
    @Test func accountHandoffClearsTheOldAccountsBadgeSynchronously() async {
        let thread = makeThread(id: "thread-1", isUnread: true)
        let engine = ReloadingInboxEngine(inboxThreads: [thread])
        let store = makeTestMailStore(engine: engine)
        var counts: [Int] = []

        store.onUnreadInboxCountChanged = { counts.append($0) }
        await store.load(force: true)
        store.handleActiveAccountChange(id: "account-b", email: "b@example.com")

        #expect(
            counts == [1, 0],
            "Switching accounts must remove the previous account's unread badge before the new inbox loads"
        )
    }

    @MainActor
    @Test func optimisticArchiveUpdatesBadgeBeforeBackendCompletionAndRollbackRestoresIt() async {
        let thread = makeThread(id: "thread-1", isUnread: true)
        let engine = ReloadingInboxEngine(inboxThreads: [thread])
        engine.failArchive = true
        let store = makeTestMailStore(engine: engine)
        var counts: [Int] = []

        store.onUnreadInboxCountChanged = { counts.append($0) }
        await store.load(force: true)
        counts.removeAll()

        let archive = store.archiveThread(id: thread.id)
        #expect(counts == [0], "The Dock badge must follow the optimistic row removal synchronously")

        _ = await archive.value
        #expect(counts == [0, 1], "A rejected removal must restore the badge with the row")
        #expect(store.unreadInboxCount == 1)
    }

    @MainActor
    @Test func rapidReadThenUnreadPublishesEffectiveOptimisticAndRollbackCounts() async {
        let thread = makeThread(id: "thread-1", isUnread: true)
        let engine = ReloadingInboxEngine(inboxThreads: [thread])
        engine.failMarkUnread = true
        let store = makeTestMailStore(engine: engine)
        var counts: [Int] = []

        store.onUnreadInboxCountChanged = { counts.append($0) }
        await store.load(force: true)
        counts.removeAll()

        let read = store.markThreadRead(id: thread.id)
        let unread = store.markThreadUnread(id: thread.id)
        #expect(
            counts == [0, 1],
            "Each rapid inverse action must update the Dock from its current optimistic projection"
        )

        _ = await read.value
        _ = await unread.value
        #expect(
            counts == [0, 1, 0],
            "When only the first transition succeeds, rollback must publish that settled state"
        )
        #expect(store.unreadInboxCount == 0)
    }
}

private final class RecordingDockBadge: DockBadging, @unchecked Sendable {
    var labels: [String?] = []

    func setBadgeLabel(_ label: String?) {
        labels.append(label)
    }
}

private final class ReloadingInboxEngine: ZenMailEngine, @unchecked Sendable {
    var inboxThreads: [MailThread]
    var authoritativeUnreadCount: Int?
    var failArchive = false
    var failMarkUnread = false
    var unreadThreadCountIsAuthoritative: Bool {
        authoritativeUnreadCount != nil
    }

    init(inboxThreads: [MailThread], authoritativeUnreadCount: Int? = nil) {
        self.inboxThreads = inboxThreads
        self.authoritativeUnreadCount = authoritativeUnreadCount
    }

    func start() async throws {}

    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        mailbox == .inbox ? inboxThreads : []
    }

    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        if mailbox == .inbox, let authoritativeUnreadCount {
            return authoritativeUnreadCount
        }
        return try await threads(in: mailbox).lazy.filter(\.isUnread).count
    }

    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {
        if failArchive { throw TestError.mutationFailed }
    }
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {
        if failMarkUnread { throw TestError.mutationFailed }
    }
    func startOAuth() async throws -> OAuthRequest { throw TestError.unimplemented }
    func finishOAuth(callbackURL: String) async throws -> Account { throw TestError.unimplemented }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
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

private func makeThread(id: String, isUnread: Bool) -> MailThread {
    MailThread(
        id: id,
        sender: "Sender",
        senderEmail: "sender@example.com",
        subject: "Subject",
        snippet: "Snippet",
        dateLabel: "Now",
        categories: [],
        avatarText: "S",
        isUnread: isUnread,
        bodyPreview: "Body",
        bodyHTML: "<p>Body</p>",
        date: Date(timeIntervalSince1970: 1)
    )
}

private enum TestError: Error {
    case unimplemented
    case mutationFailed
}
