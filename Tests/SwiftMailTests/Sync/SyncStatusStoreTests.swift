// SPDX-License-Identifier: MIT

import Testing
@testable import SwiftMail

@MainActor
@Suite("Sync status store")
struct SyncStatusStoreTests {
    @Test func syncStartSetsSyncingStatus() {
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

        store.handleEngineEvent(EngineEvent(kind: .syncStart, accountID: "test-account", threadID: nil, newCount: nil))

        #expect(store.syncStatus == .syncing)
    }

    @Test func syncCompletedSetsIdleStatus() {
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

        store.handleEngineEvent(EngineEvent(kind: .syncCompleted, accountID: "test-account", threadID: nil, newCount: 0))

        #expect(store.syncStatus == .idle)
    }

    @Test func fullSyncProgressShowsCommittedCountAndClearsOnCompletion() {
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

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
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

        store.handleEngineEvent(EngineEvent(kind: .syncError, accountID: "test-account", threadID: nil, newCount: nil))

        #expect(store.syncStatus == .syncError("Sync failed"))
    }

    @Test func inactiveAccountEventsCannotChangeVisibleStatus() {
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

        store.handleEngineEvent(EngineEvent(
            kind: .syncStart,
            accountID: "another-account",
            threadID: nil,
            newCount: nil
        ))

        #expect(store.syncStatus == .idle)
    }

    @Test func offlineReachabilityWinsUntilOnlineReturns() {
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

        store.handleReachability(isOnline: false)
        store.handleEngineEvent(EngineEvent(kind: .syncStart, accountID: "test-account", threadID: nil, newCount: nil))
        #expect(store.syncStatus == .offline)

        store.handleReachability(isOnline: true)
        #expect(store.syncStatus == .idle)
    }

    @Test func existingReloadBehaviorRemainsStable() {
        let store = makeTestMailStore(engine: PreviewSwiftMailEngine())

        #expect(store.shouldReload(for: EngineEvent(kind: .syncCompleted, accountID: nil, threadID: nil, newCount: 1)))
        #expect(store.shouldReload(for: EngineEvent(kind: .emailUpdated, accountID: nil, threadID: "t", newCount: nil)))
        #expect(store.shouldReload(for: EngineEvent(kind: .emailUnsnoozed, accountID: nil, threadID: "t", newCount: nil)))
        #expect(!store.shouldReload(for: EngineEvent(kind: .syncStart, accountID: nil, threadID: nil, newCount: nil)))
        #expect(!store.shouldReload(for: EngineEvent(kind: .syncError, accountID: nil, threadID: nil, newCount: nil)))
    }
}
