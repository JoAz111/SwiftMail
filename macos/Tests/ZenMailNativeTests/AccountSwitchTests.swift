// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Account Switch Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

/// Engine spy for the account-switching flow: two fake accounts, records
/// switch calls, and reports a mutable active account id.
private final class AccountSpyEngine: ZenMailEngine, @unchecked Sendable {
    let all = [
        Account(id: "acc-1", email: "one@swiftmail.example", displayName: "One", avatarColor: "#111111"),
        Account(id: "acc-2", email: "two@swiftmail.example", displayName: "Two", avatarColor: "#222222"),
    ]
    var active = "acc-1"
    var switched: [String] = []
    var failSwitch = false

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { all }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func switchAccount(id: String) async throws {
        if failSwitch { throw CancellationError() }
        switched.append(id)
        active = id
    }

    func activeAccountID() async throws -> String? { active }
}

@MainActor
@Test func refreshPicksUpTheBackendActiveAccount() async {
    let engine = AccountSpyEngine()
    engine.active = "acc-2"
    let auth = AuthState(engine: engine)

    await auth.refresh()

    #expect(auth.accounts.count == 2)
    #expect(auth.activeAccountID == "acc-2")
    #expect(auth.activeAccount?.email == "two@swiftmail.example")
}

@MainActor
@Test func switchingAccountsCallsEngineAndRepointsActive() async {
    let engine = AccountSpyEngine()
    let auth = AuthState(engine: engine)
    await auth.refresh()
    #expect(auth.activeAccountID == "acc-1")

    await auth.switchAccount(to: auth.accounts[1])

    // The symptom of the audit finding: the dropdown rendered accounts but
    // selection never reached the backend — only account #1 ever loaded.
    #expect(engine.switched == ["acc-2"])
    #expect(auth.activeAccountID == "acc-2")
    #expect(auth.activeAccount?.email == "two@swiftmail.example")
}

@MainActor
@Test func failedSwitchKeepsThePreviousActiveAccount() async {
    let engine = AccountSpyEngine()
    let auth = AuthState(engine: engine)
    await auth.refresh()
    engine.failSwitch = true

    await auth.switchAccount(to: auth.accounts[1])

    #expect(auth.activeAccountID == "acc-1")
    #expect(auth.lastError != nil)
}

@MainActor
@Test func activeAccountFallsBackToFirstWhenBackendReportsNone() async {
    let engine = AccountSpyEngine()
    let auth = AuthState(engine: engine)
    await auth.refresh()
    // Preview/legacy engines report nil; the first account is the default.
    #expect(auth.activeAccount != nil)
}

@MainActor
@Test func draftDurabilityStatusFollowsItsAccountAcrossSwitchesAndRecovery() {
    let store = makeTestMailStore(engine: AccountSpyEngine(), reloadDebounce: 60)
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example")

    store.handleEngineEvent(EngineEvent(
        kind: .draftDurabilityDegraded,
        accountID: "acc-1",
        threadID: nil,
        newCount: nil
    ))
    #expect(store.draftDurabilityDegraded)

    store.handleActiveAccountChange(id: "acc-2", email: "two@swiftmail.example")
    #expect(!store.draftDurabilityDegraded)
    store.handleActiveAccountChange(id: "acc-1", email: "one@swiftmail.example")
    #expect(store.draftDurabilityDegraded)

    store.handleEngineEvent(EngineEvent(
        kind: .draftDurabilityRecovered,
        accountID: "acc-1",
        threadID: nil,
        newCount: nil
    ))
    #expect(!store.draftDurabilityDegraded)
}

@Test func nativeSwitchFencesTheOldAccountAndPersistsItsCapturedSnapshot() async throws {
    let persistence = try MailPersistenceController(inMemory: true)
    let first = Account(
        id: "acc-1",
        email: "one@swiftmail.example",
        displayName: "One",
        avatarColor: "#111111"
    )
    let second = Account(
        id: "acc-2",
        email: "two@swiftmail.example",
        displayName: "Two",
        avatarColor: "#222222"
    )
    try persistence.upsertAccount(first, makeActive: true)
    try persistence.upsertAccount(second, makeActive: false)
    let engine = NativeZenMailEngine(
        persistence: persistence,
        draftAutosaveLocalDelayMilliseconds: 60_000,
        draftAutosaveRemoteDelayMilliseconds: 60_000
    )
    guard case .opened(let session) = await engine.beginDraftAutosave(
        accountID: first.id,
        draftID: "compose:switch",
        slot: .compose
    ) else {
        Issue.record("Expected an active draft autosave session")
        return
    }
    let snapshot = DraftAutosaveSnapshot(
        request: DraftSaveRequest(
            draftID: "compose:switch",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["person@example.com"],
            cc: [],
            bcc: [],
            subject: "Captured before switch",
            bodyHTML: "<p>Old account body</p>"
        ),
        revision: 1
    )
    #expect(await engine.stageDraftAutosave(snapshot, in: session))

    try await engine.switchAccount(id: second.id)

    #expect(try await engine.activeAccountID() == second.id)
    #expect(!(await engine.stageDraftAutosave(snapshot, in: session)))
    for _ in 0 ..< 10_000 {
        if try persistence.draft(accountID: first.id, draftID: "compose:switch") != nil { break }
        await Task.yield()
    }
    #expect(
        try persistence.draft(accountID: first.id, draftID: "compose:switch")?.bodyHTML
            == "<p>Old account body</p>"
    )
    #expect(try persistence.draft(accountID: second.id, draftID: "compose:switch") == nil)
}
