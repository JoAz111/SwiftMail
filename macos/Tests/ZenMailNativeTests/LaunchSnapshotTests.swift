// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the launch snapshot. A returning
// user's first mailbox frame must come from one `.userInitiated` read seeded
// into the stores synchronously, and the launch chain that follows must
// reconcile without clearing or re-reading what was seeded.

import Foundation
import Synchronization
import Testing
@testable import ZenMailNative

/// Local-store engine that records how often, and at what priority, the
/// launch path reads it.
private final class LaunchEngine: ZenMailEngine, @unchecked Sendable {
    private struct State {
        var accounts: [Account] = []
        var active: String?
        var onboardingCompleted = false
        var inbox: [MailThread] = []
        var pageReads = 0
        var readPriorities: [TaskPriority] = []
    }
    private let state = Mutex(State())

    var pageReads: Int { state.withLock { $0.pageReads } }
    var readPriorities: [TaskPriority] { state.withLock { $0.readPriorities } }
    func configure(accounts: [Account], active: String?, onboardingCompleted: Bool, inbox: [MailThread]) {
        state.withLock {
            $0.accounts = accounts
            $0.active = active
            $0.onboardingCompleted = onboardingCompleted
            $0.inbox = inbox
        }
    }

    private func recordRead() {
        let priority = Task.currentPriority
        state.withLock { $0.readPriorities.append(priority) }
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        try await localThreadPage(in: mailbox, direction: .newest, limit: 50).threads
    }
    func threadPage(in mailbox: Mailbox, direction: MailThreadPageDirection, limit: Int) async throws -> MailThreadPage {
        try await localThreadPage(in: mailbox, direction: direction, limit: limit)
    }
    func localThreadPage(in mailbox: Mailbox, direction: MailThreadPageDirection, limit: Int) async throws -> MailThreadPage {
        recordRead()
        let threads = state.withLock { state -> [MailThread] in
            state.pageReads += 1
            return mailbox == .inbox ? state.inbox : []
        }
        return MailThreadPage(threads: threads, hasMore: false)
    }
    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        state.withLock { $0.inbox.filter(\.isUnread).count }
    }
    var unreadThreadCountIsAuthoritative: Bool { true }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] {
        recordRead()
        return state.withLock { $0.accounts }
    }
    func activeAccountID() async throws -> String? { state.withLock { $0.active } }
    func metaValue(key: String) async throws -> String? {
        key == "onboarding_completed" && state.withLock({ $0.onboardingCompleted }) ? "1" : nil
    }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}

private let returningAccount = Account(
    id: "acc-1",
    email: "one@swiftmail.example",
    displayName: "One",
    avatarColor: "#111111"
)

private func launchThread(_ id: String, unread: Bool) -> MailThread {
    MailThread(
        id: id,
        sender: "Sender",
        senderEmail: "sender@example.com",
        subject: id,
        snippet: "",
        dateLabel: "",
        categories: [],
        avatarText: "S",
        isUnread: unread,
        bodyPreview: "",
        bodyHTML: "",
        date: Date().addingTimeInterval(-60),
        labelIDs: ["INBOX"]
    )
}

private let launchInbox = [launchThread("a", unread: true), launchThread("b", unread: false)]

@MainActor
private func launchStores(_ engine: LaunchEngine) -> (AuthState, SettingsStore, MailStore) {
    (
        AuthState(engine: engine, startsEngineAutomatically: false),
        SettingsStore(engine: engine),
        MailStore(engine: engine, operations: UIRecordingExecutor(), reloadDebounce: 0.01)
    )
}

@MainActor
private func stage(_ settings: SettingsStore, _ auth: AuthState) -> LaunchFlowStage {
    LaunchFlowStage.resolve(
        onboardingLoaded: settings.onboardingLoaded,
        onboardingCompleted: settings.onboardingCompleted,
        tutorialActive: false,
        signedIn: auth.isSignedIn
    )
}

@Test func launchSnapshotReadsAtUserInitiatedPriority() async throws {
    let engine = LaunchEngine()
    engine.configure(accounts: [returningAccount], active: "acc-1", onboardingCompleted: true, inbox: launchInbox)

    let snapshot = try #require(await Task(priority: .utility) {
        await LaunchSnapshot.read(from: engine)
    }.value)

    #expect(snapshot.inbox.threads.map(\.id) == ["a", "b"])
    #expect(snapshot.unreadInboxCount == 1)
    #expect(!engine.readPriorities.isEmpty)
    #expect(engine.readPriorities.allSatisfy { $0 >= .userInitiated })
}

@MainActor
@Test func seededLaunchShowsTheInboxBeforeAnyAsyncStep() async throws {
    let engine = LaunchEngine()
    engine.configure(accounts: [returningAccount], active: "acc-1", onboardingCompleted: true, inbox: launchInbox)
    let snapshot = try #require(await LaunchSnapshot.read(from: engine))
    let (auth, settings, store) = launchStores(engine)

    snapshot.apply(auth: auth, settings: settings, store: store)

    // No await between apply and these reads: this is the next frame.
    #expect(stage(settings, auth) == .mailbox)
    #expect(store.threads.map(\.id) == ["a", "b"])
    #expect(store.selectedThreadID == "a")
    #expect(store.unreadInboxCount == 1)
    #expect(auth.activeAccountID == "acc-1")
    #expect(auth.engineAccountID == "acc-1")
}

@MainActor
@Test func launchChainAfterTheSeedNeitherClearsNorReloads() async throws {
    let engine = LaunchEngine()
    engine.configure(accounts: [returningAccount], active: "acc-1", onboardingCompleted: true, inbox: launchInbox)
    let snapshot = try #require(await LaunchSnapshot.read(from: engine))
    let (auth, settings, store) = launchStores(engine)
    var published: [Int] = []
    store.onUnreadInboxCountChanged = { published.append($0) }
    snapshot.apply(auth: auth, settings: settings, store: store)
    let readsAfterSeed = engine.pageReads

    // The existing launch chain, as ContentView/App run it.
    store.handleActiveAccountChange(
        id: auth.activeAccountID,
        email: auth.activeAccount?.email,
        engineReady: auth.engineAccountID == auth.activeAccountID
    )
    await auth.refresh()
    await settings.loadOnboarding()
    await store.load(localOnly: true)
    try await Task.sleep(for: .milliseconds(80))

    #expect(store.threads.map(\.id) == ["a", "b"])
    #expect(engine.pageReads == readsAfterSeed)
    #expect(!published.contains(0))
}

@MainActor
@Test func newUserWithoutAccountsStillGetsTheFirstRunFlow() async throws {
    let engine = LaunchEngine()
    let snapshot = try #require(await LaunchSnapshot.read(from: engine))
    let (auth, settings, store) = launchStores(engine)

    snapshot.apply(auth: auth, settings: settings, store: store)

    #expect(snapshot.accounts.isEmpty)
    #expect(engine.pageReads == 0)
    #expect(settings.shouldShowOnboarding)
    #expect(stage(settings, auth) == .gmailConnection)
    #expect(store.visibleAccountID == nil)
    #expect(store.threads.isEmpty)
}

@MainActor
@Test func signedInUserWhoNeverFinishedOnboardingResumesIt() async throws {
    let engine = LaunchEngine()
    engine.configure(accounts: [returningAccount], active: "acc-1", onboardingCompleted: false, inbox: launchInbox)
    let snapshot = try #require(await LaunchSnapshot.read(from: engine))
    let (auth, settings, store) = launchStores(engine)

    snapshot.apply(auth: auth, settings: settings, store: store)

    #expect(stage(settings, auth) == .onboarding)
}

@MainActor
@Test func reconciliationPublishesDataThatChangedAfterTheSnapshot() async throws {
    let engine = LaunchEngine()
    engine.configure(accounts: [returningAccount], active: "acc-1", onboardingCompleted: true, inbox: launchInbox)
    let snapshot = try #require(await LaunchSnapshot.read(from: engine))
    let (auth, settings, store) = launchStores(engine)
    snapshot.apply(auth: auth, settings: settings, store: store)

    let second = Account(id: "acc-2", email: "two@swiftmail.example", displayName: nil, avatarColor: "#222222")
    let fresh = [launchThread("new", unread: true)] + launchInbox
    engine.configure(accounts: [returningAccount, second], active: "acc-1", onboardingCompleted: true, inbox: fresh)
    await auth.refresh()
    #expect(auth.accounts.map(\.id) == ["acc-1", "acc-2"])
    #expect(auth.activeAccountID == "acc-1")

    // The first sync event after launch refreshes the seeded window.
    await store.load(force: true)
    #expect(store.threads.map(\.id) == ["new", "a", "b"])
}

@MainActor
@Test func seedIsIgnoredOnceAStoreAlreadyShowsAnAccount() async throws {
    let engine = LaunchEngine()
    engine.configure(accounts: [returningAccount], active: "acc-1", onboardingCompleted: true, inbox: launchInbox)
    let (_, _, store) = launchStores(engine)
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example")
    await store.load(force: true)
    let stale = LaunchSnapshot(
        accounts: [returningAccount],
        activeAccountID: "acc-1",
        onboardingCompleted: true,
        inbox: MailThreadPage(threads: [], hasMore: false),
        unreadInboxCount: 0
    )

    store.seedLaunchInbox(accountID: "acc-1", email: "one@swiftmail.example", page: stale.inbox, unreadInboxCount: 0)

    #expect(store.threads.map(\.id) == ["a", "b"])
}
