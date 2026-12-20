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
    func fetchRawMessage(id: String) async throws -> GmailRawMessage
    func fetchRawThread(id: String) async throws -> GmailRawThread
    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread
    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage
    func fetchAccountHistoryID() async throws -> String?
}

extension NativeGmailSyncService {
    func fetchRawMessage(id: String) async throws -> GmailRawMessage { throw AttachmentUnavailable() }

    /// Gmail message IDs identify immutable content. Refresh membership and
    /// labels first. Fetch only bodies absent from the local revision.
    func fetchChangedThread(id: String, cached: Set<String>) async throws -> GmailRawThread {
        guard !cached.isEmpty else { return try await fetchContentThread(id: id) }
        var thread = try await fetchRawThreadMetadata(id: id)
        guard thread.id == id, !thread.messages.isEmpty,
              thread.messages.allSatisfy({ $0.threadId == id && $0.payload != nil }) else {
            return try await fetchContentThread(id: id)
        }
        for index in thread.messages.indices {
            let header = thread.messages[index]
            if cached.contains(header.id) { continue }
            try Task.checkCancellation()
            do {
                let message = try await fetchRawMessage(id: header.id)
                guard message.threadId == id, message.id == header.id else {
                    throw GmailServiceError.invalidPayload("Message identity changed during sync")
                }
                do { thread.messages[index] = try await resolveBody(message) }
                catch is AttachmentUnavailable { thread.messages[index] = message }
            } catch GmailServiceError.requestFailed(let failure) where failure.statusCode == 404 {
                // A concurrent deletion invalidates the membership we just read.
                // Only a thread-level 404 can retire the whole conversation.
                return try await fetchContentThread(id: id)
            } catch is AttachmentUnavailable {
                return try await fetchContentThread(id: id)
            }
        }
        return thread
    }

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
    static let initialContentSeedBatchSize = 10
    static let initialContentSeedConcurrency = 4

    let persistence: MailPersistenceController
    let serviceFactory: @Sendable (Account) -> any NativeGmailSyncService
    let intelligenceCoordinator: MailIntelligenceCoordinator?
    let mapper = MailSyncMapper()
    var beginRead: @Sendable () throws -> Int64 {
        { [persistence] in try persistence.beginSyncRead() }
    }
    let events = SyncEventBroadcaster()

    init(
        persistence: MailPersistenceController,
        serviceFactory: @escaping @Sendable (Account) -> any NativeGmailSyncService,
        intelligenceCoordinator: MailIntelligenceCoordinator? = nil,
        onEvent: @escaping @Sendable (EngineEvent) -> Void = { _ in }
    ) {
        self.persistence = persistence
        self.serviceFactory = serviceFactory
        self.intelligenceCoordinator = intelligenceCoordinator
        events.register(onEvent)
    }

    nonisolated func observeEvents(_ callback: @escaping @Sendable (EngineEvent) -> Void) {
        events.register(callback)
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
        do {
            try await readHistory(account, historyID: historyID, start: startHistoryID)
        } catch {
            emit(EngineEvent(kind: .syncError, accountID: account.id, threadID: nil, newCount: nil))
            throw error
        }
    }

    private struct Arrivals {
        var messages = Set<String>()
        var threads = Set<String>()
        var ordered = [String]()
    }

    private func readHistory(_ account: Account, historyID: String, start: UInt64) async throws {
        var didAnnounceStart = false
        func announceStart() {
            guard !didAnnounceStart else { return }
            didAnnounceStart = true
            emit(EngineEvent(kind: .syncStart, accountID: account.id, threadID: nil, newCount: nil))
        }
        let service = serviceFactory(account)
        var pageToken: String?
        var arrivals = Arrivals()
        var cursor = historyID
        var missing = [String]()
        repeat {
            let page: GmailRawHistoryPage
            let fetchEpoch = try persistence.beginSyncRead()
            do {
                page = try await service.listRawHistoryPage(
                    startHistoryID: start,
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
            cursor = page.historyId ?? cursor
            for message in newMailReferences(from: page) {
                guard arrivals.messages.insert(message.id).inserted, let id = message.threadId else { continue }
                if arrivals.threads.insert(id).inserted { arrivals.ordered.append(id) }
            }
            if !page.changedThreadIDs.isEmpty { announceStart() }
            let ids = try applyLabelChanges(page, account: account, fetchEpoch: fetchEpoch,
                                            partial: pageToken != nil || page.nextPageToken != nil)
            let deferred = try await refreshHistory(ids, account: account, service: service, newMail: arrivals.threads)
            missing.append(contentsOf: deferred)
            pageToken = page.nextPageToken
        } while pageToken != nil
        try await finishHistory(account, service: service, arrivals: arrivals, cursor: cursor, missing: missing)
    }

    private func applyLabelChanges(_ page: GmailRawHistoryPage, account: Account,
                                   fetchEpoch: Int64, partial: Bool) throws -> [String] {
        // A label-only update may use the local thread. A later page may
        // still contain another label change, deletion or new reply.
        var seenOnPage = Set<String>()
        let pageChangedThreadIDs = page.changedThreadIDs.filter { seenOnPage.insert($0).inserted }
        let work = Self.historyWork(from: page, threadIDs: Set(pageChangedThreadIDs))
        let applied = try persistence.applyHistoryLabelDeltas(
            accountID: account.id,
            work.labelDeltas,
            fetchEpoch: fetchEpoch, partial: partial
        )
        for threadID in pageChangedThreadIDs where applied.changedThreadIDs.contains(threadID) {
            emit(EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: threadID, newCount: nil))
        }

        return pageChangedThreadIDs.filter {
            work.threadsToFetch.contains($0) || applied.threadsNeedingFetch.contains($0)
        }
    }

    private func refreshHistory(_ fetchIDs: [String], account: Account,
                                service: any NativeGmailSyncService, newMail: Set<String>) async throws -> [String] {
        var deferred404ThreadIDs = [String]()
        // Commit as bodies arrive. Bound the write buffer independently
        // of the network window. The cursor still covers the whole pass.
        var batch = [MailSyncThreadSnapshot]()
        var bytes = 0
        func flush() async throws {
            guard !batch.isEmpty else { return }
            try persistence.upsertSyncedThreads(batch)
            for snapshot in batch {
                if newMail.contains(snapshot.threadID) {
                    await intelligenceCoordinator?.enqueueClassification(forNewMail: snapshot)
                }
                emit(EngineEvent(kind: .emailUpdated, accountID: account.id,
                                 threadID: snapshot.threadID, newCount: nil))
            }
            batch.removeAll(keepingCapacity: true)
            bytes = 0
        }
        let cached = try persistence.hydratedMessageIDs(accountID: account.id, threadIDs: fetchIDs)
        try await Self.fetchFullSyncThreads(ids: fetchIDs, service: service, beginRead: beginRead, cached: cached,
            onMissing: { deferred404ThreadIDs.append($0) }) { thread, epoch in
            let snapshot = try mapper.snapshot(from: thread, accountID: account.id, fetchEpoch: epoch,
                                               contentMode: .reusing(cached[thread.id] ?? []))
            batch.append(snapshot)
            for message in snapshot.messages {
                bytes += message.bodyHTML.utf8.count + message.sanitizedHTML.utf8.count
                    + (message.bodyText?.utf8.count ?? 0)
            }
            if batch.count >= 4 || bytes >= 1_048_576 { try await flush() }
        }
        try await flush()
        return deferred404ThreadIDs
    }

    private func finishHistory(_ account: Account, service: any NativeGmailSyncService,
                               arrivals: Arrivals, cursor: String, missing: [String]) async throws {
        // A 404 can be a thread mid-move; retry once after the rest of the pass. Still missing
        // means Gmail deleted it: remove it here rather than resyncing the whole mailbox.
        for threadID in missing {
            do {
                try await upsertFetchedThread(
                    id: threadID, account: account, service: service,
                    classifyAsNewMail: arrivals.threads.contains(threadID)
                )
            } catch {
                guard isPermanent404(error) else { throw error }
                try persistence.deleteThread(accountID: account.id, threadID: threadID)
            }
            emit(EngineEvent(kind: .emailUpdated, accountID: account.id, threadID: threadID, newCount: nil))
        }

        // History references can have no labels, and a later page may
        // remove the message. Admit only the final committed Inbox rows.
        let newMailCountsByThreadID = try persistence.inboxArrivals(accountID: account.id, ids: arrivals.messages)
        let resolvedHistoryID = cursor
        try persistence.markAccountSynced(accountID: account.id, historyID: resolvedHistoryID,
                                          needsFullSync: false, incoming: newMailCountsByThreadID)
        // The history cursor has advanced. Publish these arrivals before
        // unrelated repair I/O can fail and leave no history to replay.
        for threadID in arrivals.ordered where newMailCountsByThreadID[threadID] != nil {
            emit(EngineEvent(
                kind: .newMail, accountID: account.id, threadID: threadID,
                newCount: newMailCountsByThreadID[threadID], noticeVersion: resolvedHistoryID
            ))
        }
        try await repairExpiredHistoryPage(account: account, service: service)
        emit(EngineEvent(kind: .syncCompleted, accountID: account.id, threadID: nil, newCount: newMailCountsByThreadID.values.reduce(0, +)))
    }
}
