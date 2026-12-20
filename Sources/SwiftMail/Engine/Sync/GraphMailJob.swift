// SPDX-License-Identifier: MIT

import Foundation

struct GraphMailPage {
    var rows = [MailSyncThreadSnapshot]()
    var removed = [String]()
    var incoming = [String: Int]()
}

struct GraphMailJob: Sendable {
    private struct Cursor: Codable {
        let link: String
        let initial: Bool
        let more: Bool
        let checked: Date
        var generation: String?
        var after: String?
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
                if folder != "inbox", let cursor, !cursor.more, cursor.generation == nil,
                   Date().timeIntervalSince(cursor.checked) < 240 {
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
        var generation = current?.generation
        var after = current?.after ?? ""
        var initial = current?.initial ?? true
        let page: MicrosoftGraph.Object
        do {
            page = try await delta(folder, link: current?.link)
        } catch ProviderSyncError.expired where current?.link != nil {
            // Keep the old cursor until the first replacement page succeeds.
            generation = "graph:" + UUID().uuidString
            after = ""
            initial = true
            page = try await delta(folder, link: nil)
        }
        let next = page["@odata.nextLink"] as? String
        guard let link = next ?? page["@odata.deltaLink"] as? String,
              let items = page["value"] as? [MicrosoftGraph.Object],
              let label = GraphFolders.standard[folder] else { throw ScheduleError.invalid }
        _ = try graph.checkedLink(link)
        if items.isEmpty, folder == "inbox", !initial, generation == nil,
           next == nil, link == current?.link, current?.more == false { return (0, false) }

        let ids = Set(items.compactMap { $0["id"] as? String })
        let known = try db.graphThreads(account: id, messages: ids)
        var conversations = Set(known.values)
        var additions = Set<String>()
        for item in items {
            guard let message = item["id"] as? String else { throw ScheduleError.invalid }
            guard item["@removed"] == nil else { continue }
            guard let thread = item["conversationId"] as? String else { throw ScheduleError.invalid }
            conversations.insert(thread)
            if !initial && folder == "inbox" && known[message] == nil && item["isRead"] as? Bool == false {
                additions.insert(message)
            }
        }
        // Sweep only after the last baseline page. Resume at most 20 checks
        // per pass, alongside fresh deltas so recovery never starves arrivals.
        let stamp = generation
        if let stamp, next == nil {
            let candidates = try db.graphRepairIDs(account: id, label: label, generation: stamp, after: after)
            conversations.formUnion(candidates.prefix(20))
            if candidates.count > 20 { after = candidates[19] } else { generation = nil }
        }
        let cursor = Cursor(link: link, initial: initial && next != nil, more: next != nil,
                            checked: Date(), generation: generation, after: generation == nil ? nil : after)
        let result = try await refresh(conversations.sorted(), additions: additions, stamp: stamp)
        let count = try commit(result, cursor: cursor, key: key)
        return (count, cursor.more || generation != nil)
    }

    private func delta(_ folder: String, link: String?) async throws -> MicrosoftGraph.Object {
        let url = try link.map(graph.checkedLink)
            ?? graph.endpoint(["mailFolders", folder, "messages", "delta"],
                              ["$select": "id,conversationId,isRead", "$orderby": "receivedDateTime desc"])
        return try await graph.request(url, prefer: "odata.maxpagesize=20")
    }

    private func commit(_ page: GraphMailPage, cursor: Cursor, key: String) throws -> Int {
        let encoded = String(decoding: try JSONEncoder().encode(cursor), as: UTF8.self)
        let version = UUID().uuidString
        try db.commitGraphPage(page, account: id, version: version, cursor: (key, encoded))
        for thread in page.rows.map(\.threadID) + page.removed {
            emit(EngineEvent(kind: .emailUpdated, accountID: id, threadID: thread, newCount: nil))
        }
        for (thread, count) in page.incoming {
            emit(EngineEvent(kind: .newMail, accountID: id, threadID: thread, newCount: count, noticeVersion: version))
        }
        return page.incoming.values.reduce(0, +)
    }

    private func refresh(_ ids: [String], additions: Set<String>, stamp: String?) async throws -> GraphMailPage {
        var result = GraphMailPage()
        guard !ids.isEmpty else { return result }
        let labels = try await graph.folders.labels(graph)
        let mapper = MailSyncMapper()
        for offset in stride(from: 0, to: ids.count, by: 20) {
            let group = ids[offset..<min(offset + 20, ids.count)]
            let epoch = try db.beginSyncRead()
            let urls = try group.map { try graph.conversationURL($0, full: false) }
            let results = try await graph.batch(urls)
            for (thread, page) in zip(group, results) {
                guard var rows = page["value"] as? [MicrosoftGraph.Object] else { throw ScheduleError.invalid }
                if let next = page["@odata.nextLink"] as? String {
                    rows += try await graph.collection(graph.checkedLink(next)).items
                }
                if rows.isEmpty {
                    result.removed.append(thread)
                    continue
                }
                let raw = try graph.thread(thread, rows: rows, labels: labels)
                // Graph has no numeric thread history ID. Use its revision
                // slot to mark conversations verified during this reset.
                let verified = GmailRawThread(id: thread, historyId: stamp, messages: raw.messages)
                let snapshot = try mapper.snapshot(from: verified, accountID: id, fetchEpoch: epoch, contentMode: .metadata)
                result.rows.append(snapshot)
                for message in snapshot.messages where additions.contains(message.gmailMessageID)
                    && message.labels.contains("INBOX") && message.labels.contains("UNREAD") {
                    result.incoming[thread, default: 0] += 1
                }
            }
        }
        return result
    }
}
