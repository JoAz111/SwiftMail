// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the Gmail URLSession tuning: a dedicated session with no
// URL cache, HTTP/3 racing for Gmail, gzip-capable user agents on every request, and per-call task
// priority so a thread the user opened outruns background sync on the same connection.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct GmailSessionTuningTests {
    /// Gmail JSON is persisted in Core Data; a URL cache would only duplicate
    /// mail bodies on disk (in the shared cache) and never serve a hit.
    @Test func dedicatedGmailSessionHasNoURLCache() {
        let configuration = URLSessionGmailHTTPTransport.makeGmailSessionConfiguration()
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)

        let session = URLSessionGmailHTTPTransport.gmailSession
        #expect(session !== URLSession.shared)
        #expect(session.configuration.urlCache == nil)
    }

    /// Without the hint, the first Gmail connection each launch is HTTP/2 and
    /// only later requests race QUIC after Alt-Svc discovery.
    @Test func gmailRequestsAssumeHTTP3Capability() throws {
        let gmail = GmailHTTPRequest(
            method: "GET",
            url: try #require(URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/profile")),
            headers: [:],
            body: nil
        )
        let other = GmailHTTPRequest(
            method: "GET",
            url: try #require(URL(string: "https://example.com/gmail/v1/users/me/profile")),
            headers: [:],
            body: nil
        )

        #expect(URLSessionGmailHTTPTransport.urlRequest(for: gmail).assumesHTTP3Capable)
        #expect(!URLSessionGmailHTTPTransport.urlRequest(for: other).assumesHTTP3Capable)
    }

    /// The app already encodes intent in Swift task priority: demand reads run
    /// at `.userInitiated`, prefetch and sync at `.utility`. The wire priority
    /// must follow, or background sync competes equally with the open thread.
    @Test(arguments: [
        (TaskPriority.high, GmailRequestPriority.high),
        (TaskPriority.userInitiated, GmailRequestPriority.high),
        (TaskPriority.medium, GmailRequestPriority.normal),
        (TaskPriority.utility, GmailRequestPriority.low),
        (TaskPriority.low, GmailRequestPriority.low),
        (TaskPriority.background, GmailRequestPriority.low),
    ])
    func taskPriorityMapsToRequestPriority(task: TaskPriority, expected: GmailRequestPriority) {
        #expect(GmailRequestPriority(taskPriority: task) == expected)
    }

    @Test func requestPrioritiesMapToURLSessionNamedPriorities() {
        #expect(GmailRequestPriority.high.urlSessionTaskPriority == URLSessionTask.highPriority)
        #expect(GmailRequestPriority.normal.urlSessionTaskPriority == URLSessionTask.defaultPriority)
        #expect(GmailRequestPriority.low.urlSessionTaskPriority == URLSessionTask.lowPriority)
    }

    /// End to end through a real URLSession: the task that reaches the loading
    /// system carries the request's priority and the HTTP/3 hint.
    @Test func liveTransportSetsTaskPriorityAndHTTP3HintOnTheWire() async throws {
        let configuration = URLSessionGmailHTTPTransport.makeGmailSessionConfiguration()
        configuration.protocolClasses = [PriorityRecordingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let transport = URLSessionGmailHTTPTransport(session: session)

        func send(_ priority: GmailRequestPriority, id: String) async throws -> GmailHTTPResponse {
            try await transport.send(GmailHTTPRequest(
                method: "GET",
                url: try #require(URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/threads/\(id)")),
                headers: [PriorityRecordingURLProtocol.probeHeader: id],
                body: nil,
                priority: priority
            ))
        }

        let high = try await send(.high, id: "demand")
        let low = try await send(.low, id: "prefetch")

        #expect(high.statusCode == 200)
        #expect(low.statusCode == 200)
        let demand = try #require(PriorityRecordingURLProtocol.observation(for: "demand"))
        let prefetch = try #require(PriorityRecordingURLProtocol.observation(for: "prefetch"))
        #expect(demand.taskPriority == URLSessionTask.highPriority)
        #expect(prefetch.taskPriority == URLSessionTask.lowPriority)
        #expect(demand.assumesHTTP3Capable)
        #expect(prefetch.assumesHTTP3Capable)
    }

    /// Opening a thread and prefetching one call the same service method; only
    /// the calling task's priority tells them apart.
    @Test func sameCallAtDemandAndPrefetchPriorityGetsDifferentWirePriority() async throws {
        let fixture = try TuningServiceFixture(tag: "priority-split", responses: [
            .ok(#"{"id":"t1","messages":[]}"#),
            .ok(#"{"id":"t1","messages":[]}"#),
        ])
        let service = fixture.service

        _ = try await unescalated(.userInitiated) { try await service.fetchRawThread(id: "t1") }
        _ = try await unescalated(.utility) { try await service.fetchRawThread(id: "t1") }

        let priorities = await fixture.transport.recordedRequests.map(\.priority)
        #expect(priorities == [.high, .low])
    }

    /// Awaiting a task's value escalates it to the waiter's priority. When the
    /// user is waiting on work that started as a prefetch, its later requests
    /// must go out at the escalated priority, not the original one.
    @Test func escalatedBackgroundWorkSendsAtTheEscalatedPriority() async throws {
        let fixture = try TuningServiceFixture(tag: "escalation", responses: [
            .ok(#"{"id":"t1","messages":[]}"#),
        ])
        let service = fixture.service

        _ = try await unescalated(.userInitiated) {
            try await Task(priority: .utility) { try await service.fetchRawThread(id: "t1") }.value
        }

        let priorities = await fixture.transport.recordedRequests.map(\.priority)
        #expect(priorities == [.high])
    }

    /// Hand-built JSON calls (attachments, send, label writes) take the same
    /// priority path as GTLR-built queries.
    @Test func handBuiltJSONRequestsCarryTaskPriority() async throws {
        let fixture = try TuningServiceFixture(tag: "json-priority", responses: [
            .ok(#"{"data":"aGk"}"#),
            .ok(#"{"id":"m1","threadId":"t1"}"#),
        ])
        let service = fixture.service

        _ = try await unescalated(.userInitiated) {
            try await service.fetchAttachment(messageID: "m1", attachmentID: "a1")
        }
        _ = try await unescalated(.utility) {
            try await service.modifyMessage(id: "m1", addLabelIDs: [], removeLabelIDs: ["UNREAD"])
        }

        let priorities = await fixture.transport.recordedRequests.map(\.priority)
        #expect(priorities == [.high, .low])
    }

    /// The 401 → refresh → retry path rebuilds the request; it must not drop a
    /// user-initiated call to default priority on the retry.
    @Test func authRetryKeepsTheOriginalPriority() async throws {
        let fixture = try TuningServiceFixture(
            tag: "retry-priority",
            responses: [
                .init(
                    statusCode: 401,
                    headers: ["WWW-Authenticate": "Bearer realm=\"gmail\", error=\"invalid_token\""],
                    body: Data(#"{"error":{"status":"UNAUTHENTICATED"}}"#.utf8)
                ),
                .ok(#"{"data":"aGk"}"#),
            ],
            tokenRefresher: { _ in "fresh-token" }
        )
        let service = fixture.service

        _ = try await unescalated(.userInitiated) {
            try await service.fetchAttachment(messageID: "m1", attachmentID: "a1")
        }

        let requests = await fixture.transport.recordedRequests
        #expect(requests.count == 2)
        #expect(requests.map(\.priority) == [.high, .high])
        #expect(requests.last?.headers["Authorization"] == "Bearer fresh-token")
    }

    /// GTLR appends "(gzip)" because Google servers look for it in the user
    /// agent before gzip-encoding responses. Hand-built JSON requests must send
    /// the identical user agent, or attachments and sends come back unzipped.
    @Test func handBuiltJSONRequestsReuseTheGTLRGzipUserAgent() async throws {
        let fixture = try TuningServiceFixture(tag: "gzip-ua", responses: [
            .ok(#"{"emailAddress":"person@example.com","historyId":"1"}"#),
            .ok(#"{"data":"aGk"}"#),
        ])

        _ = try await fixture.service.fetchProfile()
        _ = try await fixture.service.fetchAttachment(messageID: "m1", attachmentID: "a1")

        let requests = await fixture.transport.recordedRequests
        let gtlrAgent = try #require(requests.first?.headers["User-Agent"])
        #expect(gtlrAgent.hasSuffix("(gzip)"))
        #expect(requests.last?.headers["User-Agent"] == gtlrAgent)
    }
}

// MARK: - Fixtures

/// Runs `body` in a task at `priority` and waits through a continuation, which
/// (unlike `Task.value`) does not escalate the task to the test's priority.
private func unescalated<T: Sendable>(
    _ priority: TaskPriority,
    _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        Task(priority: priority) {
            do {
                continuation.resume(returning: try await body())
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

private struct TuningServiceFixture {
    let service: GmailService
    let transport: TuningRecordingTransport

    init(
        tag: String,
        responses: [GmailHTTPResponse],
        tokenRefresher: (@Sendable (String) async throws -> String)? = nil
    ) throws {
        let run = UUID().uuidString.prefix(8)
        let tokenStore = OAuthTokenStore(
            accessService: "zenmail-gmail-tuning-access-\(tag)-\(run)",
            refreshService: "zenmail-gmail-tuning-refresh-\(tag)-\(run)"
        )
        let email = "person@example.com"
        try tokenStore.store(
            OAuthTokenPair(accessToken: "access-secret-\(tag)", refreshToken: "refresh-secret-\(tag)"),
            email: email
        )
        transport = TuningRecordingTransport(responses: responses)
        service = GmailService(
            account: Account(id: "acc-1", email: email, displayName: "Person", avatarColor: "#505058"),
            tokenStore: tokenStore,
            transport: transport,
            tokenRefresher: tokenRefresher
        )
    }
}

private actor TuningRecordingTransport: GmailHTTPTransport {
    private var responses: [GmailHTTPResponse]
    private(set) var recordedRequests: [GmailHTTPRequest] = []

    init(responses: [GmailHTTPResponse]) {
        self.responses = responses
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        recordedRequests.append(request)
        guard !responses.isEmpty else { throw GmailHTTPTransportError.invalidResponse }
        return responses.removeFirst()
    }
}

private extension GmailHTTPResponse {
    static func ok(_ json: String) -> GmailHTTPResponse {
        GmailHTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }
}

/// Records what the URL loading system actually received for each probe id.
private final class PriorityRecordingURLProtocol: URLProtocol, @unchecked Sendable {
    struct Observation: Sendable {
        let taskPriority: Float?
        let assumesHTTP3Capable: Bool
    }

    static let probeHeader = "X-ZenMail-Test-Probe"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var observations: [String: Observation] = [:]

    static func observation(for id: String) -> Observation? {
        lock.withLock { observations[id] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canInit(with task: URLSessionTask) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let id = request.value(forHTTPHeaderField: Self.probeHeader) {
            let observation = Observation(
                taskPriority: task?.priority,
                assumesHTTP3Capable: request.assumesHTTP3Capable
            )
            Self.lock.withLock { Self.observations[id] = observation }
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
