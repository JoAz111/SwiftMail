// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Intelligence Store Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@MainActor
@Suite("Intelligence store")
struct IntelligenceStoreTests {
    @Test func cachedSummaryAppearsSynchronouslyWithoutStartingInference() {
        let engine = ControlledIntelligenceEngine()
        let store = IntelligenceStore(engine: engine)
        let message = testMessage(id: "message-1", summary: "Cached summary")

        store.display(message)

        #expect(store.summaryText == "Cached summary")
        #expect(!store.isSummaryRequested)
        #expect(!store.isSummarizing)
        #expect(engine.summaryCalls == 0)
    }

    @Test func cachedSummaryRemainsHiddenUntilTheUserRequestsIt() async {
        let engine = ControlledIntelligenceEngine()
        let store = IntelligenceStore(engine: engine)
        let message = testMessage(id: "message-1", summary: "Cached summary")

        store.display(message)
        #expect(!store.isSummaryRequested)

        await store.summarize(message, accountID: "account-a")

        #expect(store.isSummaryRequested)
        #expect(store.summaryText == "Cached summary")
        #expect(engine.summaryCalls == 0)
    }

    @Test func navigatingAwayPreventsAStaleStreamFromReplacingTheNewMessage() async {
        let engine = ControlledIntelligenceEngine()
        let store = IntelligenceStore(engine: engine)
        let first = testMessage(id: "message-1")
        let second = testMessage(id: "message-2")

        let task = Task { await store.summarize(first, accountID: "account-a") }
        await Task.yield()
        engine.yield("Partial first summary")
        await Task.yield()
        store.display(second)
        engine.yield("Final first summary")
        engine.finish()
        await task.value

        #expect(store.displayedMessageID == "message-2")
        #expect(store.summaryText == nil)
        #expect(!store.isSummaryRequested)
        #expect(!store.isSummarizing)
    }

    private func testMessage(id: String, summary: String? = nil) -> MailMessage {
        MailMessage(
            id: id,
            threadID: "thread-1",
            senderName: "Sender",
            senderEmail: "sender@example.test",
            subject: "Subject",
            timestamp: 1_700_000_000,
            bodyHTML: "<p>Body</p>",
            bodyText: "Body",
            gmailMessageID: id,
            summaryText: summary
        )
    }
}

private final class ControlledIntelligenceEngine: ZenMailEngine, @unchecked Sendable {
    nonisolated(unsafe) var summaryCalls = 0
    nonisolated(unsafe) var continuation: AsyncThrowingStream<String, Error>.Continuation?

    func mailIntelligenceAvailability() -> MailIntelligenceAvailability { .available }

    func summarizeMessage(
        messageID: String,
        threadID: String,
        accountID: String
    ) -> AsyncThrowingStream<String, Error> {
        summaryCalls += 1
        return AsyncThrowingStream { continuation = $0 }
    }

    func yield(_ snapshot: String) { continuation?.yield(snapshot) }
    func finish() { continuation?.finish() }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "account-a", email: "person@example.test", displayName: nil, avatarColor: "#505058")
    }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}
}
