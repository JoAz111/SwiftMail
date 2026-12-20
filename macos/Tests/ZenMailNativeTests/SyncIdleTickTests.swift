// SPDX-License-Identifier: MIT
//
// Executable tests for the sync lifecycle events of an incremental pass. The scheduler runs a pass
// every 15 s; most find an empty Gmail history. Such a pass used to emit `syncStart` then
// `syncCompleted`, which flipped `MailStore.syncStatus` to syncing and back and redrew the list and
// sidebar four times a minute for nothing. A pass now announces a start only once it has threads
// to fetch. It still ends with `syncCompleted`: that event clears a previous "Sync failed" and the
// launch-time syncing state of an empty Inbox. Setting an
// equal status is not an observable change.

import Foundation
import Observation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct SyncIdleTickTests {
    /// A store whose visible account is the synced one, so it applies the pass's events.
    @MainActor
    private func visibleStore() -> MailStore {
        let engine = PreviewZenMailEngine()
        return MailStore(
            engine: engine,
            operations: TestMailOperationUIOperations(engine: engine),
            visibleAccountID: testAccount.id,
            reachabilityMonitor: NetworkReachabilityMonitor(),
            reloadDebounce: 0.25
        )
    }

    private func emptyHistoryService() throws -> RecordingSyncService {
        RecordingSyncService(
            historyPages: [try decodeHistoryPage(historyID: "100", nextPageToken: nil, history: [])],
            rawThreads: [:]
        )
    }

    private func run(_ service: RecordingSyncService, persistence: MailPersistenceController) async throws -> [EngineEvent] {
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let recorder = EventRecorder()
        await sync.observeEvents { recorder.record($0) }
        try await sync.sync(account: testAccount)
        return recorder.events
    }

    @Test func emptyHistoryPassAnnouncesNoStart() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)

        let events = try await run(try emptyHistoryService(), persistence: persistence)

        #expect(events == [
            EngineEvent(kind: .syncCompleted, accountID: testAccount.id, threadID: nil, newCount: 0),
        ])
    }

    @Test func passWithHistoryAnnouncesStartBeforeItsWorkAndCompletesLast() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            historyPages: [try decodeHistoryPage(historyID: "120", nextPageToken: nil, history: [[
                "id": "hist-1",
                "labelsAdded": [["message": ["id": "msg-2", "threadId": "thread-2"], "labelIds": ["STARRED"]]],
            ]])],
            rawThreads: ["thread-2": makeRawThread(
                id: "thread-2",
                historyID: "120",
                messageID: "msg-2",
                labels: ["INBOX", "STARRED"],
                internalDate: "1718114400000",
                dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
            )]
        )

        let events = try await run(service, persistence: persistence)

        #expect(events == [
            EngineEvent(kind: .syncStart, accountID: testAccount.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: testAccount.id, threadID: "thread-2", newCount: nil),
            EngineEvent(kind: .syncCompleted, accountID: testAccount.id, threadID: nil, newCount: 0),
        ])
    }

    @Test func failingPassStillReportsTheError() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            rawThreads: [:],
            historyError: GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: .retryAfter(nil), statusCode: 503, summary: "status=503 headers=[] body=<redacted:0 bytes>"
            ))
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let recorder = EventRecorder()
        await sync.observeEvents { recorder.record($0) }

        await #expect(throws: (any Error).self) { try await sync.sync(account: testAccount) }

        #expect(recorder.events == [
            EngineEvent(kind: .syncError, accountID: testAccount.id, threadID: nil, newCount: nil),
        ])
    }

    /// The symptom: an idle pass must not invalidate the views that read the sync status.
    @MainActor
    @Test func idlePassDoesNotInvalidateTheSyncStatus() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let events = try await run(try emptyHistoryService(), persistence: persistence)
        let store = visibleStore()
        #expect(store.syncStatus == .idle)

        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        withObservationTracking {
            _ = store.syncStatus
            _ = store.syncProgressText
        } onChange: {
            flag.fired = true
        }
        events.forEach(store.handleEngineEvent)

        #expect(flag.fired == false)
        #expect(store.syncStatus == .idle)
    }

    /// Why an idle pass still completes: it is what clears an earlier failure once sync works again.
    @MainActor
    @Test func idlePassAfterAFailureClearsTheErrorStatus() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let store = visibleStore()
        store.handleEngineEvent(EngineEvent(kind: .syncError, accountID: testAccount.id, threadID: nil, newCount: nil))
        #expect(store.syncStatus == .syncError("Sync failed"))

        try await run(try emptyHistoryService(), persistence: persistence).forEach(store.handleEngineEvent)

        #expect(store.syncStatus == .idle)
    }
}
