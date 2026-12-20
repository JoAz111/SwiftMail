// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Mail Sync Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeMailSyncEngineTests {
    @Test func allMailBackfillConsumesOnePagePerHeartbeatAndFetchesOnlyMissingArchivedThreads() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let existing = makeRawThread(
            id: "existing-inbox",
            historyID: "100",
            messageID: "existing-message",
            labels: ["INBOX"],
            internalDate: "1718114400000",
            dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
        )
        try persistence.upsertSyncedThread(MailSyncMapper().snapshot(
            from: existing,
            accountID: testAccount.id,
            fetchEpoch: try persistence.beginSyncRead()
        ))
        let archived = makeRawThread(
            id: "missing-archived",
            historyID: "90",
            messageID: "archived-message",
            labels: ["IMPORTANT"],
            internalDate: "1688212800000",
            dateHeader: "Sat, 1 Jul 2023 12:00:00 +0000"
        )
        let service = RecordingSyncService(
            threadPagesByLabel: [
                "UNKNOWN": [
                    try decodeThreadPage(
                        nextPageToken: "all-mail-page-2",
                        threadIDs: ["existing-inbox", "missing-archived"]
                    ),
                    try decodeThreadPage(nextPageToken: nil, threadIDs: []),
                ],
            ],
            rawThreads: ["missing-archived": archived]
        )
        let recorder = EventRecorder()
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        await sync.observeEvents { recorder.record($0) }

        #expect(try await sync.backfillAllMailPage(account: testAccount) == 1)
        #expect(await service.calls == [
            "listThreads:UNKNOWN:nil",
            "fetchThread:missing-archived",
        ])
        #expect(try persistence.threadProjection(
            accountID: testAccount.id,
            mailbox: .allMail
        ).map(\.id) == ["existing-inbox", "missing-archived"])
        #expect(recorder.events.last == EngineEvent(
            kind: .syncCompleted,
            accountID: testAccount.id,
            threadID: nil,
            newCount: 1,
            isFullSync: true
        ))

        #expect(try await sync.backfillAllMailPage(account: testAccount) == 0)
        #expect(try await sync.backfillAllMailPage(account: testAccount) == 0)
        #expect(await service.calls == [
            "listThreads:UNKNOWN:nil",
            "fetchThread:missing-archived",
            "listThreads:UNKNOWN:all-mail-page-2",
        ])
        #expect(await service.requestedLabelIDLists == [[], []])
        #expect(await service.includeSpamTrashByCall == [false, false])
        let persistedCheckpoint = try persistence.metaValue(
            accountID: testAccount.id,
            key: NativeMailSyncEngine.allMailBackfillCheckpointMetaKey
        )
        let completed = try #require(persistedCheckpoint)
        #expect(completed.contains("\"completed\":true"))
    }

    @Test func demandPagePersistsMetadataThenHydratesBodyOnlyWhenRequested() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let historical = makeRawThread(
            id: "historical",
            historyID: "90",
            messageID: "historical-message",
            labels: ["IMPORTANT"],
            internalDate: "1688212800000",
            dateHeader: "Sat, 1 Jul 2023 12:00:00 +0000",
            body: "Full historical body"
        )
        let service = RecordingSyncService(
            threadPagesByLabel: [
                "UNKNOWN": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["historical"])],
            ],
            rawThreads: ["historical": historical]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        let page = try await sync.loadRemoteThreadPage(
            account: testAccount,
            scope: .allMail
        )

        #expect(page == NativeRemoteThreadPageResult(insertedCount: 1, hasMore: false))
        #expect(try persistence.threadRequiresContentHydration(
            accountID: testAccount.id,
            threadID: "historical"
        ))
        #expect(try persistence.messageProjection(
            accountID: testAccount.id,
            threadID: "historical"
        ).first?.bodyHTML == "")

        try await sync.hydrateThread(id: "historical", account: testAccount)

        #expect(try persistence.threadRequiresContentHydration(
            accountID: testAccount.id,
            threadID: "historical"
        ) == false)
        #expect(try persistence.messageProjection(
            accountID: testAccount.id,
            threadID: "historical"
        ).first?.bodyHTML.contains("Full historical body") == true)
        #expect(await service.calls == [
            "listThreads:UNKNOWN:nil",
            "fetchThread:historical",
            "fetchThread:historical",
        ])
    }

    @Test func legacyInboxProjectionRemoteStateUsesMetadataLabelsWithoutHydratingBodies() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let raw = makeRawThread(
            id: "legacy-thread",
            historyID: "100",
            messageID: "legacy-message",
            labels: ["INBOX", "UNREAD"],
            internalDate: "1718114400000",
            dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
        )
        let service = RecordingSyncService(rawThreads: ["legacy-thread": raw])
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        let state = try await sync.legacyInboxProjectionRemoteState(
            threadID: "legacy-thread",
            account: testAccount
        )
        guard case let .labels(labels) = state else {
            Issue.record("expected Gmail metadata labels")
            return
        }
        #expect(labels == ["INBOX", "UNREAD"])
        #expect(await service.metadataThreadFetches == ["legacy-thread"])
        #expect(await service.fullThreadFetches.isEmpty)
    }

    @Test func legacyInboxProjectionRemoteStateTreatsPermanent404AsMissing() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            rawThreads: [:],
            rawThreadErrors: [
                "gone": GmailServiceError.requestFailed(GmailRequestFailure(
                    outcome: .permanentFailure,
                    statusCode: 404,
                    summary: "status=404"
                )),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        let state = try await sync.legacyInboxProjectionRemoteState(
            threadID: "gone",
            account: testAccount
        )
        guard case .missing = state else {
            Issue.record("expected a permanently missing Gmail thread")
            return
        }
        #expect(await service.metadataThreadFetches == ["gone"])
        #expect(await service.fullThreadFetches.isEmpty)
    }

    @Test func legacyInboxProjectionRemoteStatePropagatesOfflineFailureForBatchRetry() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            rawThreads: [:],
            rawThreadErrors: ["offline": .transportFailed("offline")]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        await #expect(throws: GmailServiceError.transportFailed("offline")) {
            try await sync.legacyInboxProjectionRemoteState(
                threadID: "offline",
                account: testAccount
            )
        }
        #expect(await service.metadataThreadFetches == ["offline"])
        #expect(await service.fullThreadFetches.isEmpty)
    }

    @Test func fullSyncBoundsConcurrentFetchesAndReportsCommittedProgress() async throws {
        let persistence = try seededPersistence(historyID: nil, needsFullSync: true)
        let threadIDs = (1...8).map { "thread-\($0)" }
        let service = ConcurrencyTrackingSyncService(threadIDs: threadIDs)
        let recorder = EventRecorder()
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        await sync.observeEvents { recorder.record($0) }

        try await sync.fullSync(account: testAccount)

        #expect(await service.maximumFetchesInFlight == 4)
        #expect(await service.fetchedThreadIDs.sorted() == threadIDs.sorted())
        #expect(recorder.events.filter { $0.kind == .syncProgress }.map { [$0.completedCount, $0.totalCount] } == [
            [1, 8], [2, 8], [3, 8], [4, 8], [5, 8], [6, 8], [7, 8], [8, 8],
        ])
        #expect(try persistence.threadProjection(accountID: testAccount.id, mailbox: .inbox).count == 8)
    }

    @Test func fullSyncCancellationDoesNotRefillTheFetchWindowOrAdvanceHistory() async throws {
        let persistence = try seededPersistence(historyID: "42", needsFullSync: true)
        let service = ConcurrencyTrackingSyncService(
            threadIDs: (1...12).map { "thread-\($0)" },
            suspendFetches: true
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let task = Task { try await sync.fullSync(account: testAccount) }

        await service.waitUntilFetchesStarted(4)
        task.cancel()
        await service.resumeFetches()
        await #expect(throws: CancellationError.self) { try await task.value }

        #expect(await service.fetchedThreadIDs.count == 4)
        #expect(try persistence.accountSyncState(accountID: testAccount.id).historyID == "42")
    }

    @Test func fullSyncFirstFetchErrorCancelsSiblingsWithoutRefilling() async throws {
        let persistence = try seededPersistence(historyID: "42", needsFullSync: true)
        let service = ConcurrencyTrackingSyncService(
            threadIDs: (1...12).map { "thread-\($0)" },
            failingThreadID: "thread-1"
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        await #expect(throws: TestSyncError.intentionalFailure) {
            try await sync.fullSync(account: testAccount)
        }

        #expect(await service.fetchedThreadIDs.count == 4)
        #expect(await service.cancelledFetchCount > 0)
        #expect(try persistence.accountSyncState(accountID: testAccount.id).historyID == "42")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZENMAIL_RUN_BENCHMARKS"] == "1"))
    func benchmarkFiveHundredThreadFetchPhaseIsAtLeastFourTimesFaster() async throws {
        let threadIDs = (1...500).map { "benchmark-thread-\($0)" }
        let clock = ContinuousClock()
        var sequentialSamples = [Duration]()
        var boundedSamples = [Duration]()

        for _ in 0..<3 {
            let sequentialService = ConcurrencyTrackingSyncService(threadIDs: threadIDs)
            sequentialSamples.append(try await clock.measure {
                for id in threadIDs {
                    _ = try await sequentialService.fetchRawThread(id: id)
                }
            })

            let boundedService = ConcurrencyTrackingSyncService(threadIDs: threadIDs)
            boundedSamples.append(try await clock.measure {
                try await NativeMailSyncEngine.fetchFullSyncThreads(
                    ids: threadIDs,
                    service: boundedService,
                    beginRead: { 0 },
                    consume: { _, _ in }
                )
            })
        }

        let sequentialMedian = sequentialSamples.sorted()[1]
        let boundedMedian = boundedSamples.sorted()[1]
        print("500-thread first-sync fetch benchmark: sequential=\(sequentialMedian), bounded=\(boundedMedian)")
        #expect(sequentialMedian >= boundedMedian * 4)
    }

    @Test func fullSyncSeedsRecentBodiesAndStoresAccountHistoryAfterCommit() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058"),
            makeActive: true
        )
        let service = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: "page-2", threadIDs: ["thread-1"]),
                try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-2"]),
            ],
            rawThreads: [
                "thread-1": makeRawThread(
                    id: "thread-1",
                    historyID: "100",
                    messageID: "msg-1",
                    labels: ["INBOX"],
                    internalDate: "1718107200000",
                    dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
                ),
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "105",
                    messageID: "msg-2",
                    labels: ["INBOX", "UNREAD"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
            ],
            accountHistoryID: "105"
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.fullSync(account: Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058"))

        let calls = await service.calls
        // The cursor is read before listing, so changes made while listing are replayed next pass;
        // it is stored only after the commit (asserted below).
        #expect(calls.prefix(7) == [
            "accountHistory",
            "listThreads:INBOX:nil", "listThreads:SENT:nil", "listThreads:STARRED:nil",
            "listThreads:DRAFT:nil", "listThreads:SPAM:nil", "listThreads:TRASH:nil",
        ])
        #expect(calls.last == "fetchThread:thread-1")
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-1"])
        #expect(await service.fullThreadFetches == ["thread-1"])
        #expect(await service.metadataThreadFetches.isEmpty)
        #expect(try persistence.threadRequiresContentHydration(
            accountID: "acct-1",
            threadID: "thread-1"
        ) == false)
        #expect(try persistence.messageProjection(
            accountID: "acct-1",
            threadID: "thread-1"
        ).first?.bodyHTML.isEmpty == false)
        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "105")
        #expect(try persistence.accountSyncState(accountID: "acct-1").needsFullSync == false)

        let repeatService = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "110",
                    nextPageToken: nil,
                    history: []
                ),
            ],
            rawThreads: [:]
        )
        try await NativeMailSyncEngine(
            persistence: persistence,
            serviceFactory: { _ in repeatService }
        ).sync(account: Account(
            id: "acct-1",
            email: "person@example.com",
            displayName: nil,
            avatarColor: "#505058"
        ))

        #expect(await repeatService.fullThreadFetches.isEmpty)
        #expect(await repeatService.metadataThreadFetches.isEmpty)
        #expect(await repeatService.calls == ["history:105:nil"])
    }

    @Test func fullSyncDoesNotAdvanceHistoryWhenThreadUpsertFails() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.markAccountSynced(accountID: "acct-1", historyID: "42", needsFullSync: true)
        let service = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-bad"]),
            ],
            rawThreads: [
                "thread-bad": makeMalformedRawThread(id: "thread-bad", historyID: "105", messageID: "msg-bad", labels: ["INBOX"]),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        await #expect(throws: (any Error).self) {
            try await sync.fullSync(account: account)
        }

        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "42")
        #expect(try persistence.accountSyncState(accountID: "acct-1").needsFullSync == true)
    }

    @Test func fullSyncPrunesCachedInboxThreadsMissingFromServerResults() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)

        let initialService = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1", "thread-2"]),
            ],
            rawThreads: [
                "thread-1": makeRawThread(
                    id: "thread-1",
                    historyID: "100",
                    messageID: "msg-1",
                    labels: ["INBOX"],
                    internalDate: "1718107200000",
                    dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
                ),
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "105",
                    messageID: "msg-2",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
            ]
        )
        let initialSync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in initialService })
        try await initialSync.fullSync(account: account)

        let pruningService = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-2"]),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "110",
                    messageID: "msg-2b",
                    labels: ["INBOX"],
                    internalDate: "1718121600000",
                    dateHeader: "Tue, 11 Jun 2024 14:00:00 +0000"
                ),
            ]
        )
        let pruningSync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in pruningService })

        try await pruningSync.fullSync(account: account)

        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-2"])
    }

    @Test func fullSyncWithoutAnyHistoryCursorKeepsAccountMarkedForFullSync() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.markAccountSynced(accountID: "acct-1", historyID: "42", needsFullSync: true)

        let service = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1"]),
            ],
            rawThreads: [
                "thread-1": makeRawThread(
                    id: "thread-1",
                    historyID: "",
                    messageID: "msg-1",
                    labels: ["INBOX"],
                    internalDate: "1718107200000",
                    dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.fullSync(account: account)

        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "42")
        #expect(try persistence.accountSyncState(accountID: "acct-1").needsFullSync == true)
    }

    @Test func fullSyncUsesAccountCursorWhenScopeIsEmpty() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.markAccountSynced(accountID: "acct-1", historyID: nil, needsFullSync: true)

        let service = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: []),
            ],
            rawThreads: [:],
            accountHistoryID: "222"
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.fullSync(account: account)

        #expect(await service.calls == [
            "accountHistory",
            "listThreads:INBOX:nil", "listThreads:SENT:nil", "listThreads:STARRED:nil", "listThreads:DRAFT:nil",
            "listThreads:SPAM:nil", "listThreads:TRASH:nil",
        ])
        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "222")
        #expect(try persistence.accountSyncState(accountID: "acct-1").needsFullSync == false)
    }

    @Test func fullSyncEmitsPositiveNewCountOnFirstRunWhenThreadsAreFetched() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        let service = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1", "thread-2"]),
            ],
            rawThreads: [
                "thread-1": makeRawThread(
                    id: "thread-1",
                    historyID: "100",
                    messageID: "msg-1",
                    labels: ["INBOX"],
                    internalDate: "1718107200000",
                    dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
                ),
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "105",
                    messageID: "msg-2",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let recorder = EventRecorder()
        await sync.observeEvents { event in recorder.record(event) }

        try await sync.fullSync(account: account)

        #expect(recorder.events == [
            EngineEvent(kind: .syncStart, accountID: account.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .syncProgress, accountID: account.id, threadID: nil, newCount: nil, completedCount: 1, totalCount: 2),
            EngineEvent(kind: .syncProgress, accountID: account.id, threadID: nil, newCount: nil, completedCount: 2, totalCount: 2),
            EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: 2, isFullSync: true),
        ])
    }

    @Test func fullSyncEmitsZeroNewCountWhenRepeatedRunChangesNothing() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        let rawThreads = [
            "thread-1": makeRawThread(
                id: "thread-1",
                historyID: "100",
                messageID: "msg-1",
                labels: ["INBOX"],
                internalDate: "1718107200000",
                dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
            ),
        ]
        let firstService = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1"])],
            rawThreads: rawThreads
        )
        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in firstService })
            .fullSync(account: account)

        let secondService = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1"])],
            rawThreads: rawThreads
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in secondService })
        let recorder = EventRecorder()
        await sync.observeEvents { event in recorder.record(event) }

        try await sync.fullSync(account: account)

        #expect(recorder.events.last == EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: 0, isFullSync: true))
    }

    /// Change detection compares the Inbox's order, not only its membership: a thread that moves
    /// to the top because a newer message arrived is a visible change.
    @Test func fullSyncReportsAChangeWhenOnlyTheInboxOrderChanges() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        func thread(_ id: String, historyID: String, internalDate: String, dateHeader: String) -> GmailRawThread {
            makeRawThread(id: id, historyID: historyID, messageID: "msg-\(id)-\(historyID)", labels: ["INBOX"], internalDate: internalDate, dateHeader: dateHeader)
        }
        let older = thread("thread-1", historyID: "100", internalDate: "1718107200000", dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000")
        let newer = thread("thread-2", historyID: "101", internalDate: "1718110800000", dateHeader: "Tue, 11 Jun 2024 11:00:00 +0000")
        let firstService = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-2", "thread-1"])],
            rawThreads: ["thread-1": older, "thread-2": newer]
        )
        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in firstService })
            .fullSync(account: account)
        #expect(try persistence.threadProjection(accountID: account.id, mailbox: .inbox).map(\.id) == ["thread-2", "thread-1"])

        let bumped = thread("thread-1", historyID: "102", internalDate: "1718114400000", dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000")
        let secondService = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1", "thread-2"])],
            rawThreads: ["thread-1": bumped, "thread-2": newer]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in secondService })
        let recorder = EventRecorder()
        await sync.observeEvents { event in recorder.record(event) }

        try await sync.fullSync(account: account)

        #expect(try persistence.threadProjection(accountID: account.id, mailbox: .inbox).map(\.id) == ["thread-1", "thread-2"])
        #expect(recorder.events.last == EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: 2, isFullSync: true))
    }

    /// A full sync that only prunes — the remote mailbox emptied out, so zero
    /// threads are fetched but a locally-cached thread gets removed — must
    /// still tell listeners something changed. Otherwise `didChange` is true
    /// (the projection shrank) while `newCount` reports 0, which is
    /// indistinguishable from "nothing happened" and MailStore never
    /// reloads to reflect the deletion.
    @Test func fullSyncEmitsPositiveNewCountWhenPruningRemovesAllThreadsWithZeroFetched() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        let seedService = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-1"])],
            rawThreads: [
                "thread-1": makeRawThread(
                    id: "thread-1",
                    historyID: "100",
                    messageID: "msg-1",
                    labels: ["INBOX"],
                    internalDate: "1718107200000",
                    dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
                ),
            ]
        )
        try await NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in seedService })
            .fullSync(account: account)
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-1"])

        let emptyingService = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: [])],
            rawThreads: [:]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in emptyingService })
        let recorder = EventRecorder()
        await sync.observeEvents { event in recorder.record(event) }

        try await sync.fullSync(account: account)

        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).isEmpty)
        let completed = recorder.events.last
        #expect(completed?.kind == .syncCompleted)
        #expect((completed?.newCount ?? 0) >= 1)
        #expect(completed?.isFullSync == true)
    }

    @Test func fullSyncSweepsEveryMailboxLabelDedupesSharedThreadsAndFlagsSpamTrash() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        let service = RecordingSyncService(
            threadPagesByLabel: [
                "INBOX": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-inbox"])],
                "SENT": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-shared"])],
                "DRAFT": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-shared"])],
                "SPAM": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-spam"])],
                "TRASH": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-trash"])],
            ],
            rawThreads: [
                "thread-inbox": makeRawThread(
                    id: "thread-inbox",
                    historyID: "100",
                    messageID: "msg-inbox",
                    labels: ["INBOX"],
                    internalDate: "1718107200000",
                    dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
                ),
                "thread-shared": makeRawThread(
                    id: "thread-shared",
                    historyID: "101",
                    messageID: "msg-shared",
                    labels: ["SENT", "DRAFT"],
                    internalDate: "1718107260000",
                    dateHeader: "Tue, 11 Jun 2024 10:01:00 +0000"
                ),
                "thread-spam": makeRawThread(
                    id: "thread-spam",
                    historyID: "102",
                    messageID: "msg-spam",
                    labels: ["SPAM"],
                    internalDate: "1718107320000",
                    dateHeader: "Tue, 11 Jun 2024 10:02:00 +0000"
                ),
                "thread-trash": makeRawThread(
                    id: "thread-trash",
                    historyID: "103",
                    messageID: "msg-trash",
                    labels: ["TRASH"],
                    internalDate: "1718107380000",
                    dateHeader: "Tue, 11 Jun 2024 10:03:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.fullSync(account: account)

        #expect(await service.requestedLabelIDLists == [["INBOX"], ["SENT"], ["STARRED"], ["DRAFT"], ["SPAM"], ["TRASH"]])
        #expect(await service.includeSpamTrashByCall == [false, false, false, false, true, true])
        #expect(await service.calls.filter { $0 == "fetchThread:thread-shared" }.count == 1)
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-inbox"])
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .sent).map(\.id) == ["thread-shared"])
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .drafts).map(\.id) == ["thread-shared"])
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .spam).map(\.id) == ["thread-spam"])
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .trash).map(\.id) == ["thread-trash"])
    }

    @Test func draftEditedElsewhereRefreshesTheDraftMailboxSnippet() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)

        for (historyID, messageID, body) in [
            ("100", "draft-message-1", "Original draft body"),
            ("101", "draft-message-2", "Edited on another Gmail client"),
        ] {
            let service = RecordingSyncService(
                threadPagesByLabel: [
                    "DRAFT": [try decodeThreadPage(nextPageToken: nil, threadIDs: ["draft-thread"])],
                ],
                rawThreads: [
                    "draft-thread": makeRawThread(
                        id: "draft-thread",
                        historyID: historyID,
                        messageID: messageID,
                        labels: ["DRAFT"],
                        internalDate: "1718107200000",
                        dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000",
                        body: body
                    ),
                ]
            )
            try await NativeMailSyncEngine(
                persistence: persistence,
                serviceFactory: { _ in service }
            ).fullSync(account: account)
        }

        #expect(try persistence.threadProjection(
            accountID: account.id,
            mailbox: .drafts
        ).first?.snippet == "Edited on another Gmail client")
    }

    @Test func incrementalSyncFetchesChangedThreadsAdvancesHistoryAndEmitsEvents() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        try persistence.setMetaValue(
            accountID: "",
            key: "ai_classification_enabled",
            value: "1"
        )
        let provider = SyncClassificationProvider(result: .personal)
        let coordinator = MailIntelligenceCoordinator(
            provider: provider,
            persistence: persistence,
            classificationEnabled: { true }
        )
        let service = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-1",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-2",
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "120",
                    messageID: "msg-2",
                    labels: ["INBOX", "IMPORTANT"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(
            persistence: persistence,
            serviceFactory: { _ in service },
            intelligenceCoordinator: coordinator
        )
        let account = testAccount
        let recorder = EventRecorder()
        await sync.observeEvents { event in
            recorder.record(event)
        }

        try await sync.sync(account: account)
        await coordinator.waitForClassification()

        #expect(await service.calls == ["history:100:nil", "fetchThread:thread-2"])
        #expect(await provider.gmailImportantInputs == [true])
        #expect(try persistence.intelligenceCategory(
            accountID: account.id,
            threadID: "thread-2"
        ) == .personal)
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-2"])
        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "120")
        #expect(recorder.events == [
            EngineEvent(kind: .syncStart, accountID: account.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: "thread-2", newCount: nil),
            EngineEvent(kind: .newMail, accountID: account.id, threadID: "thread-2", newCount: 1),
            EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: 1),
        ])
    }

    @Test func incrementalSyncDedupesChangedThreadsAcrossHistoryPages() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: "page-2",
                    history: [[
                        "id": "hist-1",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-2",
                            ],
                        ]],
                    ]]
                ),
                try decodeHistoryPage(
                    historyID: "125",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-2",
                        "labelsAdded": [[
                            "message": [
                                "id": "msg-2b",
                                "threadId": "thread-2",
                            ],
                        ]],
                    ], [
                        "id": "hist-3",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-3",
                                "threadId": "thread-3",
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "120",
                    messageID: "msg-2",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
                "thread-3": makeRawThread(
                    id: "thread-3",
                    historyID: "125",
                    messageID: "msg-3",
                    labels: ["INBOX"],
                    internalDate: "1718118000000",
                    dateHeader: "Tue, 11 Jun 2024 13:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.sync(account: testAccount)

        #expect(await service.calls == [
            "history:100:nil",
            "fetchThread:thread-2",
            "history:100:page-2",
            "fetchThread:thread-3",
        ])
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-3", "thread-2"])
        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "125")
    }

    @Test func incrementalSyncReloadsLabelOrDeleteOnlyChangesWithoutReportingNewMail() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let provider = SyncClassificationProvider(result: .notifications)
        let coordinator = MailIntelligenceCoordinator(
            provider: provider,
            persistence: persistence,
            classificationEnabled: { true }
        )
        let service = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-1",
                        "labelsRemoved": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-2",
                            ],
                        ]],
                    ], [
                        "id": "hist-2",
                        "messagesDeleted": [[
                            "message": [
                                "id": "msg-3",
                                "threadId": "thread-3",
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "120",
                    messageID: "msg-2",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
                "thread-3": makeRawThread(
                    id: "thread-3",
                    historyID: "120",
                    messageID: "msg-3",
                    labels: ["INBOX"],
                    internalDate: "1718118000000",
                    dateHeader: "Tue, 11 Jun 2024 13:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(
            persistence: persistence,
            serviceFactory: { _ in service },
            intelligenceCoordinator: coordinator
        )
        let recorder = EventRecorder()
        await sync.observeEvents { event in
            recorder.record(event)
        }

        try await sync.sync(account: testAccount)
        await coordinator.waitForClassification()

        #expect(await service.calls == ["history:100:nil", "fetchThread:thread-2", "fetchThread:thread-3"])
        #expect(await provider.classificationCallCount == 0)
        #expect(recorder.events == [
            EngineEvent(kind: .syncStart, accountID: testAccount.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: testAccount.id, threadID: "thread-2", newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: testAccount.id, threadID: "thread-3", newCount: nil),
            EngineEvent(kind: .syncCompleted, accountID: testAccount.id, threadID: nil, newCount: 0),
        ])
    }

    @Test func incrementalSyncCountsDistinctAddedMessageIDsWithinOneThread() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-1",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-2",
                            ],
                        ], [
                            "message": [
                                "id": "msg-3",
                                "threadId": "thread-2",
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "120",
                    messageID: "msg-3",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let recorder = EventRecorder()
        await sync.observeEvents { event in
            recorder.record(event)
        }

        try await sync.sync(account: testAccount)

        #expect(await service.calls == ["history:100:nil", "fetchThread:thread-2"])
        #expect(recorder.events == [
            EngineEvent(kind: .syncStart, accountID: testAccount.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: testAccount.id, threadID: "thread-2", newCount: nil),
            EngineEvent(kind: .newMail, accountID: testAccount.id, threadID: "thread-2", newCount: 2),
            EngineEvent(kind: .syncCompleted, accountID: testAccount.id, threadID: nil, newCount: 2),
        ])
    }

    @Test func incrementalSyncCountsOnlyInboxVisibleAddedMessages() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-1",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-2",
                                "labelIds": ["INBOX"],
                            ],
                        ], [
                            "message": [
                                "id": "msg-3",
                                "threadId": "thread-3",
                                "labelIds": ["SENT"],
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "120",
                    messageID: "msg-2",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
                "thread-3": makeRawThread(
                    id: "thread-3",
                    historyID: "120",
                    messageID: "msg-3",
                    labels: ["SENT"],
                    internalDate: "1718118000000",
                    dateHeader: "Tue, 11 Jun 2024 13:00:00 +0000"
                ),
            ]
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let recorder = EventRecorder()
        await sync.observeEvents { event in
            recorder.record(event)
        }

        try await sync.sync(account: testAccount)

        #expect(await service.calls == ["history:100:nil", "fetchThread:thread-2", "fetchThread:thread-3"])
        #expect(recorder.events.last == EngineEvent(kind: .syncCompleted, accountID: testAccount.id, threadID: nil, newCount: 1))
    }

    /// A thread that stays missing after one retry was deleted in Gmail. It is removed locally;
    /// resyncing the whole mailbox for it on every pass was the old, expensive behavior.
    @Test func incrementalSyncPermanentThread404RemovesTheThreadAndAdvancesCursor() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            threadPages: [
                try decodeThreadPage(nextPageToken: nil, threadIDs: []),
            ],
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-1",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-gone",
                                "labelIds": ["INBOX"],
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [:],
            rawThreadErrors: [
                "thread-gone": GmailServiceError.requestFailed(GmailRequestFailure(outcome: .permanentFailure, statusCode: 404, summary: "status=404 headers=[] body=<redacted:0 bytes>"))
            ],
            accountHistoryID: "130"
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.sync(account: testAccount)

        #expect(await service.calls == [
            "history:100:nil",
            "fetchThread:thread-gone",
            "fetchThread:thread-gone",
        ])
        #expect(try persistence.threadProjection(accountID: "acct-1", threadID: "thread-gone") == nil)
        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == "120")
        #expect(try persistence.accountSyncState(accountID: "acct-1").needsFullSync == false)
    }

    @Test func permanentHistory404ClearsNumericCursorAndKeepsNeedsFullSyncAfterEmptyFallback() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: [])],
            rawThreads: [:],
            historyError: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .permanentFailure, statusCode: 404, summary: "status=404 headers=[] body=<redacted:0 bytes>"))
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })

        try await sync.sync(account: testAccount)

        #expect(await service.calls == [
            "history:100:nil",
            "accountHistory",
            "listThreads:INBOX:nil", "listThreads:SENT:nil", "listThreads:STARRED:nil", "listThreads:DRAFT:nil",
            "listThreads:SPAM:nil", "listThreads:TRASH:nil",
        ])
        #expect(try persistence.accountSyncState(accountID: "acct-1").historyID == nil)
        #expect(try persistence.accountSyncState(accountID: "acct-1").needsFullSync == true)
    }

    @Test func permanentHistory404FallbackEmitsBroadReloadEventWhenFullSyncChangesPersistence() async throws {
        let persistence = try seededPersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            threadPages: [try decodeThreadPage(nextPageToken: nil, threadIDs: ["thread-9"])],
            rawThreads: [
                "thread-9": makeRawThread(
                    id: "thread-9",
                    historyID: "140",
                    messageID: "msg-9",
                    labels: ["INBOX"],
                    internalDate: "1718121600000",
                    dateHeader: "Tue, 11 Jun 2024 14:00:00 +0000"
                ),
            ],
            historyError: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .permanentFailure, statusCode: 404, summary: "status=404 headers=[] body=<redacted:0 bytes>"))
        )
        let sync = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let recorder = EventRecorder()
        await sync.observeEvents { event in
            recorder.record(event)
        }

        try await sync.sync(account: testAccount)

        #expect(await service.calls == [
            "history:100:nil", "accountHistory", "listThreads:INBOX:nil", "listThreads:SENT:nil",
            "listThreads:STARRED:nil", "listThreads:DRAFT:nil", "listThreads:SPAM:nil", "listThreads:TRASH:nil",
            "fetchThread:thread-9",
        ])
        #expect(try persistence.threadProjection(accountID: "acct-1", mailbox: .inbox).map(\.id) == ["thread-9"])
        #expect(recorder.events == [
            EngineEvent(kind: .syncStart, accountID: testAccount.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: testAccount.id, threadID: nil, newCount: nil),
            // The fallback's completion is a full-sync backfill: its
            // notification silence must be structural (isFullSync: true),
            // not an accident of a hardcoded newCount of 0.
            EngineEvent(kind: .syncCompleted, accountID: testAccount.id, threadID: nil, newCount: 0, isFullSync: true),
        ])
    }
}

actor RecordingSyncService: NativeGmailSyncService {
    private var threadPagesByLabel: [String: [GmailRawThreadPage]]
    private let historyPages: [GmailRawHistoryPage]
    private let rawThreads: [String: GmailRawThread]
    private let rawThreadErrors: [String: GmailServiceError]
    private let historyError: GmailServiceError?
    private let accountHistoryID: String?
    private(set) var calls: [String] = []
    private(set) var fullThreadFetches: [String] = []
    private(set) var metadataThreadFetches: [String] = []
    private(set) var requestedLabelIDLists: [[String]] = []
    private(set) var includeSpamTrashByCall: [Bool] = []
    private var threadPageIndexByLabel: [String: Int] = [:]
    private var historyPageIndex = 0

    init(
        threadPages: [GmailRawThreadPage] = [],
        threadPagesByLabel: [String: [GmailRawThreadPage]] = [:],
        historyPages: [GmailRawHistoryPage] = [],
        rawThreads: [String: GmailRawThread],
        rawThreadErrors: [String: GmailServiceError] = [:],
        historyError: GmailServiceError? = nil,
        accountHistoryID: String? = nil
    ) {
        var mergedPages = threadPagesByLabel
        if !threadPages.isEmpty {
            mergedPages["INBOX"] = threadPages
        }
        self.threadPagesByLabel = mergedPages
        self.historyPages = historyPages
        self.rawThreads = rawThreads
        self.rawThreadErrors = rawThreadErrors
        self.historyError = historyError
        self.accountHistoryID = accountHistoryID
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        let label = labelIDs.first ?? "UNKNOWN"
        calls.append("listThreads:\(label):\(pageToken ?? "nil")")
        requestedLabelIDLists.append(labelIDs)
        includeSpamTrashByCall.append(includeSpamTrash)
        let index = threadPageIndexByLabel[label, default: 0]
        threadPageIndexByLabel[label] = index + 1
        let pages = threadPagesByLabel[label] ?? []
        if index < pages.count {
            return pages[index]
        }
        return try decodeThreadPage(nextPageToken: nil, threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        calls.append("fetchThread:\(id)")
        fullThreadFetches.append(id)
        return try rawThread(id: id)
    }

    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread {
        calls.append("fetchThread:\(id)")
        metadataThreadFetches.append(id)
        return try rawThread(id: id)
    }

    private func rawThread(id: String) throws -> GmailRawThread {
        if let error = rawThreadErrors[id] {
            throw error
        }
        guard let thread = rawThreads[id] else {
            throw TestSyncError.missingThread(id)
        }
        return thread
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        calls.append("history:\(startHistoryID):\(pageToken ?? "nil")")
        if let historyError {
            throw historyError
        }
        let page = historyPages[historyPageIndex]
        historyPageIndex += 1
        return page
    }

    func fetchAccountHistoryID() async throws -> String? {
        calls.append("accountHistory")
        return accountHistoryID
    }
}

private actor SyncClassificationProvider: MailIntelligenceProviding {
    nonisolated let availability: MailIntelligenceAvailability = .available
    private let result: MailIntelligenceCategory
    private(set) var classificationCallCount = 0
    private(set) var gmailImportantInputs: [Bool] = []

    init(result: MailIntelligenceCategory) {
        self.result = result
    }

    func classify(
        subject: String,
        bodyText: String?,
        gmailImportant: Bool
    ) async throws -> MailIntelligenceCategory {
        classificationCallCount += 1
        gmailImportantInputs.append(gmailImportant)
        return result
    }

    nonisolated func summarize(
        subject: String,
        bodyText: String,
        languageCode: String?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

actor ConcurrencyTrackingSyncService: NativeGmailSyncService {
    private let threadIDs: [String]
    private let rawThreads: [String: GmailRawThread]
    private let suspendFetches: Bool
    private let failingThreadID: String?
    private var fetchContinuations: [CheckedContinuation<Void, Never>] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var activeFetches = 0
    private(set) var maximumFetchesInFlight = 0
    private(set) var fetchedThreadIDs: [String] = []
    private(set) var cancelledFetchCount = 0

    init(
        threadIDs: [String],
        suspendFetches: Bool = false,
        failingThreadID: String? = nil
    ) {
        self.threadIDs = threadIDs
        self.suspendFetches = suspendFetches
        self.failingThreadID = failingThreadID
        self.rawThreads = Dictionary(uniqueKeysWithValues: threadIDs.enumerated().map { index, id in
            (id, makeRawThread(
                id: id,
                historyID: String(100 + index),
                messageID: "message-\(index)",
                labels: ["INBOX"],
                internalDate: String(1_718_107_200_000 + index * 1_000),
                dateHeader: "Tue, 11 Jun 2024 10:00:00 +0000"
            ))
        })
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeThreadPage(
            nextPageToken: nil,
            threadIDs: labelIDs == ["INBOX"] ? threadIDs : []
        )
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        activeFetches += 1
        maximumFetchesInFlight = max(maximumFetchesInFlight, activeFetches)
        fetchedThreadIDs.append(id)
        resumeSatisfiedWaiters()
        defer { activeFetches -= 1 }

        do {
            if suspendFetches {
                await withCheckedContinuation { fetchContinuations.append($0) }
            } else if id == failingThreadID {
                try await Task.sleep(for: .milliseconds(10))
                throw TestSyncError.intentionalFailure
            } else if failingThreadID != nil {
                try await Task.sleep(for: .seconds(1))
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        } catch is CancellationError {
            cancelledFetchCount += 1
            throw CancellationError()
        }
        try Task.checkCancellation()
        guard let thread = rawThreads[id] else { throw TestSyncError.missingThread(id) }
        return thread
    }

    func listRawHistoryPage(
        startHistoryID: UInt64,
        pageToken: String?,
        historyTypes: [String]
    ) async throws -> GmailRawHistoryPage {
        throw TestSyncError.missingThread("history")
    }

    func waitUntilFetchesStarted(_ count: Int) async {
        guard fetchedThreadIDs.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func resumeFetches() {
        let continuations = fetchContinuations
        fetchContinuations.removeAll()
        continuations.forEach { $0.resume() }
    }

    private func resumeSatisfiedWaiters() {
        let satisfied = waiters.filter { fetchedThreadIDs.count >= $0.count }
        waiters.removeAll { fetchedThreadIDs.count >= $0.count }
        satisfied.forEach { $0.continuation.resume() }
    }
}

final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [EngineEvent] = []

    func record(_ event: EngineEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    var events: [EngineEvent] {
        lock.lock()
        let events = storage
        lock.unlock()
        return events
    }
}

private enum TestSyncError: Error, Equatable {
    case missingThread(String)
    case intentionalFailure
}

let testAccount = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")

func seededPersistence(historyID: String?, needsFullSync: Bool) throws -> MailPersistenceController {
    let persistence = try MailPersistenceController(inMemory: true)
    try persistence.upsertAccount(testAccount, makeActive: true)
    try persistence.markAccountSynced(accountID: testAccount.id, historyID: historyID, needsFullSync: needsFullSync)
    return persistence
}

func makeRawThread(
    id: String,
    historyID: String,
    messageID: String,
    labels: [String],
    internalDate: String,
    dateHeader: String,
    body: String? = nil
) -> GmailRawThread {
    try! decodeThread([
        "id": id,
        "historyId": historyID,
        "messages": [[
            "id": messageID,
            "threadId": id,
            "labelIds": labels,
            "internalDate": internalDate,
            "snippet": body ?? id,
            "payload": [
                "mimeType": "multipart/alternative",
                "headers": [
                    ["name": "Subject", "value": "Status update"],
                    ["name": "From", "value": "Ada Lovelace <ada@example.com>"],
                    ["name": "To", "value": "Grace Hopper <grace@example.com>"],
                    ["name": "Date", "value": dateHeader],
                    ["name": "Message-ID", "value": "<\(messageID)@example.test>"],
                ],
                "parts": [[
                    "partId": "0",
                    "mimeType": "text/html",
                    "body": [
                        "data": htmlBodyData("<div><script>alert('x')</script><p>\(body ?? id)</p></div>"),
                        "size": 0,
                    ],
                ]],
            ],
        ]],
    ])
}

private func makeMalformedRawThread(id: String, historyID: String, messageID: String, labels: [String]) -> GmailRawThread {
    try! decodeThread([
        "id": id,
        "historyId": historyID,
        "messages": [[
            "id": messageID,
            "threadId": id,
            "labelIds": labels,
            "internalDate": "1718114400000",
        ]],
    ])
}

private func htmlBodyData(_ html: String) -> String {
    Data(html.utf8)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func decodeThreadPage(nextPageToken: String?, threadIDs: [String]) throws -> GmailRawThreadPage {
    var json: [String: Any] = [
        "threads": threadIDs.map { ["id": $0] },
    ]
    if let nextPageToken {
        json["nextPageToken"] = nextPageToken
    }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawThreadPage.self, from: data)
}

private func decodeThread(_ json: [String: Any]) throws -> GmailRawThread {
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawThread.self, from: data)
}

func decodeHistoryPage(historyID: String, nextPageToken: String?, history: [[String: Any]]) throws -> GmailRawHistoryPage {
    var json: [String: Any] = [
        "historyId": historyID,
        "history": history,
    ]
    if let nextPageToken {
        json["nextPageToken"] = nextPageToken
    }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawHistoryPage.self, from: data)
}
