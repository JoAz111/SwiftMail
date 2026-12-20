// SPDX-License-Identifier: MIT

import Foundation

extension Account {
    var isMicrosoft: Bool { id.hasPrefix("ms:") }
}

struct MicrosoftGraph: Sendable {
    typealias Object = [String: Any]
    let account: Account
    var folders = GraphFolders()
    let transport: any GmailHTTPTransport
    let bearer: @Sendable (Bool) async throws -> String

    init(account: Account, transport: any GmailHTTPTransport = URLSessionGmailHTTPTransport(),
         bearer: @escaping @Sendable (Bool) async throws -> String) {
        self.account = account
        self.transport = transport
        self.bearer = bearer
    }

    init(account: Account, oauth: NativeOAuthClient, folders: GraphFolders = GraphFolders()) {
        self.init(account: account) { force in
            do { return try await oauth.graphBearer(email: account.email, force: force) }
            catch NativeOAuthClientError.reauthenticationRequired {
                throw GmailServiceError.reauthRequired(account.email)
            }
        }
        self.folders = folders
    }

    func endpoint(_ path: [String], _ params: [String: String] = [:]) throws -> URL {
        var url = URLComponents(string: "https://graph.microsoft.com/v1.0/me")!
        let safe = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        for part in path {
            guard !part.isEmpty, part != ".", part != "..",
                  let encoded = part.addingPercentEncoding(withAllowedCharacters: safe) else { throw ScheduleError.invalid }
            url.percentEncodedPath += "/" + encoded
        }
        if !params.isEmpty {
            url.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let endpoint = url.url else { throw ScheduleError.invalid }
        return endpoint
    }

    // A provider continuation is opaque. Do not append query options, change
    // its encoding, or send credentials until the origin has been checked.
    func checkedLink(_ value: String) throws -> URL {
        guard let url = URL(string: value), url.scheme == "https", url.host == "graph.microsoft.com",
              url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.path.hasPrefix("/v1.0/") else { throw ScheduleError.invalid }
        return url
    }

    func request(_ url: URL, method: String = "GET", body: Object? = nil, tag: String? = nil,
                 mime: Data? = nil, prefer: String? = nil) async throws -> Object {
        let data = try mime ?? body.map { try JSONSerialization.data(withJSONObject: $0) }
        let bytes = try await send(url, method: method, data: data, tag: tag,
                                   mime: mime != nil, prefer: prefer)
        if bytes.isEmpty { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw ScheduleError.invalid }
        return object
    }

    func send(_ endpoint: URL, method: String = "GET", data: Data? = nil,
              tag: String? = nil, mime: Bool = false, prefer: String? = nil) async throws -> Data {
        let url = try checkedLink(endpoint.absoluteString)
        for force in [false, true] {
            try Task.checkCancellation()
            let token = try await bearer(force)
            var headers = ["Authorization": "Bearer " + token, "Accept": "application/json",
                           "Prefer": [#"IdType="ImmutableId""#, prefer].compactMap { $0 }.joined(separator: ", ")]
            if data != nil { headers["Content-Type"] = mime ? "text/plain" : "application/json" }
            if let tag { headers["If-Match"] = tag }
            try Task.checkCancellation()
            let response = try await transport.send(.init(method: method, url: url, headers: headers, body: data,
                                                          priority: .init(taskPriority: Task.currentPriority)))
            if (400...499).contains(response.statusCode), response.statusCode != 429,
               let body = try? JSONSerialization.jsonObject(with: response.body) as? Object,
               let error = body["error"] as? Object,
               (error["code"] as? String)?.lowercased() == "syncstatenotfound" {
                throw ProviderSyncError.expired
            }
            switch response.statusCode {
            case 200..<300: return response.body
            case 401: continue
            case 403: throw ScheduleError.forbidden
            case 404: throw ProviderSyncError.missing
            case 410: throw ProviderSyncError.expired
            case 409, 412: throw ScheduleError.stale
            case 429, 503: throw ProviderSyncError.throttled(response.retryDelay)
            case 400..<500: throw ScheduleError.invalid
            default: throw ScheduleError.unavailable
            }
        }
        throw GmailServiceError.reauthRequired(account.email)
    }

    func collection(_ first: URL, prefer: String? = nil) async throws -> (items: [Object], delta: String?) {
        var url = first
        var results = [Object]()
        for _ in 0..<100 {
            let page = try await request(url, prefer: prefer)
            guard let items = page["value"] as? [Object] else { throw ScheduleError.invalid }
            guard results.count + items.count <= 20_000 else { throw ScheduleError.tooManyEvents }
            results.append(contentsOf: items)
            guard let link = page["@odata.nextLink"] as? String else {
                let delta = page["@odata.deltaLink"] as? String
                if let delta { _ = try checkedLink(delta) }
                return (results, delta)
            }
            guard link != url.absoluteString else { throw ScheduleError.invalid }
            url = try checkedLink(link)
        }
        throw ScheduleError.tooManyEvents
    }
}
