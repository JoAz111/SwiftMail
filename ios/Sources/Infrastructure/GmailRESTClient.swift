import Foundation

struct GmailRESTClient: Sendable {
    private let baseURL: URL
    private let transport: GoogleAuthenticatedTransport
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(
        baseURL: URL,
        transport: GoogleAuthenticatedTransport
    ) {
        self.baseURL = baseURL
        self.transport = transport
    }

    init(
        account: String,
        configuration: GoogleOAuthConfiguration,
        tokenStore: any GoogleOAuthTokenStoring,
        session: URLSession = .shared
    ) {
        let tokenProvider = GoogleAccessTokenProvider(
            account: account,
            configuration: configuration,
            tokenStore: tokenStore,
            session: session
        )
        self.init(
            baseURL: configuration.gmailAPIBaseURL,
            transport: GoogleAuthenticatedTransport(
                tokenProvider: tokenProvider,
                session: session
            )
        )
    }

    func listInboxThreads(
        pageToken: String? = nil,
        maxResults: Int = 50,
        query: String? = nil
    ) async throws -> GmailThreadPage {
        guard (1...500).contains(maxResults) else {
            throw GmailAPIError.invalidPageSize
        }

        var queryItems = [
            URLQueryItem(name: "labelIds", value: "INBOX"),
            URLQueryItem(name: "maxResults", value: String(maxResults)),
        ]
        if let pageToken, !pageToken.isEmpty {
            queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        if let query, !query.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }

        let request = try makeRequest(
            method: "GET",
            path: ["users", "me", "threads"],
            queryItems: queryItems
        )
        return try await send(request, decoding: GmailThreadPage.self)
    }

    func getThread(
        id: String,
        format: GmailThreadFormat = .full,
        metadataHeaders: [String] = []
    ) async throws -> GmailThread {
        guard !id.isEmpty else {
            throw GmailAPIError.invalidThreadID
        }

        var queryItems = [URLQueryItem(name: "format", value: format.rawValue)]
        if format == .metadata {
            queryItems.append(
                contentsOf: metadataHeaders.map {
                    URLQueryItem(name: "metadataHeaders", value: $0)
                }
            )
        }

        let request = try makeRequest(
            method: "GET",
            path: ["users", "me", "threads", id],
            queryItems: queryItems
        )
        return try await send(request, decoding: GmailThread.self)
    }

    @discardableResult
    func setInboxLabel(
        threadID: String,
        isInInbox: Bool
    ) async throws -> GmailThread {
        guard !threadID.isEmpty else {
            throw GmailAPIError.invalidThreadID
        }

        let mutation = GmailLabelMutation(
            addLabelIds: isInInbox ? ["INBOX"] : [],
            removeLabelIds: isInInbox ? [] : ["INBOX"]
        )
        let request = try makeRequest(
            method: "POST",
            path: ["users", "me", "threads", threadID, "modify"],
            body: try encoder.encode(mutation)
        )
        return try await send(request, decoding: GmailThread.self)
    }

    @discardableResult
    func trashThread(id: String) async throws -> GmailThread {
        try await mutateTrashState(
            threadID: id,
            action: "trash"
        )
    }

    @discardableResult
    func untrashThread(id: String) async throws -> GmailThread {
        try await mutateTrashState(
            threadID: id,
            action: "untrash"
        )
    }

    @discardableResult
    func sendRFC822(
        _ message: Data,
        threadID: String? = nil
    ) async throws -> GmailMessage {
        guard !message.isEmpty else {
            throw GmailAPIError.emptyRFC822Message
        }

        let payload = GmailSendPayload(
            raw: Base64URL.encode(message),
            threadId: threadID.flatMap { $0.isEmpty ? nil : $0 }
        )
        let request = try makeRequest(
            method: "POST",
            path: ["users", "me", "messages", "send"],
            body: try encoder.encode(payload)
        )
        return try await send(request, decoding: GmailMessage.self)
    }

    private func mutateTrashState(
        threadID: String,
        action: String
    ) async throws -> GmailThread {
        guard !threadID.isEmpty else {
            throw GmailAPIError.invalidThreadID
        }

        let request = try makeRequest(
            method: "POST",
            path: ["users", "me", "threads", threadID, action]
        )
        return try await send(request, decoding: GmailThread.self)
    }

    private func makeRequest(
        method: String,
        path: [String],
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) throws -> URLRequest {
        let endpoint = path.reduce(baseURL) { url, component in
            url.appendingPathComponent(component)
        }
        guard var components = URLComponents(
            url: endpoint,
            resolvingAgainstBaseURL: false
        ) else {
            throw GmailAPIError.invalidEndpoint
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw GmailAPIError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send<Response: Decodable>(
        _ request: URLRequest,
        decoding type: Response.Type
    ) async throws -> Response {
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            let envelope = try? decoder.decode(GmailErrorEnvelope.self, from: response.body)
            throw GmailAPIError.http(
                statusCode: response.statusCode,
                message: envelope?.error.message,
                reason: envelope?.error.errors?.first?.reason
            )
        }

        do {
            return try decoder.decode(type, from: response.body)
        } catch {
            throw GmailAPIError.invalidResponse
        }
    }
}

enum GmailThreadFormat: String, Equatable, Sendable {
    case full
    case metadata
    case minimal
}

struct GmailThreadPage: Decodable, Equatable, Sendable {
    let threads: [GmailThreadReference]
    let nextPageToken: String?
    let resultSizeEstimate: Int?

    enum CodingKeys: String, CodingKey {
        case threads
        case nextPageToken
        case resultSizeEstimate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        threads = try container.decodeIfPresent([GmailThreadReference].self, forKey: .threads) ?? []
        nextPageToken = try container.decodeIfPresent(String.self, forKey: .nextPageToken)
        resultSizeEstimate = try container.decodeIfPresent(Int.self, forKey: .resultSizeEstimate)
    }
}

struct GmailThreadReference: Decodable, Equatable, Sendable {
    let id: String
    let historyId: String?
    let snippet: String?
}

struct GmailThread: Decodable, Equatable, Sendable {
    let id: String
    let historyId: String?
    let messages: [GmailMessage]

    enum CodingKeys: String, CodingKey {
        case id
        case historyId
        case messages
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        historyId = try container.decodeIfPresent(String.self, forKey: .historyId)
        messages = try container.decodeIfPresent([GmailMessage].self, forKey: .messages) ?? []
    }
}

struct GmailMessage: Decodable, Equatable, Sendable {
    let id: String
    let threadId: String?
    let labelIds: [String]
    let snippet: String?
    let historyId: String?
    let internalDate: String?
    let sizeEstimate: Int?
    let payload: GmailMessagePart?

    enum CodingKeys: String, CodingKey {
        case id
        case threadId
        case labelIds
        case snippet
        case historyId
        case internalDate
        case sizeEstimate
        case payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        threadId = try container.decodeIfPresent(String.self, forKey: .threadId)
        labelIds = try container.decodeIfPresent([String].self, forKey: .labelIds) ?? []
        snippet = try container.decodeIfPresent(String.self, forKey: .snippet)
        historyId = try container.decodeIfPresent(String.self, forKey: .historyId)
        internalDate = try container.decodeIfPresent(String.self, forKey: .internalDate)
        sizeEstimate = try container.decodeIfPresent(Int.self, forKey: .sizeEstimate)
        payload = try container.decodeIfPresent(GmailMessagePart.self, forKey: .payload)
    }
}

struct GmailMessagePart: Decodable, Equatable, Sendable {
    let partId: String?
    let mimeType: String?
    let filename: String?
    let headers: [GmailMessageHeader]
    let body: GmailMessageBody?
    let parts: [GmailMessagePart]

    enum CodingKeys: String, CodingKey {
        case partId
        case mimeType
        case filename
        case headers
        case body
        case parts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        partId = try container.decodeIfPresent(String.self, forKey: .partId)
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        filename = try container.decodeIfPresent(String.self, forKey: .filename)
        headers = try container.decodeIfPresent([GmailMessageHeader].self, forKey: .headers) ?? []
        body = try container.decodeIfPresent(GmailMessageBody.self, forKey: .body)
        parts = try container.decodeIfPresent([GmailMessagePart].self, forKey: .parts) ?? []
    }
}

struct GmailMessageHeader: Decodable, Equatable, Sendable {
    let name: String
    let value: String
}

struct GmailMessageBody: Decodable, Equatable, Sendable {
    let attachmentId: String?
    let size: Int?
    let data: String?
}

private struct GmailLabelMutation: Encodable {
    let addLabelIds: [String]
    let removeLabelIds: [String]
}

private struct GmailSendPayload: Encodable {
    let raw: String
    let threadId: String?
}

private struct GmailErrorEnvelope: Decodable {
    let error: GmailErrorDetail
}

private struct GmailErrorDetail: Decodable {
    let message: String?
    let errors: [GmailErrorReason]?
}

private struct GmailErrorReason: Decodable {
    let reason: String?
}

enum GmailAPIError: Error, Equatable, LocalizedError, Sendable {
    case emptyRFC822Message
    case http(statusCode: Int, message: String?, reason: String?)
    case invalidEndpoint
    case invalidPageSize
    case invalidResponse
    case invalidThreadID

    var errorDescription: String? {
        switch self {
        case .emptyRFC822Message:
            "An RFC 822 message is required."
        case .http(let statusCode, let message, let reason):
            message ?? reason ?? "Gmail returned HTTP \(statusCode)."
        case .invalidEndpoint:
            "ZenMail could not construct the Gmail endpoint."
        case .invalidPageSize:
            "Gmail page size must be between 1 and 500."
        case .invalidResponse:
            "Gmail returned a response ZenMail could not decode."
        case .invalidThreadID:
            "A Gmail thread ID is required."
        }
    }
}
