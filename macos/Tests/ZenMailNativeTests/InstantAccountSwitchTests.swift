// SPDX-License-Identifier: MIT
//
// This file contains executable tests for instant account switching. Switching
// to an account whose mailbox is already warm must paint that account's rows
// and Dock badge in the same main-actor turn, never an empty list or a 0 badge,
// while reads that depend on the engine's active account wait for the engine
// switch so they can never publish the other account's rows.

import Foundation
import Synchronization
import Testing
@testable import ZenMailNative

/// Two-account engine whose unscoped reads follow `active`, like the native
/// engine's persisted active account. A switch can be held open.
private final class TwoAccountEngine: ZenMailEngine, @unchecked Sendable {
    let all = [
        Account(id: "acc-1", email: "one@swiftmail.example", displayName: "One", avatarColor: "#111111"),
        Account(id: "acc-2", email: "two@swiftmail.example", displayName: "Two", avatarColor: "#222222"),
    ]
    private struct State {
        var active = "acc-1"
        var inboxes: [String: [MailThread]] = [:]
        var pageReads = 0
        var switched: [String] = []
        var failSwitch = false
        var heldSwitch: CheckedContinuation<Void, Never>?
        var holdsSwitches = false
        var heldReads: [CheckedContinuation<Void, Never>] = []
        var holdsReads = false
    }
    private let state = Mutex(State())

    var active: String {
        get { state.withLock { $0.active } }
        set { state.withLock { $0.active = newValue } }
    }
    var pageReads: Int { state.withLock { $0.pageReads } }
    var switched: [String] { state.withLock { $0.switched } }
    var hasHeldSwitch: Bool { state.withLock { $0.heldSwitch != nil } }
    var hasHeldRead: Bool { state.withLock { !$0.heldReads.isEmpty } }

    func setInbox(_ threads: [MailThread], for accountID: String) {
        state.withLock { $0.inboxes[accountID] = threads }
    }
    func setFailSwitch(_ fails: Bool) { state.withLock { $0.failSwitch = fails } }
    func holdSwitches() { state.withLock { $0.holdsSwitches = true } }
    func holdReads() { state.withLock { $0.holdsReads = true } }
    func releaseSwitch() {
        let held = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.holdsSwitches = false
            defer { state.heldSwitch = nil }
            return state.heldSwitch
        }
        held?.resume()
    }
    func releaseRead() {
        let held = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.holdsReads = false
            defer { state.heldReads = [] }
            return state.heldReads
        }
        held.forEach { $0.resume() }
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        try await localThreadPage(in: mailbox, direction: .newest, limit: 50).threads
    }
    func threadPage(in mailbox: Mailbox, direction: MailThreadPageDirection, limit: Int) async throws -> MailThreadPage {
        try await localThreadPage(in: mailbox, direction: direction, limit: limit)
    }
    func localThreadPage(in mailbox: Mailbox, direction: MailThreadPageDirection, limit: Int) async throws -> MailThreadPage {
        // The account is read when the read starts, like a Core Data fetch.
        let (threads, holds) = state.withLock { state -> ([MailThread], Bool) in
            state.pageReads += 1
            return (mailbox == .inbox ? state.inboxes[state.active] ?? [] : [], state.holdsReads)
        }
        if holds {
            await withCheckedContinuation { continuation in
                state.withLock { $0.heldReads.append(continuation) }
            }
        }
        return MailThreadPage(threads: threads, hasMore: false)
    }
    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        state.withLock { state in
            mailbox == .inbox ? (state.inboxes[state.active] ?? []).filter(\.isUnread).count : 0
        }
    }
    var unreadThreadCountIsAuthoritative: Bool { true }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { all }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    func activeAccountID() async throws -> String? { active }
    func switchAccount(id: String) async throws {
        let holds = state.withLock { $0.holdsSwitches }
        if holds {
            await withCheckedContinuation { continuation in
                state.withLock { $0.heldSwitch = continuation }
            }
        }
        try state.withLock { state in
            if state.failSwitch { throw CancellationError() }
            state.switched.append(id)
            state.active = id
        }
    }
}

private func inboxThread(_ id: String, unread: Bool, minutesAgo: Double) -> MailThread {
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
        date: Date().addingTimeInterval(-minutesAgo * 60),
        labelIDs: ["INBOX"]
    )
}

private let firstInbox = [
    inboxThread("one-a", unread: true, minutesAgo: 1),
    inboxThread("one-b", unread: true, minutesAgo: 2),
    inboxThread("one-c", unread: false, minutesAgo: 3),
]
private let secondInbox = [
    inboxThread("two-a", unread: true, minutesAgo: 1),
    inboxThread("two-b", unread: false, minutesAgo: 2),
]

/// Yields until `condition` holds; fails instead of hanging.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< 2_000 {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

/// A store that has already shown both accounts' inboxes once.
@MainActor
private func warmStore(_ engine: TwoAccountEngine) async -> MailStore {
    engine.setInbox(firstInbox, for: "acc-1")
    engine.setInbox(secondInbox, for: "acc-2")
    let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example")
    await store.load(localOnly: true)
    engine.active = "acc-2"
    store.handleActiveAccountChange(id: "acc-2", email: "two@swiftmail.example")
    await store.load(localOnly: true)
    return store
}

@MainActor
@Test func switchingToAWarmAccountPaintsItsInboxInTheSameTurn() async {
    let engine = TwoAccountEngine()
    let store = await warmStore(engine)
    #expect(store.threads.map(\.id) == secondInbox.map(\.id))

    // The engine has not switched yet; the list must still show acc-1's rows.
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example", engineReady: false)

    #expect(store.threads.map(\.id) == firstInbox.map(\.id))
    #expect(store.selectedThreadID == "one-a")
    #expect(store.unreadInboxCount == 2)
}

@MainActor
@Test func warmAccountSwitchNeverPublishesAZeroBadge() async {
    let engine = TwoAccountEngine()
    let store = await warmStore(engine)
    var published: [Int] = []
    store.onUnreadInboxCountChanged = { published.append($0) }

    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example", engineReady: false)
    engine.active = "acc-1"
    store.engineAccountDidActivate("acc-1")
    #expect(await eventually { engine.pageReads >= 3 })
    await store.load(localOnly: true)

    #expect(!published.contains(0))
    #expect(published.last == 2)
}

@MainActor
@Test func readsWaitForTheEngineSwitchThenReconcileWithoutTheDebounce() async {
    let engine = TwoAccountEngine()
    let store = await warmStore(engine)
    let readsBeforeSwitch = engine.pageReads

    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example", engineReady: false)
    // A forced reload while the engine still points at acc-2 must not read.
    let reload = Task { @MainActor in await store.load(force: true) }
    for _ in 0 ..< 50 { await Task.yield() }
    #expect(engine.pageReads == readsBeforeSwitch)
    #expect(store.threads.map(\.id) == firstInbox.map(\.id))

    // Sync changed acc-1 while it was hidden; activation reconciles at once
    // (the store's 60 s debounce would otherwise hold the refresh).
    let changed = [inboxThread("one-new", unread: true, minutesAgo: 0)] + firstInbox
    engine.setInbox(changed, for: "acc-1")
    engine.active = "acc-1"
    store.engineAccountDidActivate("acc-1")
    await reload.value

    #expect(await eventually { store.threads.map(\.id) == changed.map(\.id) })
    #expect(store.unreadInboxCount == 3)
}

@MainActor
@Test func inFlightLoadForThePreviousAccountCannotOverwriteTheNewAccount() async {
    let engine = TwoAccountEngine()
    let store = await warmStore(engine)
    // Back on acc-1 with a slow read of acc-1 in flight.
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example", engineReady: false)
    engine.active = "acc-1"
    store.engineAccountDidActivate("acc-1")
    engine.holdReads()
    let staleLoad = Task { @MainActor in await store.load(force: true) }
    #expect(await eventually { engine.hasHeldRead })

    engine.active = "acc-2"
    store.handleActiveAccountChange(id: "acc-2", email: "two@swiftmail.example")
    engine.releaseRead()
    await staleLoad.value

    #expect(store.threads.map(\.id) == secondInbox.map(\.id))
}

@MainActor
@Test func switchingToAColdAccountLoadsItOnceTheEngineIsReady() async {
    let engine = TwoAccountEngine()
    engine.setInbox(firstInbox, for: "acc-1")
    engine.setInbox(secondInbox, for: "acc-2")
    let store = makeTestMailStore(engine: engine, reloadDebounce: 60)
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example")
    await store.load(localOnly: true)

    store.handleActiveAccountChange(id: "acc-2", email: "two@swiftmail.example", engineReady: false)
    #expect(store.threads.isEmpty)
    #expect(store.unreadInboxCount == 0)

    engine.active = "acc-2"
    store.engineAccountDidActivate("acc-2")

    #expect(await eventually { store.threads.map(\.id) == secondInbox.map(\.id) })
}

@MainActor
@Test func removedAccountsDoNotRepaintFromTheirParkedCache() async {
    let engine = TwoAccountEngine()
    let store = await warmStore(engine)
    store.reconcileKnownAccounts(["acc-2"])
    engine.setInbox([], for: "acc-1")

    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example", engineReady: false)

    #expect(store.threads.isEmpty)
}

@MainActor
@Test func authFlipsTheVisibleAccountBeforeTheEngineConfirms() async {
    let engine = TwoAccountEngine()
    let auth = AuthState(engine: engine, startsEngineAutomatically: false)
    await auth.refresh()
    #expect(auth.engineAccountID == "acc-1")
    engine.holdSwitches()

    let switching = Task { @MainActor in await auth.switchAccount(to: auth.accounts[1]) }
    #expect(await eventually { engine.hasHeldSwitch })
    #expect(auth.activeAccountID == "acc-2")
    #expect(auth.engineAccountID == "acc-1")

    engine.releaseSwitch()
    await switching.value
    #expect(auth.engineAccountID == "acc-2")
    #expect(engine.switched == ["acc-2"])
}

@MainActor
@Test func failedEngineSwitchRevertsTheVisibleAccount() async {
    let engine = TwoAccountEngine()
    let auth = AuthState(engine: engine, startsEngineAutomatically: false)
    await auth.refresh()
    engine.setFailSwitch(true)

    await auth.switchAccount(to: auth.accounts[1])

    #expect(auth.activeAccountID == "acc-1")
    #expect(auth.engineAccountID == "acc-1")
    #expect(auth.lastError != nil)
}

@MainActor
@Test func rapidSwitchesLeaveTheEngineOnTheLastChoice() async {
    let engine = TwoAccountEngine()
    let auth = AuthState(engine: engine, startsEngineAutomatically: false)
    await auth.refresh()
    engine.holdSwitches()

    let toSecond = Task { @MainActor in await auth.switchAccount(to: auth.accounts[1]) }
    #expect(await eventually { engine.hasHeldSwitch })
    let backToFirst = Task { @MainActor in await auth.switchAccount(to: auth.accounts[0]) }
    #expect(await eventually { auth.activeAccountID == "acc-1" })
    engine.releaseSwitch()
    await toSecond.value
    await backToFirst.value

    #expect(engine.switched == ["acc-2", "acc-1"])
    #expect(engine.active == "acc-1")
    #expect(auth.activeAccountID == "acc-1")
    #expect(auth.engineAccountID == "acc-1")
}
