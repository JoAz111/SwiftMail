// SPDX-License-Identifier: MIT

import Foundation

/// A page is replayable. Only the last save advances the folder's link and
/// records the corresponding notification obligations.
struct GraphMailJob: Sendable {
    private struct Cursor: Codable {
        let link: String
        let initial: Bool
        let more: Bool
        let checked: Date
    }
    let graph: MicrosoftGraph
    let db: MailPersistenceController
    let emit: @Sendable (EngineEvent) -> Void

    private var id: String { graph.account.id }

    @discardableResult
    func run() async throws -> Bool {
        var more = false
        var arrivals = 0
        var failure: Error?
        for folder in ["inbox", "sentitems", "archive", "deleteditems", "junkemail", "drafts"] {
            try Task.checkCancellation()
            do {
                let key = "graph.mail." + folder
                let cursor = try db.metaValue(accountID: id, key: key).map {
                    try JSONDecoder().decode(Cursor.self, from: Data($0.utf8))
                }
                if folder != "inbox", let cursor, !cursor.more, Date().timeIntervalSince(cursor.checked) < 240 {
                    continue
                }
                let page = try await sync(folder, key: key, current: cursor)
                arrivals += page.count
                more = more || page.more
            } catch GmailServiceError.reauthRequired(let email) {
                throw GmailServiceError.reauthRequired(email)
            } catch ProviderSyncError.throttled(let delay) {
                throw ProviderSyncError.throttled(delay)
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure {
            emit(EngineEvent(kind: .syncError, accountID: id, threadID: nil, newCount: nil))
            throw failure
        }
        emit(EngineEvent(kind: .syncCompleted, accountID: id, threadID: nil, newCount: arrivals))
        return more
    }

    private func sync(_ folder: String, key: String, current: Cursor?) async throws -> (count: Int, more: Bool) {
        let url = try current.map { try graph.checkedLink($0.link) }
            ?? graph.endpoint(["mailFolders", folder, "messages", "delta"],
                              ["$select": "id,conversationId,isRead", "$orderby": "receivedDateTime desc"])
        let page: MicrosoftGraph.Object
        do {
            page = try await graph.request(url, prefer: "odata.maxpagesize=20")
        } catch ProviderSyncError.expired {
            try db.deleteMetaValue(accountID: id, key: key)
            return (0, true)
        }
        let next = page["@odata.nextLink"] as? String
        guard let link = next ?? page["@odata.deltaLink"] as? String,
              let items = page["value"] as? [MicrosoftGraph.Object] else { throw ScheduleError.invalid }
        _ = try graph.checkedLink(link)
        let initial = current?.initial ?? true
        let cursor = Cursor(link: link, initial: initial && next != nil, more: next != nil, checked: Date())
        let encoded = String(decoding: try JSONEncoder().encode(cursor), as: UTF8.self)
        var incoming = [String: Int]()
        if !items.isEmpty {
            let messages = Set(items.compactMap { $0["id"] as? String })
            let known = try db.graphThreads(account: id, messages: messages)
            var conversations = Set(known.values)
            var additions = Set<String>()
            for item in items where item["@removed"] == nil {
                guard let thread = item["conversationId"] as? String, let message = item["id"] as? String else {
                    throw ScheduleError.invalid
                }
                conversations.insert(thread)
                if !initial && folder == "inbox" && known[message] == nil && item["isRead"] as? Bool == false {
                    additions.insert(message)
                }
            }
            try await refresh(conversations.sorted())
            incoming = try db.inboxArrivals(accountID: id, ids: additions)
        }
        try Task.checkCancellation()
        let version = UUID().uuidString
        try db.markAccountSynced(accountID: id, historyID: version, needsFullSync: false, incoming: incoming,
                                 folderCursor: (key, encoded))
        for (thread, count) in incoming {
            emit(EngineEvent(kind: .newMail, accountID: id, threadID: thread,
                             newCount: count, noticeVersion: version))
        }
        return (incoming.values.reduce(0, +), cursor.more)
    }

    private func refresh(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let labels = try await graph.folders.labels(graph)
        let mapper = MailSyncMapper()
        for offset in stride(from: 0, to: ids.count, by: 20) {
            let group = ids[offset..<min(offset + 20, ids.count)]
            let epoch = try db.beginSyncRead()
            let urls = try group.map { try graph.conversationURL($0, full: false) }
            let results = try await graph.batch(urls)
            var snapshots = [MailSyncThreadSnapshot]()
            var removed = [String]()
            for (thread, page) in zip(group, results) {
                guard var rows = page["value"] as? [MicrosoftGraph.Object] else { throw ScheduleError.invalid }
                if let next = page["@odata.nextLink"] as? String {
                    rows += try await graph.collection(graph.checkedLink(next)).items
                }
                if rows.isEmpty {
                    removed.append(thread)
                    continue
                }
                let raw = try graph.thread(thread, rows: rows, labels: labels)
                snapshots.append(try mapper.snapshot(from: raw, accountID: id, fetchEpoch: epoch, contentMode: .metadata))
            }
            try Task.checkCancellation()
            try db.upsertSyncedThreads(snapshots)
            for thread in removed { try db.deleteThread(accountID: id, threadID: thread) }
            for thread in group {
                emit(EngineEvent(kind: .emailUpdated, accountID: id, threadID: thread, newCount: nil))
            }
        }
    }
}
