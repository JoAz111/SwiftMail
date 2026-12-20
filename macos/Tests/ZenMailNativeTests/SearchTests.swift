// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Search Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

/// Spy engine: local threads from PreviewData, remote search from a stub,
/// contact autocomplete from a fixed list.
private final class SearchSpyEngine: ZenMailEngine, @unchecked Sendable {
    var remote: [MailThread] = []
    var nextRemote: [MailThread] = []
    var nextPageToken: String?
    var remoteDelayNanos: UInt64 = 0
    var searchCalls: [String] = []
    var searchPageTokens: [String?] = []
    var failSearch = false
    var failedPageTokens = Set<String>()

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { PreviewData.threads(for: mailbox) }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func searchThreads(query: String, pageToken: String?) async throws -> SearchPage {
        searchCalls.append(query)
        searchPageTokens.append(pageToken)
        if failSearch || pageToken.map(failedPageTokens.contains) == true {
            throw CancellationError()
        }
        if remoteDelayNanos > 0 { try? await Task.sleep(nanoseconds: remoteDelayNanos) }
        return SearchPage(
            threads: pageToken == nil ? remote : nextRemote,
            nextPageToken: pageToken == nil ? nextPageToken : nil
        )
    }

    var contacts: [Contact] = []
    var contactCalls: [String] = []

    func searchContacts(query: String) async throws -> [Contact] {
        contactCalls.append(query)
        return contacts
    }
}

private func remoteThread(_ id: String, subject: String) -> MailThread {
    MailThread(
        id: id, sender: "Remote", senderEmail: "r@x.com", subject: subject,
        snippet: "", dateLabel: "", categories: [], avatarText: "R",
        isUnread: false, bodyPreview: "", bodyHTML: ""
    )
}

@MainActor
@Test func localMatchesFilterBySubjectAndSenderCaseInsensitively() async {
    let store = makeTestMailStore(engine: SearchSpyEngine())
    await store.load()

    let bySubject = store.localSearchMatches("codex")
    #expect(!bySubject.isEmpty)
    #expect(bySubject.allSatisfy { $0.subject.localizedCaseInsensitiveContains("codex") })

    let bySender = store.localSearchMatches("STRIPE")
    #expect(bySender.contains { $0.sender.localizedCaseInsensitiveContains("stripe") })
}

@MainActor
@Test func backendSearchResultsReplaceLocalOnesWhenTheyArrive() async {
    let engine = SearchSpyEngine()
    engine.remote = [remoteThread("old-1", subject: "Ancient invoice")]
    let store = makeTestMailStore(engine: engine)
    await store.load()

    _ = await store.runBackendSearch("invoice")

    #expect(store.searchResults(for: "invoice") == engine.remote)
    #expect(engine.searchCalls == ["invoice"])
}

@MainActor
@Test func nextSearchPageAppendsInServerOrderWithoutDuplicateThreads() async throws {
    let engine = SearchSpyEngine()
    engine.remote = [
        remoteThread("remote-1", subject: "First"),
        remoteThread("remote-2", subject: "Second"),
    ]
    engine.nextRemote = [
        remoteThread("remote-2", subject: "Second duplicate"),
        remoteThread("remote-3", subject: "Third"),
    ]
    engine.nextPageToken = "page-2"
    let store = makeTestMailStore(engine: engine)

    _ = await store.runBackendSearch("invoice")
    #expect(store.searchNextPageToken(for: "invoice") == "page-2")
    _ = await store.runBackendSearch("invoice", pageToken: "page-2")

    #expect(store.searchResults(for: "invoice")?.map(\.id) == [
        "remote-1", "remote-2", "remote-3",
    ])
    #expect(store.searchNextPageToken(for: "invoice") == nil)
    #expect(engine.searchCalls == ["invoice", "invoice"])
    #expect(engine.searchPageTokens.count == 2)
    #expect(engine.searchPageTokens[0] == nil)
    #expect(engine.searchPageTokens[1] == "page-2")
}

@MainActor
@Test func failedNextSearchPageRetainsCurrentResultsAndRetryToken() async {
    let engine = SearchSpyEngine()
    engine.remote = [remoteThread("remote-1", subject: "First")]
    engine.nextPageToken = "page-2"
    engine.failedPageTokens = ["page-2"]
    let store = makeTestMailStore(engine: engine)

    _ = await store.runBackendSearch("invoice")
    _ = await store.runBackendSearch("invoice", pageToken: "page-2")

    #expect(store.searchResults(for: "invoice")?.map(\.id) == ["remote-1"])
    #expect(store.searchNextPageToken(for: "invoice") == "page-2")
}

@MainActor
@Test func staleNextSearchPageCannotMutateResultsAfterQueryChanges() async {
    let engine = SearchSpyEngine()
    engine.remote = [remoteThread("remote-1", subject: "First")]
    engine.nextRemote = [remoteThread("remote-2", subject: "Second")]
    engine.nextPageToken = "page-2"
    let store = makeTestMailStore(engine: engine)
    _ = await store.runBackendSearch("invoice")
    engine.remoteDelayNanos = 40_000_000

    async let nextPage = store.runBackendSearch("invoice", pageToken: "page-2")
    try? await Task.sleep(nanoseconds: 5_000_000)
    store.searchQueryChanged(to: "receipts")
    _ = await nextPage

    #expect(store.searchResults(for: "invoice") == nil)
    #expect(store.searchNextPageToken(for: "invoice") == nil)
    #expect(store.searchResults(for: "receipts") == nil)
}

@MainActor
@Test func accountSwitchClearsCompletedSearchResultsAndPaginationCursor() async {
    let engine = SearchSpyEngine()
    engine.remote = [remoteThread("remote-1", subject: "First")]
    engine.nextPageToken = "page-2"
    let store = makeTestMailStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a", email: "a@example.com")
    _ = await store.runBackendSearch("invoice")

    store.handleActiveAccountChange(id: "account-b", email: "b@example.com")

    #expect(store.searchResults(for: "invoice") == nil)
    #expect(store.searchNextPageToken(for: "invoice") == nil)
}

@MainActor
@Test func duplicateBottomAppearancesCoalesceOneNextPageRequest() async {
    let engine = SearchSpyEngine()
    engine.remote = [remoteThread("remote-1", subject: "First")]
    engine.nextRemote = [remoteThread("remote-2", subject: "Second")]
    engine.nextPageToken = "page-2"
    let store = makeTestMailStore(engine: engine)
    _ = await store.runBackendSearch("invoice")
    engine.remoteDelayNanos = 40_000_000

    async let first: Void = store.loadNextSearchPage(for: "invoice")
    async let duplicate: Void = store.loadNextSearchPage(for: "invoice")
    _ = await (first, duplicate)

    #expect(engine.searchPageTokens.count == 2)
    #expect(engine.searchPageTokens[0] == nil)
    #expect(engine.searchPageTokens[1] == "page-2")
    #expect(store.searchResults(for: "invoice")?.map(\.id) == [
        "remote-1", "remote-2",
    ])
}

@MainActor
@Test func staleBackendResultsAreDroppedWhenTheQueryMovesOn() async {
    // The user keeps typing while a slow remote search is in flight; results
    // for the abandoned query must not clobber the current ones.
    let engine = SearchSpyEngine()
    engine.remote = [remoteThread("old-1", subject: "for old query")]
    engine.remoteDelayNanos = 40_000_000
    let store = makeTestMailStore(engine: engine)

    async let slow = store.runBackendSearch("first")
    try? await Task.sleep(nanoseconds: 5_000_000)
    store.searchQueryChanged(to: "second")
    _ = await slow

    #expect(store.searchResults(for: "first") == nil)
    #expect(store.searchResults(for: "second") == nil) // never ran remote for it
}

@MainActor
@Test func backendSearchFailureFallsBackToLocalResultsSilently() async {
    let engine = SearchSpyEngine()
    engine.failSearch = true
    let store = makeTestMailStore(engine: engine)
    await store.load()

    _ = await store.runBackendSearch("anything")

    // No remote results recorded — the UI keeps showing the local filter.
    #expect(store.searchResults(for: "anything") == nil)
}

@MainActor
@Test func openingASearchResultOutsideTheListStillShowsTheThread() async {
    // Remote search hits aren't in `threads`; the reading pane must still
    // resolve `openedThread` or clicking a result shows an empty pane.
    let store = makeTestMailStore(engine: SearchSpyEngine())
    await store.load()
    let remote = remoteThread("old-9", subject: "From the archive")

    store.open(remote)

    #expect(store.openedThread?.id == "old-9")
    store.closeThread()
    #expect(store.openedThread == nil)
}

@MainActor
@Test func contactSuggestionsRequireTwoTypedCharacters() async {
    // Single-character fragments would match half the mailbox; the store
    // must not hit the backend until the token is meaningful.
    let engine = SearchSpyEngine()
    engine.contacts = [Contact(email: "jordan@swiftmail.example", name: "Jordan")]
    let store = makeTestMailStore(engine: engine)

    #expect(await store.contactSuggestions(for: "j").isEmpty)
    #expect(engine.contactCalls.isEmpty)

    let matches = await store.contactSuggestions(for: "jo")
    #expect(matches == engine.contacts)
    #expect(engine.contactCalls == ["jo"])
}

// MARK: - Recipient autocomplete token helpers

@Test func activeTokenIsTheTextAfterTheLastSeparator() {
    #expect(RecipientParsing.activeToken(in: "a@b.com, jo") == "jo")
    #expect(RecipientParsing.activeToken(in: "jo") == "jo")
    #expect(RecipientParsing.activeToken(in: "a@b.com, ") == "")
    #expect(RecipientParsing.activeToken(in: "a@b.com; carl") == "carl")
}

@Test func completingReplacesTheActiveTokenWithTheChosenEmail() {
    #expect(
        RecipientParsing.completing("a@b.com, jo", with: "jordan@swiftmail.example")
            == "a@b.com, jordan@swiftmail.example, "
    )
    #expect(RecipientParsing.completing("jo", with: "jordan@swiftmail.example") == "jordan@swiftmail.example, ")
}
