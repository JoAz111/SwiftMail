// SPDX-License-Identifier: MIT

// Coordinates full and Gmail-history incremental synchronization for one account at a
// time, maps fetched threads, persists atomic projections, and emits engine lifecycle
// events. Scheduling and UI cache reloads remain outside this actor.

import Foundation

/// Defines the Gmail reads required by full and history-based native synchronization.
///
/// The protocol keeps pagination, history recovery, and persistence behavior testable without a
/// live account. Implementations must return raw Gmail data; mapping and local projection rules
/// remain in this file and `MailSyncMapper`.
protocol NativeGmailSyncService: Sendable {
    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage
    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data
    func fetchRawThread(id: String) async throws -> GmailRawThread
    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread
    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage
    func fetchAccountHistoryID() async throws -> String?
}

extension NativeGmailSyncService {
    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data { throw AttachmentUnavailable() }

    func resolveBody(_ message: GmailRawMessage) async throws -> GmailRawMessage {
        guard let payload = message.payload, let part = GmailMessageParser.bodyPart(payload),
              let id = part.body?.attachmentId, part.body?.data?.isEmpty != false else { return message }
        var result = message
        let bytes: Data
        do { bytes = try await fetchAttachment(messageID: message.id, attachmentID: id) }
        catch GmailServiceError.requestFailed(let failure) where failure.statusCode == 404 {
            // A stale body part must never be interpreted as a deleted conversation.
            throw AttachmentUnavailable()
        }
        guard part.body?.size == nil || part.body?.size == bytes.count else { throw AttachmentUnavailable() }
        result.bodyBytes = bytes
        return result
    }

    func fetchContentThread(id: String) async throws -> GmailRawThread {
        var thread = try await fetchRawThread(id: id)
        for index in thread.messages.indices {
            do { thread.messages[index] = try await resolveBody(thread.messages[index]) }
            catch is AttachmentUnavailable {
                // Commit the headers. Opening the thread will try hydration again.
                try Task.checkCancellation()
            }
        }
        return thread
    }

    func fetchAccountHistoryID() async throws -> String? { nil }
    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread {
        try await fetchRawThread(id: id)
    }
}

extension GmailService: NativeGmailSyncService {
    func fetchAccountHistoryID() async throws -> String? {
        let profile = try await fetchProfile()
        return profile.historyId?.stringValue
    }
}

enum NativeRemoteThreadScope: Hashable, Sendable {
    case allMail
    case label(String, includeSpamTrash: Bool)

    var labelIDs: [String] {
        switch self {
        case .allMail: []
        case .label(let id, _): [id]
        }
    }

    var includeSpamTrash: Bool {
        switch self {
        case .allMail: false
        case .label(_, let includeSpamTrash): includeSpamTrash
        }
    }
}

struct NativeRemoteThreadPageResult: Equatable, Sendable {
    let insertedCount: Int
    let hasMore: Bool
}

/// Synchronizes one account's Gmail state into the local mail projection.
///
/// Full sync establishes the cache and history baseline; incremental sync consumes Gmail history
/// when possible and falls back to bounded recovery when the history cursor is stale or invalid.
/// The actor serializes sync mutations, while scheduling and UI cache reloads remain outside it.
actor NativeMailSyncEngine {
    static let allMailBackfillCheckpointMetaKey = "native_all_mail_backfill_checkpoint_v1"
    static let historyRepairKey = "native_expired_history_repair_v1"
    /// The first mailbox surface must contain durable bodies before the first
    /// sync is considered ready. Older rows remain metadata-first and hydrate
    /// when they approach the viewport.
    static let initialContentSeedLimit = 100
    private static let initialContentSeedBatchSize = 10
    private static let initialContentSeedConcurrency = 4

    private let persistence: MailPersistenceController
    private let serviceFactory: @Sendable (Account) -> any NativeGmailSyncService
    private let intelligenceCoordinator: MailIntelligenceCoordinator?
    private let mapper = MailSyncMapper()
    private var beginRead: @Sendable () throws -> Int64 {
        { [persistence] in try persistence.beginSyncRead() }
    }
    private var listeners: [@Sendable (EngineEvent) -> Void]

    init(
        persistence: MailPersistenceController,
        serviceFactory: @escaping @Sendable (Account) -> any NativeGmailSyncService,
        intelligenceCoordinator: MailIntelligenceCoordinator? = nil,
        onEvent: @escaping @Sendable (EngineEvent) -> Void = { _ in }
    ) {
        self.persistence = persistence
        self.serviceFactory = serviceFactory
        self.intelligenceCoordinator = intelligenceCoordinator
        self.listeners = [onEvent]
    }

    func observeEvents(_ callback: @escaping @Sendable (EngineEvent) -> Void) {
        listeners.append(callback)
    }

    func replayPendingNotices(accountID: String) throws {
        let prefix = MailPersistenceController.pendingNoticePrefix
        for notice in try persistence.metaValues(accountID: accountID, keyPrefix: prefix) {
            let id = String(notice.key.dropFirst(prefix.count))
            let labels = try persistence.threadLabels(accountID: accountID, threadID: id) ?? []
            guard labels.contains("INBOX"), labels.contains("UNREAD") else {
                try persistence.deleteMetaValue(accountID: accountID, key: notice.key, matching: notice.value)
                continue
            }
            emit(EngineEvent(kind: .newMail, accountID: accountID, threadID: id, newCount: 1,
                             noticeVersion: notice.value))
        }
    }

    func sync(account: Account) async throws {
        let state = try persistence.accountSyncState(accountID: account.id)
        guard
            state.needsFullSync == false,
            let historyID = state.historyID,
            let startHistoryID = UInt64(historyID)
        else {
            try await fullSync(account: account)
            return
        }

        // Most heartbeat passes find an empty history. Announce a start only once there is work,
        // so idle passes don't flip the UI's sync status every tick. The pass still completes:
        // that event clears an earlier sync error and the launch-time syncing state.
        var didAnnounceStart = false
        func announceStart() {
            guard !didAnnounceStart else { return }
            didAnnounceStart = true
            emit(EngineEvent(kind: .syncStart, accountID: account.id, threadID: nil, newCount: nil))
        }

        do {
            let service = serviceFactory(account)
            var pageToken: String?
            var newMailIDs = Set<String>()
            var newMailCountsByThreadID: [String: Int] = [:]
            var orderedNewMailThreadIDs: [String] = []
            var latestHistoryID = historyID
            var deferred404ThreadIDs = [String]()

            repeat {
                let page: GmailRawHistoryPage
                let fetchEpoch = try persistence.beginSyncRead()
                do {
                    page = try await service.listRawHistoryPage(
                        startHistoryID: startHistoryID,
                        pageToken: pageToken,
                        historyTypes: ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"]
                    )
                } catch {
                    if isPermanent404(error) {
                        announceStart()
                        try await fallbackToFullSync(account: account)
                        return
                    }
                    throw error
                }

                latestHistoryID = page.historyId ?? latestHistoryID
                for reference in newMailReferences(from: page) {
                    guard newMailIDs.insert(reference.id).inserted,
                          let threadID = reference.threadId else { continue }
                    if newMailCountsByThreadID[threadID] == nil {
                        orderedNewMailThreadIDs.append(threadID)
                    }
                    newMailCountsByThreadID[threadID, default: 0] += 1
                }
                // A label-only update may use the local thread. A later page may
                // still contain another label change, deletion or new reply.
                var seenOnPage = Set<String>()
                let pageChangedThreadIDs = page.changedThreadIDs.filter { seenOnPage.insert($0).inserted }
                if !pageChangedThreadIDs.isEmpty { announceStart() }

                let work = Self.historyWork(from: page, threadIDs: Set(pageChangedThreadIDs))
                let applied = try persistence.applyHistoryLabelDeltas(
                    accountID: account.id,
                    work.labelDeltas,
                    fetchEpoch: fetchEpoch
                )
                for threadID in pageChangedThreadIDs where applied.changedThreadIDs.contains(threadID) {
                    emit(EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: threadID, newCount: nil))
                }

                let fetchIDs = pageChangedThreadIDs.filter {
                    work.threadsToFetch.contains($0) || applied.threadsNeedingFetch.contains($0)
                }
                // Commit as bodies arrive. Bound the write buffer independently
                // of the network window. The cursor still covers the whole pass.
                var batch = [MailSyncThreadSnapshot]()
                var bytes = 0
                func flush() async throws {
                    guard !batch.isEmpty else { return }
                    try persistence.upsertSyncedThreads(batch)
                    for snapshot in batch {
                        if newMailCountsByThreadID[snapshot.threadID] != nil {
                            await intelligenceCoordinator?.enqueueClassification(forNewMail: snapshot)
                        }
                        emit(EngineEvent(kind: .emailUpdated, accountID: account.id,
                                         threadID: snapshot.threadID, newCount: nil))
                    }
                    batch.removeAll(keepingCapacity: true)
                    bytes = 0
                }
                try await Self.fetchFullSyncThreads(ids: fetchIDs, service: service, beginRead: beginRead,
                    onMissing: { deferred404ThreadIDs.append($0) }) { thread, epoch in
                    let snapshot = try mapper.snapshot(from: thread, accountID: account.id, fetchEpoch: epoch)
                    batch.append(snapshot)
                    for message in snapshot.messages {
                        bytes += message.bodyHTML.utf8.count + message.sanitizedHTML.utf8.count
                            + (message.bodyText?.utf8.count ?? 0)
                    }
                    if batch.count >= 4 || bytes >= 1_048_576 { try await flush() }
                }
                try await flush()
                pageToken = page.nextPageToken
            } while pageToken != nil

            // A 404 can be a thread mid-move; retry once after the rest of the pass. Still missing
            // means Gmail deleted it: remove it here rather than resyncing the whole mailbox.
            for threadID in deferred404ThreadIDs {
                do {
                    try await upsertFetchedThread(
                        id: threadID,
                        account: account,
                        service: service,
                        classifyAsNewMail: newMailCountsByThreadID[threadID] != nil
                    )
                } catch {
                    guard isPermanent404(error) else { throw error }
                    try persistence.deleteThread(accountID: account.id, threadID: threadID)
                }
                emit(EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: threadID, newCount: nil))
            }

            // History references can have no labels, and a later page may
            // remove the message. Admit only the final committed Inbox rows.
            newMailCountsByThreadID = try persistence.inboxArrivals(accountID: account.id, ids: newMailIDs)
            let resolvedHistoryID = latestHistoryID
            try persistence.markAccountSynced(accountID: account.id, historyID: resolvedHistoryID,
                                              needsFullSync: false, incoming: newMailCountsByThreadID)
            // The history cursor has advanced. Publish these arrivals before
            // unrelated repair I/O can fail and leave no history to replay.
            for threadID in orderedNewMailThreadIDs where newMailCountsByThreadID[threadID] != nil {
                emit(EngineEvent(
                    kind: .newMail,
                    accountID: account.id,
                    threadID: threadID,
                    newCount: newMailCountsByThreadID[threadID],
                    noticeVersion: resolvedHistoryID
                ))
            }
            try await repairExpiredHistoryPage(account: account, service: service)
            emit(EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: newMailCountsByThreadID.values.reduce(0, +)))
        } catch {
            emit(EngineEvent(kind: .syncError, accountID: account.id, threadID: nil, newCount: nil))
            throw error
        }
    }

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
        ZenLog.sync.debug(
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

    private func performFullSync(
        account: Account,
        emitLifecycleEvents: Bool,
        allowEmptyHistoryToClearFullSync: Bool
    ) async throws -> Bool {
        let beforeSnapshot = try syncSnapshot(accountID: account.id)
        ZenSignposts.fullSyncStarted()

        if emitLifecycleEvents {
            emit(EngineEvent(kind: .syncStart, accountID: account.id, threadID: nil, newCount: nil))
        }

        do {
            let service = serviceFactory(account)
            // Read the cursor before listing. Changes Gmail records while the listing and fetches
            // run are then replayed by the next incremental pass instead of falling behind it.
            let fetchedHistoryID = try await service.fetchAccountHistoryID()
            var fetchedThreadIDs = Set<String>()
            var orderedThreadIDs = [String]()
            var inboxListingCompleted = false

            var pendingCheckpoints = [(NativeRemoteThreadScope, AllMailBackfillCheckpoint)]()
            var firstScreen = Set<String>()
            let mapper = self.mapper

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
                    maxResults: labelID == "INBOX" ? Self.initialContentSeedLimit : 50,
                    pageToken: nil,
                    query: nil,
                    includeSpamTrash: scope.includeSpamTrash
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

            let makeSnapshot: (GmailRawThread, Int64, MailSyncContentMode) throws -> MailSyncThreadSnapshot = {
                rawThread,
                fetchEpoch,
                contentMode in
                try mapper.snapshot(
                    from: rawThread,
                    accountID: account.id,
                    fetchEpoch: fetchEpoch,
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

            // A crash before commit must never leave a cursor beyond missing mail.
            for (scope, checkpoint) in pendingCheckpoints {
                try setRemoteCheckpoint(checkpoint, accountID: account.id, scope: scope)
            }
            // After an expired cursor an absent Inbox row can still belong in
            // All Mail. The repair pass below checks its actual Gmail state.
            if inboxListingCompleted,
               try persistence.metaValue(accountID: account.id, key: Self.historyRepairKey) == nil {
                try persistence.pruneInboxThreads(
                    accountID: account.id,
                    keepingThreadIDs: fetchedThreadIDs
                )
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
            ZenSignposts.fullSyncCompleted()
            return didChange
        } catch {
            ZenSignposts.fullSyncFailed()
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
                let thread = try await (metadata ? service.fetchRawThreadMetadata(id: id) : service.fetchContentThread(id: id))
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
    private func upsertFetchedThread(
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
        let fetchEpoch = try persistence.beginSyncRead()
        let rawThread = try await service.fetchContentThread(id: id)
        return try mapper.snapshot(from: rawThread, accountID: account.id, fetchEpoch: fetchEpoch)
    }

    /// What one history page asks of the local store: label changes to apply directly, and
    /// threads that must be fetched because a record adds or deletes a message, or lacks the
    /// record ID or label list a direct application needs.
    struct HistoryWork: Equatable {
        var labelDeltas: [MailHistoryLabelDelta] = []
        var threadsToFetch: Set<String> = []
    }

    static func historyWork(from page: GmailRawHistoryPage, threadIDs: Set<String>) -> HistoryWork {
        var work = HistoryWork()
        for record in page.history {
            let recordID = record.id.flatMap(UInt64.init)
            for container in (record.messagesAdded ?? []) + (record.messagesDeleted ?? []) {
                if let threadID = container.message?.threadId { work.threadsToFetch.insert(threadID) }
            }
            for (containers, adds) in [(record.labelsAdded ?? [], true), (record.labelsRemoved ?? [], false)] {
                for container in containers {
                    guard let message = container.message, let threadID = message.threadId else { continue }
                    guard let recordID, let labels = container.labelIds else {
                        work.threadsToFetch.insert(threadID)
                        continue
                    }
                    work.labelDeltas.append(MailHistoryLabelDelta(
                        historyID: recordID,
                        threadID: threadID,
                        messageID: message.id,
                        added: adds ? labels : [],
                        removed: adds ? [] : labels
                    ))
                }
            }
        }
        work.threadsToFetch.formIntersection(threadIDs)
        // A thread being fetched gets its labels from the fetch.
        work.labelDeltas.removeAll { !threadIDs.contains($0.threadID) || work.threadsToFetch.contains($0.threadID) }
        return work
    }

    private func emit(_ event: EngineEvent) {
        for listener in listeners {
            listener(event)
        }
    }

    private func isPermanent404(_ error: Error) -> Bool {
        guard case let GmailServiceError.requestFailed(failure) = error,
              failure.outcome == .permanentFailure else {
            return false
        }
        return failure.statusCode == 404
    }

    private func isPermanent400(_ error: Error) -> Bool {
        guard case let GmailServiceError.requestFailed(failure) = error,
              failure.outcome == .permanentFailure else {
            return false
        }
        return failure.statusCode == 400
    }

    private func remoteCheckpoint(
        accountID: Account.ID,
        scope: NativeRemoteThreadScope
    ) throws -> AllMailBackfillCheckpoint {
        guard let encoded = try persistence.metaValue(
            accountID: accountID,
            key: remoteCheckpointKey(scope: scope)
        ), let data = encoded.data(using: .utf8),
              let checkpoint = try? JSONDecoder().decode(AllMailBackfillCheckpoint.self, from: data),
              checkpoint.version == 1 else {
            return legacyDefaultCheckpoint(scope: scope)
        }
        return checkpoint
    }

    private func setRemoteCheckpoint(
        _ checkpoint: AllMailBackfillCheckpoint,
        accountID: Account.ID,
        scope: NativeRemoteThreadScope
    ) throws {
        try persistence.setMetaValue(
            accountID: accountID,
            key: remoteCheckpointKey(scope: scope),
            value: try Self.encodedAllMailBackfillCheckpoint(checkpoint)
        )
    }

    private func remoteCheckpointKey(scope: NativeRemoteThreadScope) -> String {
        switch scope {
        case .allMail:
            Self.allMailBackfillCheckpointMetaKey
        case .label(let labelID, _):
            "native_remote_thread_checkpoint_v1:\(labelID)"
        }
    }

    /// Releases before this demand-paging change fully cached these five
    /// system labels. Treat a missing checkpoint there as complete, while All
    /// Mail, Starred, and user labels begin at Gmail's newest page.
    private func legacyDefaultCheckpoint(
        scope: NativeRemoteThreadScope
    ) -> AllMailBackfillCheckpoint {
        switch scope {
        case .label(let labelID, _)
            where ["INBOX", "SENT", "DRAFT", "SPAM", "TRASH"].contains(labelID):
            .completed
        case .allMail, .label:
            .initial
        }
    }

    private static func encodedAllMailBackfillCheckpoint(
        _ checkpoint: AllMailBackfillCheckpoint
    ) throws -> String {
        let data = try JSONEncoder().encode(checkpoint)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return encoded
    }

    private func syncSnapshot(accountID: String) throws -> SyncSnapshot {
        let state = try persistence.accountSyncState(accountID: accountID)
        return SyncSnapshot(
            threadIDs: try persistence.inboxThreadIDs(accountID: accountID),
            historyID: state.historyID,
            needsFullSync: state.needsFullSync
        )
    }

    /// Reconcile a bounded slice of the previously cached archive per pass.
    /// History from the new baseline continues independently. A failed or
    /// interrupted slice is safe to replay because the cursor is saved last.
    private func repairExpiredHistoryPage(account: Account, service: any NativeGmailSyncService) async throws {
        guard let cursor = try persistence.metaValue(accountID: account.id, key: Self.historyRepairKey) else { return }
        let limit = 24
        let ids = try persistence.cachedThreadIDs(accountID: account.id, after: cursor, limit: limit + 1)
        let batch = Array(ids.prefix(limit))
        var snapshots = [MailSyncThreadSnapshot]()
        var missing = [String]()
        try await Self.fetchFullSyncThreads(ids: batch, service: service, beginRead: beginRead,
                                            metadata: true, onMissing: { missing.append($0) }) { raw, epoch in
            snapshots.append(try mapper.snapshot(from: raw, accountID: account.id, fetchEpoch: epoch,
                                                  contentMode: .metadata))
        }
        try persistence.upsertSyncedThreads(snapshots)
        for id in missing {
            do { try await upsertFetchedThread(id: id, account: account, service: service) }
            catch {
                guard isPermanent404(error) else { throw error }
                try persistence.deleteThread(accountID: account.id, threadID: id)
            }
        }
        if let last = batch.last, ids.count > batch.count {
            try persistence.setMetaValue(accountID: account.id, key: Self.historyRepairKey, value: last)
        } else {
            try persistence.deleteMetaValue(accountID: account.id, key: Self.historyRepairKey)
        }
        for id in batch {
            emit(EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: id, newCount: nil))
        }
    }

    private func fallbackToFullSync(account: Account) async throws {
        ZenLog.sync.notice("incremental sync unavailable; starting full sync")
        try persistence.setMetaValue(accountID: account.id, key: Self.historyRepairKey, value: "")
        try persistence.markAccountSynced(accountID: account.id, historyID: nil, needsFullSync: true)
        let changedPersistence = try await performFullSync(
            account: account,
            emitLifecycleEvents: false,
            allowEmptyHistoryToClearFullSync: false
        )
        try await repairExpiredHistoryPage(account: account, service: serviceFactory(account))
        if changedPersistence {
            emit(EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: nil, newCount: nil))
        }
        emit(EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: 0, isFullSync: true))
    }

    private func newMailReferences(from page: GmailRawHistoryPage) -> [GmailRawHistoryMessageRef] {
        page.history.flatMap { ($0.messagesAdded ?? []).compactMap(\.message) }
    }

    private func truthy(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["1", "true", "yes", "on"].contains(value.lowercased())
    }
}

private struct SyncSnapshot: Equatable {
    let threadIDs: [String]
    let historyID: String?
    let needsFullSync: Bool
}

private struct AllMailBackfillCheckpoint: Codable, Equatable {
    let version: Int
    let pageToken: String?
    let completed: Bool

    static let initial = AllMailBackfillCheckpoint(
        version: 1,
        pageToken: nil,
        completed: false
    )

    static let completed = AllMailBackfillCheckpoint(
        version: 1,
        pageToken: nil,
        completed: true
    )
}
