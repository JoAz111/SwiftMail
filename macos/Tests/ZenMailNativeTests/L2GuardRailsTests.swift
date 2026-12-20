// SPDX-License-Identifier: MIT
//
// This file contains executable tests for L2 Guard Rails Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@MainActor
@Suite("L2 compose guard rails and offline visibility")
struct L2GuardRailsTests {
    @Test func composeRequiresExplicitConfirmationBeforeSendingAnEmptySubject() throws {
        let testURL = URL(fileURLWithPath: #filePath)
        let sourceURL = testURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/Overlays.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(source.contains(".confirmationDialog("))
        #expect(source.contains("\"Send without a subject?\""))
        #expect(source.contains("Self.requiresEmptySubjectConfirmation(subject)"))
        #expect(source.contains("send(allowingEmptySubject: true)"))

        #expect(ComposeView.requiresEmptySubjectConfirmation("  \n\t"))
        #expect(!ComposeView.requiresEmptySubjectConfirmation("Quarterly update"))

        for relativePath in ["Views/ThreadListView.swift", "Views/ReadingPaneView.swift"] {
            let toolbarSource = try String(
                contentsOf: sourceURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent(relativePath),
                encoding: .utf8
            )
            #expect(toolbarSource.contains("store.offlineStatusText"))
            #expect(toolbarSource.contains("OfflineStatusPill"))
        }
    }

    @Test func offlineStatusProjectsTheAccountScopedQueuedActionCount() async {
        let engine = OfflineCountEngine(count: 3)
        let store = makeTestMailStore(engine: engine, reachabilityMonitor: SilentReachabilityMonitor())

        store.handleReachability(isOnline: false)
        await store.refreshQueuedActionCount()

        #expect(store.syncStatus == .offline)
        #expect(store.queuedActionCount == 3)
        #expect(store.offlineStatusText == "Offline — 3 queued")
        #expect(!engine.requestedAccountIDs.isEmpty)
        #expect(engine.requestedAccountIDs.allSatisfy { $0 == "test-account" })
    }

    @Test func offlineStatusOmitsTheQueueSuffixWhenNothingIsPending() async {
        let store = makeTestMailStore(
            engine: OfflineCountEngine(count: 0),
            reachabilityMonitor: SilentReachabilityMonitor()
        )

        store.handleReachability(isOnline: false)
        await store.refreshQueuedActionCount()

        #expect(store.offlineStatusText == "Offline")
        store.handleReachability(isOnline: true)
        #expect(store.offlineStatusText == nil)
    }

    @Test func activeActionCountIncludesOnlyTheRequestedAccountsUnfinishedWork() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let payload = NativeUserActionPayload(threadID: "thread", messageIDs: ["message"], until: nil)
        for (accountID, targetID) in [("account-a", "one"), ("account-a", "two"), ("account-b", "three")] {
            _ = try persistence.enqueueAction(
                accountID: accountID,
                kind: .archive,
                targetID: targetID,
                dedupeKey: "archive:\(targetID)",
                payload: payload
            )
        }
        let completed = try persistence.enqueueOrReturnActiveAction(
            accountID: "account-a",
            kind: .archive,
            targetID: "completed",
            dedupeKey: "archive:completed",
            payload: payload,
            operationRequestID: nil
        )
        try persistence.completeAction(completed.action)

        #expect(try persistence.activeActionCount(accountID: "account-a") == 2)
        #expect(try persistence.activeActionCount(accountID: "account-b") == 1)
    }
}

private struct SilentReachabilityMonitor: NetworkReachabilityMonitoring {
    func start(_ onChange: @escaping @Sendable (NetworkPathState) -> Void) {}
    func cancel() {}
}

private final class OfflineCountEngine: ZenMailEngine, @unchecked Sendable {
    private let count: Int
    private(set) var requestedAccountIDs: [String] = []

    init(count: Int) {
        self.count = count
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func pendingActionCount(accountID: String) async throws -> Int {
        requestedAccountIDs.append(accountID)
        return count
    }
}
