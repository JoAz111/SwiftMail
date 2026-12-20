// SPDX-License-Identifier: MIT

import Foundation

extension NativeMailSyncEngine {
    func performFullSync(
        account: Account,
        emitLifecycleEvents: Bool,
        allowEmptyHistoryToClearFullSync: Bool
    ) async throws -> Bool {
        let beforeSnapshot = try syncSnapshot(accountID: account.id)
        AppSignposts.fullSyncStarted()

        if emitLifecycleEvents {
            emit(EngineEvent(kind: .syncStart, accountID: account.id, threadID: nil, newCount: nil))
        }

        do {
            let service = serviceFactory(account)
            // Read the cursor before listing. Changes Gmail records while the listing and fetches
            // run are then replayed by the next incremental pass instead of falling behind it.
            let fetchedHistoryID = try await service.fetchAccountHistoryID()
            let seed = try await listInitialPages(account, service: service, emitLifecycleEvents: emitLifecycleEvents)
            try await importInitialPages(seed, account: account, service: service, emitLifecycleEvents: emitLifecycleEvents)
            let pendingCheckpoints = seed.checkpoints
            let fetchedThreadIDs = seed.ids
            let inboxListingCompleted = seed.complete

            // A crash before commit must never leave a cursor beyond missing mail.
            for (scope, checkpoint) in pendingCheckpoints {
                try setRemoteCheckpoint(checkpoint, accountID: account.id, scope: scope)
            }
            // After an expired cursor an absent Inbox row can still belong in
            // All Mail. The repair pass below checks its actual Gmail state.
            if inboxListingCompleted,
               try persistence.metaValue(accountID: account.id, key: Self.historyRepairKey) == nil {
                try persistence.pruneInboxThreads(accountID: account.id, keepingThreadIDs: fetchedThreadIDs)
            }
            let existingState = try persistence.accountSyncState(accountID: account.id)
            let resolvedHistoryID = fetchedHistoryID ?? existingState.historyID
            let needsFullSync: Bool
            if resolvedHistoryID == nil {
                needsFullSync = true
            } else if fetchedHistoryID != nil {
                needsFullSync = false
            } else {
                needsFullSync = allowEmptyHistoryToClearFullSync ? false : existingState.needsFullSync
            }

            try persistence.markAccountSynced(accountID: account.id, historyID: resolvedHistoryID, needsFullSync: needsFullSync)
            let didChange = try syncSnapshot(accountID: account.id) != beforeSnapshot
            if emitLifecycleEvents {
                // A prune-only sync (mailbox emptied remotely) fetches zero
                // threads but still changes the local projection — report at
                // least 1 so listeners don't mistake the deletion for a no-op.
                emit(EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: didChange ? max(1, fetchedThreadIDs.count) : 0, isFullSync: true))
            }
            AppSignposts.fullSyncCompleted()
            return didChange
        } catch {
            AppSignposts.fullSyncFailed()
            if emitLifecycleEvents {
                emit(EngineEvent(kind: .syncError, accountID: account.id, threadID: nil, newCount: nil))
            }
            throw error
        }
    }

    /// Four reads in flight, one serial consumer. Only the thread endpoint
    /// can report a missing conversation. All other failures stop the page.
    static func fetchFullSyncThreads(
        ids: [String],
        service: any NativeGmailSyncService,
        maxConcurrent: Int = 4,
        beginRead: @escaping @Sendable () throws -> Int64,
        metadata: Bool = false,
        cached: [String: Set<String>] = [:],
        onMissing: ((String) -> Void)? = nil,
        consume: (GmailRawThread, Int64) async throws -> Void
    ) async throws {
        guard !ids.isEmpty else { return }
        typealias Result = (String, GmailRawThread?, Int64)
        let skipMissing = onMissing != nil
        let read: @Sendable (String) async throws -> Result = { id in
            try Task.checkCancellation()
            let epoch = try beginRead()
            do {
                let thread = try await (metadata ? service.fetchRawThreadMetadata(id: id)
                                                 : service.fetchChangedThread(id: id, cached: cached[id] ?? []))
                guard thread.id == id else { throw GmailServiceError.invalidPayload("Thread mismatch") }
                return (id, thread, epoch)
            } catch GmailServiceError.requestFailed(let failure)
                where skipMissing && failure.statusCode == 404 && failure.outcome == .permanentFailure {
                return (id, nil, epoch)
            }
        }
        var iterator = ids.makeIterator()
        try await withThrowingTaskGroup(of: Result.self) { group in
            for _ in 0..<min(max(1, maxConcurrent), ids.count) {
                if let id = iterator.next() { group.addTask { try await read(id) } }
            }
            while let (id, thread, epoch) = try await group.next() {
                try Task.checkCancellation()
                if let thread { try await consume(thread, epoch) } else { onMissing?(id) }
                if let next = iterator.next() { group.addTask { try await read(next) } }
            }
        }
    }

    static func fetchMetadataThreads(
        ids: [String], service: any NativeGmailSyncService,
        beginRead: @escaping @Sendable () throws -> Int64,
        consume: (GmailRawThread, Int64) throws -> Void
    ) async throws {
        try await fetchFullSyncThreads(ids: ids, service: service, beginRead: beginRead, metadata: true, consume: consume)
    }

    @discardableResult
    func upsertFetchedThread(
        id: String,
        account: Account,
        service: any NativeGmailSyncService,
        classifyAsNewMail: Bool = false
    ) async throws -> MailSyncThreadSnapshot {
        let snapshot = try await fetchSnapshot(id: id, account: account, service: service)
        try persistence.upsertSyncedThread(snapshot)
        if classifyAsNewMail {
            await intelligenceCoordinator?.enqueueClassification(forNewMail: snapshot)
        }
        return snapshot
    }

    /// Reads one thread from Gmail, taking its epoch immediately before the request.
    private func fetchSnapshot(
        id: String,
        account: Account,
        service: any NativeGmailSyncService
    ) async throws -> MailSyncThreadSnapshot {
        let cached: Set<String> = account.isMicrosoft ? [] :
            try persistence.hydratedMessageIDs(accountID: account.id, threadIDs: [id])[id] ?? []
        let fetchEpoch = try persistence.beginSyncRead()
        let rawThread = try await service.fetchChangedThread(id: id, cached: cached)
        guard rawThread.id == id else { throw GmailServiceError.invalidPayload("Thread mismatch") }
        return try mapper.snapshot(from: rawThread, accountID: account.id, fetchEpoch: fetchEpoch,
                                   contentMode: .reusing(cached))
    }

    private struct Seed {
        let ids: Set<String>
        let ordered: [String]
        let firstScreen: Set<String>
        let checkpoints: [(NativeRemoteThreadScope, AllMailBackfillCheckpoint)]
        let complete: Bool
    }

    private func listInitialPages(_ account: Account, service: any NativeGmailSyncService,
                                  emitLifecycleEvents: Bool) async throws -> Seed {
        var fetchedThreadIDs = Set<String>()
        var orderedThreadIDs = [String]()
        var inboxListingCompleted = false

        var pendingCheckpoints = [(NativeRemoteThreadScope, AllMailBackfillCheckpoint)]()
        var firstScreen = Set<String>()

        // Seed one recent page per system view. Inbox gets enough IDs to
        // provide the durable first-content seed; older metadata is
        // fetched only when native scroll visibility reaches the cache
        // boundary.
        for labelID in ["INBOX", "SENT", "STARRED", "DRAFT", "SPAM", "TRASH"] {
            let scope = NativeRemoteThreadScope.label(
                labelID,
                includeSpamTrash: labelID == "SPAM" || labelID == "TRASH"
            )
            let page = try await service.listRawThreadPage(
                labelIDs: [labelID],
                maxResults: labelID == "INBOX" ? Self.initialContentSeedLimit : 50, pageToken: nil,
                query: nil, includeSpamTrash: scope.includeSpamTrash
            )

            for summary in page.threads {
                guard fetchedThreadIDs.insert(summary.id).inserted else { continue }
                orderedThreadIDs.append(summary.id)
            }

            let nextPageToken = page.nextPageToken?.isEmpty == false
                ? page.nextPageToken
                : nil
            let checkpoint = AllMailBackfillCheckpoint(
                version: 1,
                pageToken: nextPageToken,
                completed: nextPageToken == nil
            )
            pendingCheckpoints.append((scope, checkpoint))
            guard labelID == "INBOX" else { continue }
            inboxListingCompleted = checkpoint.completed
            // Publish the first local Inbox transaction before listing other
            // labels. Older rows can hydrate on demand while this pass runs.
            let ids = Array(orderedThreadIDs.prefix(Self.initialContentSeedBatchSize))
            guard !ids.isEmpty else { continue }
            var rows = [MailSyncThreadSnapshot]()
            try await Self.fetchFullSyncThreads(
                ids: ids,
                service: service,
                maxConcurrent: Self.initialContentSeedConcurrency,
                beginRead: beginRead
            ) { raw, epoch in
                rows.append(try mapper.snapshot(
                    from: raw, accountID: account.id, fetchEpoch: epoch, contentMode: .full
                ))
            }
            try Task.checkCancellation()
            try persistence.upsertSyncedThreads(rows)
            firstScreen = Set(rows.map(\.threadID))
            if emitLifecycleEvents && !firstScreen.isEmpty {
                emit(EngineEvent(kind: .emailUpdated, accountID: account.id,
                                 threadID: nil, newCount: nil, isFullSync: true))
            }
        }
        return Seed(ids: fetchedThreadIDs, ordered: orderedThreadIDs, firstScreen: firstScreen,
                    checkpoints: pendingCheckpoints, complete: inboxListingCompleted)
    }

    private func importInitialPages(_ seed: Seed, account: Account, service: any NativeGmailSyncService,
                                    emitLifecycleEvents: Bool) async throws {
        let mapper = self.mapper
        let orderedThreadIDs = seed.ordered
        let firstScreen = seed.firstScreen
        let makeSnapshot: (GmailRawThread, Int64, MailSyncContentMode) throws -> MailSyncThreadSnapshot = {
            rawThread,
            fetchEpoch,
            contentMode in
            try mapper.snapshot(
                from: rawThread, accountID: account.id, fetchEpoch: fetchEpoch,
                contentMode: contentMode
            )
        }

        // Keep the offline seed for the most recent conversations. Commit
        // progress only after the database has accepted each bounded batch.
        let contentIDs = orderedThreadIDs.prefix(Self.initialContentSeedLimit)
            .filter { !firstScreen.contains($0) }
        let metadataIDs = Array(orderedThreadIDs.dropFirst(Self.initialContentSeedLimit))
        var committedCount = firstScreen.count
        for (ids, mode) in [(contentIDs, MailSyncContentMode.full), (metadataIDs, .metadata)] {
            let size = mode == .full ? Self.initialContentSeedBatchSize : 40
            for start in stride(from: 0, to: ids.count, by: size) {
                let batch = Array(ids[start..<min(start + size, ids.count)])
                var snapshots = [MailSyncThreadSnapshot]()
                if mode == .full {
                    try await Self.fetchFullSyncThreads(
                        ids: batch, service: service,
                        maxConcurrent: Self.initialContentSeedConcurrency,
                        beginRead: beginRead
                    ) { raw, epoch in
                        snapshots.append(try makeSnapshot(raw, epoch, mode))
                    }
                } else {
                    try await Self.fetchMetadataThreads(
                        ids: batch, service: service, beginRead: beginRead
                    ) { raw, epoch in
                        snapshots.append(try makeSnapshot(raw, epoch, mode))
                    }
                }
                try Task.checkCancellation()
                try persistence.upsertSyncedThreads(snapshots)
                committedCount += snapshots.count
                if emitLifecycleEvents {
                    emit(EngineEvent(kind: .syncProgress, accountID: account.id,
                                     threadID: nil, newCount: nil, completedCount: committedCount,
                                     totalCount: orderedThreadIDs.count))
                }
            }
        }
    }
}
