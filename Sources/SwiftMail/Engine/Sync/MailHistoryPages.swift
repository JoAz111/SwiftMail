// SPDX-License-Identifier: MIT

import Foundation

extension NativeMailSyncEngine {
    func fullSync(account: Account) async throws {
        _ = try await performFullSync(account: account, emitLifecycleEvents: true, allowEmptyHistoryToClearFullSync: false)
    }

    /// Compatibility wrapper for the historical All Mail backfill entrypoint.
    /// New production callers request pages only when the viewport reaches the
    /// local cache edge.
    @discardableResult
    func backfillAllMailPage(account: Account) async throws -> Int {
        let result = try await loadRemoteThreadPage(account: account, scope: .allMail)
        if result.insertedCount > 0 {
            emit(EngineEvent(
                kind: .syncCompleted,
                accountID: account.id,
                threadID: nil,
                newCount: result.insertedCount,
                isFullSync: true
            ))
        }
        return result.insertedCount
    }

    func remoteThreadPageHasMore(
        accountID: Account.ID,
        scope: NativeRemoteThreadScope
    ) throws -> Bool {
        return try !remoteCheckpoint(accountID: accountID, scope: scope).completed
    }

    /// Downloads one Gmail ID page and persists only thread/message metadata.
    /// Message bodies are fetched later for the small visible warm set.
    func loadRemoteThreadPage(
        account: Account,
        scope: NativeRemoteThreadScope,
        pageSize: Int = 50
    ) async throws -> NativeRemoteThreadPageResult {
        let checkpoint = try remoteCheckpoint(accountID: account.id, scope: scope)
        guard !checkpoint.completed else {
            return NativeRemoteThreadPageResult(insertedCount: 0, hasMore: false)
        }

        let service = serviceFactory(account)
        let page: GmailRawThreadPage
        do {
            page = try await service.listRawThreadPage(
                labelIDs: scope.labelIDs,
                maxResults: min(max(pageSize, 1), 50),
                pageToken: checkpoint.pageToken,
                query: nil,
                includeSpamTrash: scope.includeSpamTrash
            )
        } catch {
            if checkpoint.pageToken != nil, isPermanent400(error) {
                try setRemoteCheckpoint(.initial, accountID: account.id, scope: scope)
            }
            throw error
        }

        var pageIDs = Set<String>()
        let orderedIDs = page.threads.compactMap { summary -> String? in
            pageIDs.insert(summary.id).inserted ? summary.id : nil
        }
        let existingIDs = try persistence.existingThreadIDs(
            accountID: account.id,
            candidates: pageIDs
        )
        let missingIDs = orderedIDs.filter { !existingIDs.contains($0) }
        var snapshots = [MailSyncThreadSnapshot]()
        snapshots.reserveCapacity(missingIDs.count)

        try await Self.fetchMetadataThreads(ids: missingIDs, service: service, beginRead: beginRead) {
            rawThread, fetchEpoch in
            snapshots.append(try mapper.snapshot(
                from: rawThread,
                accountID: account.id,
                fetchEpoch: fetchEpoch,
                contentMode: .metadata
            ))
        }
        try Task.checkCancellation()
        try persistence.upsertSyncedThreads(snapshots)

        let nextPageToken = page.nextPageToken?.isEmpty == false ? page.nextPageToken : nil
        let nextCheckpoint = AllMailBackfillCheckpoint(
            version: 1,
            pageToken: nextPageToken,
            completed: nextPageToken == nil
        )
        try setRemoteCheckpoint(nextCheckpoint, accountID: account.id, scope: scope)
        AppLog.sync.debug(
            "demand page committed metadata=\(snapshots.count, privacy: .public) hasMore=\(!nextCheckpoint.completed, privacy: .public)"
        )
        return NativeRemoteThreadPageResult(
            insertedCount: snapshots.count,
            hasMore: !nextCheckpoint.completed
        )
    }

    /// Replaces a metadata-only row with the complete sanitized conversation.
    func hydrateThread(id: String, account: Account) async throws {
        let service = serviceFactory(account)
        _ = try await upsertFetchedThread(id: id, account: account, service: service)
    }

    /// Reads Gmail's current labels without hydrating message bodies. This is
    /// used only by the bounded legacy mailbox-projection reconciliation; the
    /// caller conditionally applies the result against its original local row.
    func legacyInboxProjectionRemoteState(
        threadID: String,
        account: Account
    ) async throws -> LegacyInboxProjectionRemoteState {
        let service = serviceFactory(account)
        do {
            let rawThread = try await service.fetchRawThreadMetadata(id: threadID)
            guard rawThread.id == threadID else {
                throw GmailServiceError.invalidPayload(
                    "metadata response did not match requested thread"
                )
            }
            let labels = Array(
                Set(rawThread.messages.flatMap(\.labelsForSync))
            ).sorted()
            return .labels(labels)
        } catch {
            if isPermanent404(error) {
                return .missing
            }
            throw error
        }
    }

    /// Runs Gmail's native search grammar and hydrates the returned ID page as
    /// bounded metadata. The selected result alone resolves its full body via
    /// `hydrateThread`, while persisted projections keep opening behavior
    /// identical to an already-synced thread.
    func searchThreads(
        query: String,
        pageToken: String?,
        limit: Int,
        account: Account
    ) async throws -> SearchPage {
        let pageSize = min(max(limit, 1), 25)
        let service = serviceFactory(account)
        let page = try await service.listRawThreadPage(
            labelIDs: [],
            maxResults: pageSize,
            pageToken: pageToken,
            query: query,
            includeSpamTrash: false
        )
        var seenThreadIDs = Set<String>()
        let orderedIDs = page.threads.prefix(pageSize).compactMap { summary in
            seenThreadIDs.insert(summary.id).inserted ? summary.id : nil
        }
        var snapshots = [MailSyncThreadSnapshot]()
        snapshots.reserveCapacity(orderedIDs.count)
        try await Self.fetchMetadataThreads(ids: orderedIDs, service: service, beginRead: beginRead) {
            rawThread, fetchEpoch in
            snapshots.append(try mapper.snapshot(
                from: rawThread,
                accountID: account.id,
                fetchEpoch: fetchEpoch,
                contentMode: .metadata
            ))
        }
        try Task.checkCancellation()
        try persistence.upsertSyncedThreads(snapshots)
        let matches = try persistence.threadProjections(accountID: account.id, threadIDs: orderedIDs)
        let byID = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        let threads = orderedIDs.compactMap { byID[$0] }

        return SearchPage(threads: threads, nextPageToken: page.nextPageToken)
    }
}
