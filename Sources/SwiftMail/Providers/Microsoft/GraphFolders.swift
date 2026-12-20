// SPDX-License-Identifier: MIT

import Foundation

/// Graph returns opaque parent IDs even when a request used a well-known folder.
actor GraphFolders {
    static let standard = ["inbox": "INBOX", "sentitems": "SENT", "drafts": "DRAFT",
                           "archive": "ARCHIVE", "deleteditems": "TRASH", "junkemail": "SPAM"]
    private var maps = [String: [String: String]]()
    private var flights = [String: Task<[String: String], Error>]()

    func labels(_ graph: MicrosoftGraph) async throws -> [String: String] {
        let account = graph.account.id
        if let map = maps[account] { return map }
        if let flight = flights[account] { return try await flight.value }
        let flight = Task {
            let names = Self.standard.keys.sorted()
            let urls = try names.map { try graph.endpoint(["mailFolders", $0], ["$select": "id"]) }
            let rows = try await graph.batch(urls)
            var mapping = [String: String]()
            for (name, row) in zip(names, rows) {
                guard let id = row["id"] as? String else { throw ScheduleError.invalid }
                mapping[id] = Self.standard[name]
            }
            return mapping
        }
        flights[account] = flight
        defer { flights[account] = nil }
        let mapping = try await flight.value
        maps[account] = mapping
        return mapping
    }
}

extension MicrosoftGraph {
    /// Graph can reply in any order, including HTTP 200 with failed subrequests.
    func batch(_ urls: [URL]) async throws -> [Object] {
        guard (1...20).contains(urls.count) else { throw ScheduleError.invalid }
        let requests = try urls.enumerated().map { index, url -> Object in
            let target = try checkedLink(url.absoluteString)
            let path = String(target.absoluteString.dropFirst("https://graph.microsoft.com/v1.0".count))
            guard path.hasPrefix("/me/") else { throw ScheduleError.invalid }
            return ["id": String(index), "method": "GET", "url": path,
                    "headers": ["Prefer": #"IdType="ImmutableId""#]]
        }
        let endpoint = URL(string: "https://graph.microsoft.com/v1.0/$batch")!
        let page = try await request(endpoint, method: "POST", body: ["requests": requests])
        guard let rows = page["responses"] as? [Object], rows.count == urls.count else { throw ScheduleError.invalid }
        var ordered = [Int: Object]()
        for row in rows {
            guard let id = row["id"] as? String, let index = Int(id), urls.indices.contains(index),
                  ordered[index] == nil, let status = row["status"] as? Int else { throw ScheduleError.invalid }
            if status == 429 || status == 503 {
                let headers = row["headers"] as? [String: String] ?? [:]
                throw ProviderSyncError.throttled(GmailHTTPResponse(statusCode: status, headers: headers, body: Data()).retryDelay)
            }
            guard status == 200, let value = row["body"] as? Object else { throw ScheduleError.unavailable }
            ordered[index] = value
        }
        return urls.indices.compactMap { ordered[$0] }
    }
}
