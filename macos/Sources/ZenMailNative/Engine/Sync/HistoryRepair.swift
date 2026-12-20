// SPDX-License-Identifier: MIT

import Foundation

extension NativeMailSyncEngine {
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

    func emit(_ event: EngineEvent) {
        events.emit(event)
    }

    func isPermanent404(_ error: Error) -> Bool {
        guard case let GmailServiceError.requestFailed(failure) = error,
              failure.outcome == .permanentFailure else {
            return false
        }
        return failure.statusCode == 404
    }

    func isPermanent400(_ error: Error) -> Bool {
        guard case let GmailServiceError.requestFailed(failure) = error,
              failure.outcome == .permanentFailure else {
            return false
        }
        return failure.statusCode == 400
    }

    func remoteCheckpoint(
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

    func setRemoteCheckpoint(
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

    func syncSnapshot(accountID: String) throws -> SyncSnapshot {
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
    func repairExpiredHistoryPage(account: Account, service: any NativeGmailSyncService) async throws {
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

    func fallbackToFullSync(account: Account) async throws {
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

    func newMailReferences(from page: GmailRawHistoryPage) -> [GmailRawHistoryMessageRef] {
        page.history.flatMap { ($0.messagesAdded ?? []).compactMap(\.message) }
    }

    private func truthy(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["1", "true", "yes", "on"].contains(value.lowercased())
    }
}

struct SyncSnapshot: Equatable {
    let threadIDs: [String]
    let historyID: String?
    let needsFullSync: Bool
}

struct AllMailBackfillCheckpoint: Codable, Equatable {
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
