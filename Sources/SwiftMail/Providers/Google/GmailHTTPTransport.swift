// SPDX-License-Identifier: MIT
//
// This file defines Gmail's HTTP boundary plus live, replay, and recording implementations.
// It transports opaque bytes and does not classify Gmail errors or manage OAuth credentials.

import Foundation

struct GmailHTTPRequest: Sendable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?
    var priority: GmailRequestPriority = .normal
}

/// Wire priority for one Gmail call. Callers already encode intent in Swift
/// task priority (demand reads `.userInitiated`, prefetch and sync `.utility`),
/// so the service derives this from the calling task. URLSession sends it to
/// the server as HTTP/2 priority / HTTP/3 urgency.
enum GmailRequestPriority: Equatable, Sendable {
    case high
    case normal
    case low

    init(taskPriority: TaskPriority) {
        if taskPriority >= .userInitiated {
            self = .high
        } else if taskPriority <= .utility {
            self = .low
        } else {
            self = .normal
        }
    }

    var urlSessionTaskPriority: Float {
        switch self {
        case .high: URLSessionTask.highPriority
        case .normal: URLSessionTask.defaultPriority
        case .low: URLSessionTask.lowPriority
        }
    }
}

struct GmailHTTPResponse: Equatable, Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

protocol GmailHTTPTransport: Sendable {
    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse
}

struct URLSessionGmailHTTPTransport: GmailHTTPTransport {
    private let session: URLSession

    /// Gmail traffic gets its own session so its policy doesn't leak into
    /// (or inherit from) `URLSession.shared`.
    static let gmailSession = URLSession(configuration: makeGmailSessionConfiguration())

    /// Gmail JSON is persisted in Core Data and nothing revalidates it with
    /// ETags, so a URL cache would only duplicate mail on disk. The per-host
    /// connection limit is left at its default: HTTP/2 and HTTP/3 multiplex
    /// on one connection and ignore it.
    static func makeGmailSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    init(session: URLSession = Self.gmailSession) {
        self.session = session
    }

    static func urlRequest(for request: GmailHTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        // Gmail's API front end serves HTTP/3; the hint lets the first
        // connection race QUIC instead of waiting for Alt-Svc discovery.
        urlRequest.assumesHTTP3Capable = request.url.host() == "gmail.googleapis.com"
        return urlRequest
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        let urlRequest = Self.urlRequest(for: request)
        let (body, response) = try await session.data(
            for: urlRequest,
            delegate: GmailTaskPriorityDelegate(priority: request.priority.urlSessionTaskPriority)
        )
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GmailHTTPTransportError.invalidResponse
        }

        return GmailHTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: httpResponse.allHeaderFields.reduce(into: [:]) { partialResult, item in
                guard let key = item.key as? String else { return }
                partialResult[key] = String(describing: item.value)
            },
            body: body
        )
    }
}

/// The async `data(for:)` API never exposes its task, so priority is applied
/// the moment the session creates it, before any bytes are sent.
private final class GmailTaskPriorityDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let priority: Float

    init(priority: Float) {
        self.priority = priority
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        task.priority = priority
    }
}

actor ReplayGmailHTTPTransport: GmailHTTPTransport {
    private let fixturesDirectory: URL
    private let fixtureName: @Sendable (GmailHTTPRequest) throws -> String
    private let allowReplays: Bool
    private var usedRequestKeys = Set<String>()

    init(
        fixturesDirectory: URL,
        allowReplays: Bool = false,
        fixtureName: @escaping @Sendable (GmailHTTPRequest) throws -> String
    ) {
        self.fixturesDirectory = fixturesDirectory
        self.allowReplays = allowReplays
        self.fixtureName = fixtureName
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        let requestKey = try normalizedRequestKey(for: request)
        if !allowReplays && usedRequestKeys.contains(requestKey) {
            throw GmailHTTPTransportError.duplicateReplay(requestKey)
        }

        let name = try fixtureName(request)
        let fixtureURL = fixturesDirectory.appending(path: "\(name).json")
        guard FileManager.default.fileExists(atPath: fixtureURL.path()) else {
            throw GmailHTTPTransportError.missingFixture(name)
        }

        let data = try Data(contentsOf: fixtureURL)
        let fixture = try JSONDecoder().decode(RecordedFixture.self, from: data)
        guard let body = Data(base64Encoded: fixture.bodyBase64) else {
            throw GmailHTTPTransportError.invalidFixtureBody(name)
        }

        if !allowReplays {
            usedRequestKeys.insert(requestKey)
        }

        return GmailHTTPResponse(
            statusCode: fixture.statusCode,
            headers: fixture.headers,
            body: body
        )
    }
}

actor RecordingGmailHTTPTransport: GmailHTTPTransport {
    private let base: any GmailHTTPTransport
    private let fixturesDirectory: URL
    private let fixtureName: @Sendable (GmailHTTPRequest) throws -> String

    init(
        base: any GmailHTTPTransport,
        fixturesDirectory: URL,
        fixtureName: @escaping @Sendable (GmailHTTPRequest) throws -> String
    ) {
        self.base = base
        self.fixturesDirectory = fixturesDirectory
        self.fixtureName = fixtureName
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        let response = try await base.send(request)
        try FileManager.default.createDirectory(at: fixturesDirectory, withIntermediateDirectories: true)

        let name = try fixtureName(request)
        let fixtureURL = fixturesDirectory.appending(path: "\(name).json")
        let fixture = RecordedFixture(
            statusCode: response.statusCode,
            headers: response.headers,
            bodyBase64: response.body.base64EncodedString()
        )
        let data = try JSONEncoder().encode(fixture)
        try data.write(to: fixtureURL)
        return response
    }
}

enum GmailHTTPTransportError: Error, Equatable {
    case duplicateReplay(String)
    case invalidFixtureBody(String)
    case invalidResponse
    case missingFixture(String)
}

private struct RecordedFixture: Codable, Equatable {
    let statusCode: Int
    let headers: [String: String]
    let bodyBase64: String
}

private func normalizedRequestKey(for request: GmailHTTPRequest) throws -> String {
    guard var components = URLComponents(url: request.url, resolvingAgainstBaseURL: false) else {
        throw GmailHTTPTransportError.invalidResponse
    }
    let normalizedItems = (components.queryItems ?? []).sorted {
        if $0.name == $1.name {
            return ($0.value ?? "") < ($1.value ?? "")
        }
        return $0.name < $1.name
    }
    components.queryItems = normalizedItems.isEmpty ? nil : normalizedItems
    let normalizedURL = components.percentEncodedQuery.map { "\(components.path)?\($0)" } ?? components.path
    return "\(request.method.uppercased()) \(normalizedURL)"
}
