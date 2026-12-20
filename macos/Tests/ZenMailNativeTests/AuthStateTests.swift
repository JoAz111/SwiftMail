// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Auth State Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@MainActor
@Test func signedOutWhenNoAccounts() async {
    struct EmptyEngine: ZenMailEngine {
        func start() async throws {}
        func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
        func messages(threadID: String) async throws -> [MailMessage] { [] }
        func archive(threadID: String) async throws {}
        func markRead(threadID: String) async throws {}
        func markUnread(threadID: String) async throws {}
        func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
        func finishOAuth(callbackURL: String) async throws -> Account { Account(id: "", email: "", displayName: nil, avatarColor: "") }
        func accounts() async throws -> [Account] { [] }
        func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    }
    let auth = AuthState(engine: EmptyEngine())
    await auth.refresh()
    #expect(auth.isSignedIn == false)
}

@MainActor
@Test func signedInWhenPreviewAccountPresent() async {
    let auth = AuthState(engine: PreviewZenMailEngine())
    await auth.refresh()
    #expect(auth.isSignedIn == true)
}

/// Records `start()` calls so tests can assert sync-startup wiring.
private final class StartRecordingEngine: ZenMailEngine, @unchecked Sendable {
    nonisolated(unsafe) var startCalls = 0
    nonisolated(unsafe) var storedAccounts: [Account] = []
    nonisolated(unsafe) var oauthRequest = OAuthRequest(authURL: "https://accounts.example.test", callbackScheme: "zenmail")
    nonisolated(unsafe) var finishedAccount = Account(id: "", email: "", displayName: nil, avatarColor: "")
    nonisolated(unsafe) var startOAuthCalls = 0
    nonisolated(unsafe) var finishOAuthCalls = 0
    nonisolated(unsafe) var finishReconnectOAuthCalls = 0
    nonisolated(unsafe) var finishReconnectOAuthError: ZenMailEngineReconnectError?
    nonisolated(unsafe) var resumedAccountIDs: [Account.ID] = []
    nonisolated(unsafe) var removalResult: AccountRemovalResult?
    nonisolated(unsafe) var removalCalls: [Account.ID] = []
    nonisolated(unsafe) var removalError: Error?
    nonisolated(unsafe) var removalHook: (@MainActor () async -> Void)?
    nonisolated(unsafe) var resumeHook: (@MainActor (Account.ID) -> Void)?
    nonisolated(unsafe) var startHook: (@MainActor () async -> Void)?

    func start() async throws {
        startCalls += 1
        if let startHook { await startHook() }
    }
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { startOAuthCalls += 1; return oauthRequest }
    func finishOAuth(callbackURL: String) async throws -> Account { finishOAuthCalls += 1; return finishedAccount }
    func finishReconnectOAuth(callbackURL: String, expectedAccountID: Account.ID) async throws -> Account {
        finishReconnectOAuthCalls += 1
        if let finishReconnectOAuthError { throw finishReconnectOAuthError }
        return finishedAccount
    }
    func accounts() async throws -> [Account] { storedAccounts }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
    func resumeSync(accountID: Account.ID) async throws {
        resumedAccountIDs.append(accountID)
        await MainActor.run { resumeHook?(accountID) }
    }
    func removeAccount(id: Account.ID) async throws -> AccountRemovalResult {
        removalCalls.append(id)
        if let removalHook { await removalHook() }
        if let removalError { throw removalError }
        return removalResult ?? .init(accounts: storedAccounts, activeAccountID: storedAccounts.first?.id, removed: false)
    }
}

@MainActor
@Test func refreshStartsEngineWhenSignedIn() async {
    // Regression: the native shell used to never start background sync, so the
    // inbox only ever showed stale DB rows and queued archives never flushed.
    let engine = StartRecordingEngine()
    engine.storedAccounts = [Account(id: "a1", email: "me@swiftmail.example", displayName: nil, avatarColor: "#505058")]
    let auth = AuthState(engine: engine)
    await auth.refresh()
    #expect(engine.startCalls == 1)
}

@MainActor
@Test func refreshDoesNotStartEngineWhenSignedOut() async {
    let engine = StartRecordingEngine()
    let auth = AuthState(engine: engine)
    await auth.refresh()
    #expect(engine.startCalls == 0)
}

@MainActor
@Test func deferredStartupWaitsForExplicitPostPermissionStart() async {
    let engine = StartRecordingEngine()
    engine.storedAccounts = [Account(
        id: "a1", email: "me@swiftmail.example", displayName: nil, avatarColor: "#505058"
    )]
    let auth = AuthState(engine: engine, startsEngineAutomatically: false)

    await auth.refresh()
    #expect(engine.startCalls == 0)

    await auth.startEngineIfSignedIn()
    #expect(engine.startCalls == 1)
}

@MainActor
@Test func concurrentStartupRequestsShareOneEngineStart() async {
    let engine = StartRecordingEngine()
    engine.storedAccounts = [Account(
        id: "a1", email: "me@swiftmail.example", displayName: nil, avatarColor: "#505058"
    )]
    let gate = AuthTestGate()
    engine.startHook = { await gate.wait() }
    let auth = AuthState(engine: engine, startsEngineAutomatically: false)
    await auth.refresh()

    let first = Task { await auth.startEngineIfSignedIn() }
    await gate.waitUntilEntered()
    let second = Task { await auth.startEngineIfSignedIn() }
    await Task.yield()

    #expect(engine.startCalls == 1)
    await gate.open()
    await first.value
    await second.value
    await auth.startEngineIfSignedIn()
    #expect(engine.startCalls == 1)
}

@MainActor
@Test func reauthEventsRetainOnlyKnownAccountIDsAndDeduplicate() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    let auth = AuthState(engine: engine)
    await auth.refresh()

    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: "unknown", threadID: nil, newCount: nil))
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: nil, threadID: nil, newCount: nil))

    #expect(auth.reauthNeeded == [account.id])
}

@MainActor
@Test func reauthAccountsRemainInStableAccountOrder() async {
    let engine = StartRecordingEngine()
    let accounts = [
        Account(id: "b1", email: "b@example.com", displayName: nil, avatarColor: "#505058"),
        Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058"),
    ]
    engine.storedAccounts = accounts
    let auth = AuthState(engine: engine)
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: "a1", threadID: nil, newCount: nil))
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: "b1", threadID: nil, newCount: nil))

    #expect(auth.reauthAccounts.map(\.id) == accounts.map(\.id))
}

@MainActor
@Test func successfulReconnectClearsOnlyTheMatchingAccountAndResumesIt() async {
    let engine = StartRecordingEngine()
    let accountA = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    let accountB = Account(id: "b1", email: "b@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [accountA, accountB]
    engine.finishedAccount = accountA
    let auth = AuthState(engine: engine, authenticate: { _, _ in URL(string: "zenmail:/oauth2redirect?code=ok")! })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: accountA.id, threadID: nil, newCount: nil))
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: accountB.id, threadID: nil, newCount: nil))

    await auth.reconnect(account: accountA)

    #expect(auth.reauthNeeded == [accountB.id])
    #expect(engine.startOAuthCalls == 1)
    #expect(engine.finishReconnectOAuthCalls == 1)
    #expect(engine.resumedAccountIDs == [accountA.id])
    #expect(auth.lastError == nil)
}

@MainActor
@Test func immediateRepeatedReauthDuringTargetedSyncRemainsFlagged() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.finishedAccount = account
    let auth = AuthState(engine: engine, authenticate: { _, _ in URL(string: "zenmail:/oauth2redirect?code=ok")! })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))
    engine.resumeHook = { accountID in
        auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: accountID, threadID: nil, newCount: nil))
    }

    await auth.reconnect(account: account)

    #expect(auth.reauthNeeded == [account.id])
}

@MainActor
@Test func reconnectMismatchStaysFlaggedAndNeverResumes() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.finishedAccount = Account(id: "different", email: account.email, displayName: nil, avatarColor: "#505058")
    let auth = AuthState(engine: engine, authenticate: { _, _ in URL(string: "zenmail:/oauth2redirect?code=ok")! })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))

    await auth.reconnect(account: account)

    #expect(auth.reauthNeeded == [account.id])
    #expect(engine.resumedAccountIDs.isEmpty)
    #expect(auth.lastError == "The reconnected account did not match. Try again.")
    #expect(auth.lastError?.contains(account.email) == false)
}

@MainActor
@Test func engineReportedReconnectMismatchUsesSafePresentationWithoutOAuthCoupling() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.finishReconnectOAuthError = .accountMismatch
    let auth = AuthState(engine: engine, authenticate: { _, _ in URL(string: "zenmail:/oauth2redirect?code=ok")! })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))

    await auth.reconnect(account: account)

    #expect(auth.reauthNeeded == [account.id])
    #expect(engine.resumedAccountIDs.isEmpty)
    #expect(auth.lastError == "The reconnected account did not match. Try again.")
    #expect(auth.lastError?.contains(account.email) == false)
}

@MainActor
@Test func defaultReconnectImplementationReportsTypedUnavailable() async {
    let engine = PreviewZenMailEngine()

    await #expect(throws: ZenMailEngineReconnectError.unavailable) {
        _ = try await engine.finishReconnectOAuth(callbackURL: "zenmail:/oauth2redirect", expectedAccountID: "a1")
    }
}

@MainActor
@Test func reconnectCancellationLeavesFlagWithoutAnError() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    let auth = AuthState(engine: engine, authenticate: { _, _ in throw CancellationError() })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))

    await auth.reconnect(account: account)

    #expect(auth.reauthNeeded == [account.id])
    #expect(auth.lastError == nil)
    #expect(engine.finishReconnectOAuthCalls == 0)
    #expect(engine.resumedAccountIDs.isEmpty)
}

@MainActor
@Test func duplicateReconnectRequestsShareOneInteractiveFlow() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.finishedAccount = account
    let gate = AuthTestGate()
    let auth = AuthState(engine: engine, authenticate: { _, _ in
        await gate.wait()
        return URL(string: "zenmail:/oauth2redirect?code=ok")!
    })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))

    let first = Task { await auth.reconnect(account: account) }
    await gate.waitUntilEntered()
    let duplicate = Task { await auth.reconnect(account: account) }
    await Task.yield()
    #expect(engine.startOAuthCalls == 1)
    await gate.open()
    await first.value
    await duplicate.value

    #expect(engine.startOAuthCalls == 1)
    #expect(engine.resumedAccountIDs == [account.id])
}

@MainActor
@Test func reconnectsForDifferentAccountsCannotOverlap() async {
    let engine = StartRecordingEngine()
    let accountA = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    let accountB = Account(id: "b1", email: "b@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [accountA, accountB]
    engine.finishedAccount = accountA
    let gate = AuthTestGate()
    let auth = AuthState(engine: engine, authenticate: { _, _ in
        await gate.wait()
        return URL(string: "zenmail:/oauth2redirect?code=ok")!
    })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: accountA.id, threadID: nil, newCount: nil))
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: accountB.id, threadID: nil, newCount: nil))

    let first = Task { await auth.reconnect(account: accountA) }
    await gate.waitUntilEntered()
    let second = Task { await auth.reconnect(account: accountB) }
    await Task.yield()

    #expect(engine.startOAuthCalls == 1)
    await gate.open()
    await first.value
    await second.value
    #expect(auth.reauthNeeded.contains(accountB.id))
}

@MainActor
@Test func addAccountSignInCannotOverlapReconnect() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a1", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.finishedAccount = account
    let gate = AuthTestGate()
    let auth = AuthState(engine: engine, authenticate: { _, _ in
        await gate.wait()
        return URL(string: "zenmail:/oauth2redirect?code=ok")!
    })
    await auth.refresh()
    auth.handleEngineEvent(EngineEvent(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))

    let reconnect = Task { await auth.reconnect(account: account) }
    await gate.waitUntilEntered()
    let signIn = Task { await auth.signIn() }
    await Task.yield()

    #expect(engine.startOAuthCalls == 1)
    await gate.open()
    await reconnect.value
    _ = await signIn.value
    #expect(engine.finishOAuthCalls == 0)
    #expect(engine.finishReconnectOAuthCalls == 1)
}

@MainActor
@Test func removeAccountAppliesActiveHandoffAndClearsReauth() async {
    let engine = StartRecordingEngine()
    let a = Account(id: "a", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    let b = Account(id: "b", email: "b@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [a, b]
    engine.removalResult = .init(accounts: [b], activeAccountID: b.id, removed: true)
    let auth = AuthState(engine: engine)
    await auth.refresh()
    auth.handleEngineEvent(.init(kind: .reauthRequired, accountID: a.id, threadID: nil, newCount: nil))

    let accounts = await auth.removeAccount(id: a.id)

    #expect(accounts == [b])
    #expect(auth.activeAccountID == b.id)
    #expect(auth.reauthNeeded.isEmpty)
    #expect(engine.removalCalls == [a.id])
}

@MainActor
@Test func failedRemovalPreservesAuthStateAndUsesSafeCopy() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a", email: "private@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.removalError = CocoaError(.fileWriteUnknown)
    let auth = AuthState(engine: engine)
    await auth.refresh()

    #expect(await auth.removeAccount(id: account.id) == nil)
    #expect(auth.accounts == [account])
    #expect(auth.activeAccountID == account.id)
    #expect(auth.lastError == "Couldn’t remove this account. Try again.")
    #expect(!(auth.lastError?.contains(account.email) ?? true))
}

@MainActor
@Test func removalCannotOverlapAddOrReconnectOAuth() async {
    let engine = StartRecordingEngine()
    let account = Account(id: "a", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    engine.storedAccounts = [account]
    engine.removalResult = .init(accounts: [], activeAccountID: nil, removed: true)
    let gate = AuthTestGate()
    engine.removalHook = { await gate.wait() }
    let auth = AuthState(engine: engine)
    await auth.refresh()
    auth.handleEngineEvent(.init(kind: .reauthRequired, accountID: account.id, threadID: nil, newCount: nil))

    let removal = Task { await auth.removeAccount(id: account.id) }
    await gate.waitUntilEntered()
    #expect(await auth.addAccount() == false)
    await auth.reconnect(account: account)
    #expect(engine.startOAuthCalls == 0)

    await gate.open()
    _ = await removal.value
}

private actor AuthTestGate {
    private var entered = false
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        guard !isOpen else { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func waitUntilEntered() async {
        while !entered { await Task.yield() }
    }

    func open() {
        isOpen = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}
