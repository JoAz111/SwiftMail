// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Sync Status Store Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@MainActor
@Suite("Sync status store")
struct SyncStatusStoreTests {
    @Test func syncStartSetsSyncingStatus() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        store.handleEngineEvent(EngineEvent(kind: .syncStart, accountID: "test-account", threadID: nil, newCount: nil))

        #expect(store.syncStatus == .syncing)
    }

    @Test func syncCompletedSetsIdleStatus() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        store.handleEngineEvent(EngineEvent(kind: .syncCompleted, accountID: "test-account", threadID: nil, newCount: 0))

        #expect(store.syncStatus == .idle)
    }

    @Test func fullSyncProgressShowsCommittedCountAndClearsOnCompletion() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        store.handleEngineEvent(EngineEvent(
            kind: .syncProgress,
            accountID: "test-account",
            threadID: nil,
            newCount: nil,
            completedCount: 7,
            totalCount: 20
        ))
        #expect(store.syncStatus == .syncing)
        #expect(store.syncProgressText == "Syncing 7/20")

        store.handleEngineEvent(EngineEvent(kind: .syncCompleted, accountID: "test-account", threadID: nil, newCount: 20))
        #expect(store.syncProgressText == nil)
    }

    @Test func syncErrorSetsErrorStatus() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        store.handleEngineEvent(EngineEvent(kind: .syncError, accountID: "test-account", threadID: nil, newCount: nil))

        #expect(store.syncStatus == .syncError("Sync failed"))
    }

    @Test func inactiveAccountEventsCannotChangeVisibleStatus() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        store.handleEngineEvent(EngineEvent(
            kind: .syncStart,
            accountID: "another-account",
            threadID: nil,
            newCount: nil
        ))

        #expect(store.syncStatus == .idle)
    }

    @Test func offlineReachabilityWinsUntilOnlineReturns() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        store.handleReachability(isOnline: false)
        store.handleEngineEvent(EngineEvent(kind: .syncStart, accountID: "test-account", threadID: nil, newCount: nil))
        #expect(store.syncStatus == .offline)

        store.handleReachability(isOnline: true)
        #expect(store.syncStatus == .idle)
    }

    @Test func existingReloadBehaviorRemainsStable() {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())

        #expect(store.shouldReload(for: EngineEvent(kind: .syncCompleted, accountID: nil, threadID: nil, newCount: 1)))
        #expect(store.shouldReload(for: EngineEvent(kind: .emailUpdated, accountID: nil, threadID: "t", newCount: nil)))
        #expect(store.shouldReload(for: EngineEvent(kind: .emailUnsnoozed, accountID: nil, threadID: "t", newCount: nil)))
        #expect(!store.shouldReload(for: EngineEvent(kind: .syncStart, accountID: nil, threadID: nil, newCount: nil)))
        #expect(!store.shouldReload(for: EngineEvent(kind: .syncError, accountID: nil, threadID: nil, newCount: nil)))
    }
}
