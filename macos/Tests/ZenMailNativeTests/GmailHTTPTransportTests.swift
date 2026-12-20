// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Gmail HTTP Transport Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func replayReturnsExpectedStatusHeadersAndBody() async throws {
    let fixturesDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixturesDirectory) }

    let fixtureURL = fixturesDirectory.appending(path: "thread-list.json")
    let fixture = """
    {
      "statusCode": 200,
      "headers": {
        "Content-Type": "application/json"
      },
      "bodyBase64": "eyJvayI6dHJ1ZX0="
    }
    """
    try fixture.write(to: fixtureURL, atomically: true, encoding: .utf8)

    let transport = ReplayGmailHTTPTransport(
        fixturesDirectory: fixturesDirectory,
        fixtureName: { _ in "thread-list" }
    )

    let request = GmailHTTPRequest(
        method: "GET",
        url: try #require(URL(string: "https://example.com/gmail/v1/users/me/threads?labelIds=INBOX&maxResults=10")),
        headers: ["Accept": "application/json"],
        body: nil
    )

    let response = try await transport.send(request)

    #expect(response.statusCode == 200)
    #expect(response.headers["Content-Type"] == "application/json")
    #expect(String(data: response.body, encoding: .utf8) == #"{"ok":true}"#)
}

@Test func replayNormalizesQueryOrdering() async throws {
    let fixturesDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixturesDirectory) }

    try """
    {
      "statusCode": 204,
      "headers": {},
      "bodyBase64": ""
    }
    """.write(
        to: fixturesDirectory.appending(path: "normalized.json"),
        atomically: true,
        encoding: .utf8
    )

    let transport = ReplayGmailHTTPTransport(
        fixturesDirectory: fixturesDirectory,
        allowReplays: true,
        fixtureName: { _ in "normalized" }
    )

    let first = GmailHTTPRequest(
        method: "GET",
        url: try #require(URL(string: "https://example.com/gmail/v1/users/me/messages?b=2&a=1")),
        headers: [:],
        body: nil
    )
    let second = GmailHTTPRequest(
        method: "GET",
        url: try #require(URL(string: "https://other-host.invalid/gmail/v1/users/me/messages?a=1&b=2")),
        headers: [:],
        body: nil
    )

    let firstResponse = try await transport.send(first)
    let secondResponse = try await transport.send(second)

    #expect(firstResponse.statusCode == 204)
    #expect(secondResponse.statusCode == 204)
}

@Test func replayFailsLoudlyForMissingFixture() async throws {
    let fixturesDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixturesDirectory) }

    let transport = ReplayGmailHTTPTransport(
        fixturesDirectory: fixturesDirectory,
        fixtureName: { _ in "missing-fixture" }
    )

    let request = GmailHTTPRequest(
        method: "GET",
        url: try #require(URL(string: "https://example.com/gmail/v1/users/me/profile")),
        headers: [:],
        body: nil
    )

    await #expect(throws: GmailHTTPTransportError.missingFixture("missing-fixture")) {
        _ = try await transport.send(request)
    }
}

@Test func replayAllowsRetryAfterMissingFixtureIsCreated() async throws {
    let fixturesDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixturesDirectory) }

    let transport = ReplayGmailHTTPTransport(
        fixturesDirectory: fixturesDirectory,
        fixtureName: { _ in "retryable" }
    )

    let request = GmailHTTPRequest(
        method: "GET",
        url: try #require(URL(string: "https://example.com/gmail/v1/users/me/profile")),
        headers: [:],
        body: nil
    )

    await #expect(throws: GmailHTTPTransportError.missingFixture("retryable")) {
        _ = try await transport.send(request)
    }

    try """
    {
      "statusCode": 200,
      "headers": {},
      "bodyBase64": "e30="
    }
    """.write(
        to: fixturesDirectory.appending(path: "retryable.json"),
        atomically: true,
        encoding: .utf8
    )

    let response = try await transport.send(request)

    #expect(response.statusCode == 200)
    #expect(String(data: response.body, encoding: .utf8) == "{}")
}

@Test func replayRejectsUnexpectedDuplicateUse() async throws {
    let fixturesDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixturesDirectory) }

    try """
    {
      "statusCode": 200,
      "headers": {},
      "bodyBase64": ""
    }
    """.write(
        to: fixturesDirectory.appending(path: "once.json"),
        atomically: true,
        encoding: .utf8
    )

    let transport = ReplayGmailHTTPTransport(
        fixturesDirectory: fixturesDirectory,
        fixtureName: { _ in "once" }
    )

    let request = GmailHTTPRequest(
        method: "GET",
        url: try #require(URL(string: "https://example.com/gmail/v1/users/me/labels")),
        headers: [:],
        body: nil
    )

    _ = try await transport.send(request)

    await #expect(throws: GmailHTTPTransportError.duplicateReplay("GET /gmail/v1/users/me/labels")) {
        _ = try await transport.send(request)
    }
}

@Test func recordingWritesExpectedJSONShapeWithBase64Body() async throws {
    let fixturesDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: fixturesDirectory) }

    let transport = RecordingGmailHTTPTransport(
        base: StubGmailHTTPTransport(
            response: GmailHTTPResponse(
                statusCode: 201,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"draft":true}"#.utf8)
            )
        ),
        fixturesDirectory: fixturesDirectory,
        fixtureName: { _ in "recorded-draft" }
    )

    let request = GmailHTTPRequest(
        method: "POST",
        url: try #require(URL(string: "https://example.com/gmail/v1/users/me/drafts")),
        headers: ["Content-Type": "application/json"],
        body: Data("{}".utf8)
    )

    let response = try await transport.send(request)
    let data = try Data(contentsOf: fixturesDirectory.appending(path: "recorded-draft.json"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(response.statusCode == 201)
    #expect(json["statusCode"] as? Int == 201)
    #expect((json["headers"] as? [String: String])?["Content-Type"] == "application/json")
    #expect(json["bodyBase64"] as? String == "eyJkcmFmdCI6dHJ1ZX0=")
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private struct StubGmailHTTPTransport: GmailHTTPTransport {
    let response: GmailHTTPResponse

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        response
    }
}
