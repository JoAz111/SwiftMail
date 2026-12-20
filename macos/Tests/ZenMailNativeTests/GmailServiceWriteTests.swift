// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Gmail Service Write Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct GmailServiceWriteTests {
    @Test func createAndRecolorLabelUseGmailUserLabelContracts() async throws {
        let callIndex = LockedCallCounter()
        let harness = try GmailServiceWriteHarness(
            tokenTag: "label-writes",
            fixtures: [
                "label-create": ##"{"id":"Label_42","name":"Launch","type":"user","color":{"backgroundColor":"#c9daf8","textColor":"#000000"}}"##,
                "label-patch": ##"{"id":"Label_42","name":"Launch","type":"user","color":{"backgroundColor":"#c6f3de","textColor":"#000000"}}"##,
            ]
        ) { request in
            let index = callIndex.value
            callIndex.increment()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let color = try #require(json["color"] as? [String: String])
            if index == 0 {
                try RequestMatch(
                    request: request,
                    method: "POST",
                    path: "/gmail/v1/users/me/labels",
                    query: [:]
                ).validate()
                #expect(json["name"] as? String == "Launch")
                #expect(json["labelListVisibility"] as? String == "labelShow")
                #expect(json["messageListVisibility"] as? String == "show")
                #expect(color["backgroundColor"] == "#c9daf8")
                #expect(color["textColor"] == "#000000")
                return "label-create"
            }

            try RequestMatch(
                request: request,
                method: "PATCH",
                path: "/gmail/v1/users/me/labels/Label_42",
                query: [:]
            ).validate()
            #expect(Set(json.keys) == ["color"])
            #expect(color["backgroundColor"] == "#c6f3de")
            #expect(color["textColor"] == "#000000")
            return "label-patch"
        }

        let created = try await harness.service.createLabel(
            name: "Launch",
            backgroundColor: "#c9daf8",
            textColor: "#000000"
        )
        let updated = try await harness.service.updateLabelColor(
            id: try #require(created.identifier),
            backgroundColor: "#c6f3de",
            textColor: "#000000"
        )

        #expect(updated.color?.backgroundColor == "#c6f3de")
        #expect(callIndex.value == 2)
    }

    @Test func deletingLabelUsesTheExactEncodedGmailPath() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "label-delete",
            fixtures: ["label-delete": ""],
            responseOverrides: ["label-delete": .init(statusCode: 204)]
        ) { request in
            try RequestMatch(
                request: request,
                method: "DELETE",
                path: "/gmail/v1/users/me/labels/Label/custom ?#%",
                query: [:]
            ).validate()
            #expect(
                request.url.absoluteString
                    == "https://gmail.googleapis.com/gmail/v1/users/me/labels/Label%2Fcustom%20%3F%23%25"
            )
            #expect(request.body == nil || request.body?.isEmpty == true)
            return "label-delete"
        }

        try await harness.service.deleteLabel(id: "Label/custom ?#%")
    }

    @Test func threadTrashUntrashAndModifyUseExactGmailContracts() async throws {
        let expected: [(String, String, [String: Any]?)] = [
            ("trash", "POST", nil),
            ("untrash", "POST", nil),
            ("modify", "POST", ["addLabelIds": ["SPAM"], "removeLabelIds": ["INBOX"]]),
        ]
        let callIndex = LockedCallCounter()
        let harness = try GmailServiceWriteHarness(
            tokenTag: "thread-actions",
            fixtures: [
                "thread-action-0": #"{"id":"thread/action ?#%","messages":[]}"#,
                "thread-action-1": #"{"id":"thread/action ?#%","messages":[]}"#,
                "thread-action-2": #"{"id":"thread/action ?#%","messages":[]}"#,
            ],
        ) { request in
            let index = callIndex.value
            callIndex.increment()
            let item = expected[index]
            let pathSuffix = "/\(item.0)"
            try RequestMatch(
                request: request,
                method: item.1,
                path: "/gmail/v1/users/me/threads/thread/action ?#%\(pathSuffix)",
                query: [:]
            ).validate()
            if let expectedBody = item.2 {
                let body = try #require(request.body)
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(json["addLabelIds"] as? [String] == expectedBody["addLabelIds"] as? [String])
                #expect(json["removeLabelIds"] as? [String] == expectedBody["removeLabelIds"] as? [String])
            } else {
                #expect(request.body == nil || request.body?.isEmpty == true)
            }
            return "thread-action-\(index)"
        }

        try await harness.service.trashThread(id: "thread/action ?#%")
        try await harness.service.untrashThread(id: "thread/action ?#%")
        try await harness.service.modifyThread(
            id: "thread/action ?#%",
            addLabelIDs: ["SPAM"],
            removeLabelIDs: ["INBOX"]
        )

        #expect(callIndex.value == expected.count)
    }
    @Test func sendRawMessagePostsRawAndThreadID() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "send-raw",
            fixtures: [
                "send-raw": #"{"id":"msg-sent","threadId":"thread-1","labelIds":["SENT"]}"#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "POST",
                path: "/gmail/v1/users/me/messages/send",
                query: [:]
            ).validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["raw"] as? String == "base64url-message")
            #expect(json["threadId"] as? String == "thread-1")
            return "send-raw"
        }

        let sent = try await harness.service.sendRawMessage("base64url-message", threadID: "thread-1")

        #expect(sent.id == "msg-sent")
        #expect(sent.threadId == "thread-1")
        #expect(sent.labelIds == ["SENT"])
    }

    @Test func modifyMessagePostsAddAndRemoveLabels() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "modify-message",
            fixtures: [
                "modify-message": #"{"id":"msg-1","threadId":"thread-1","labelIds":["STARRED","UNREAD"]}"#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "POST",
                path: "/gmail/v1/users/me/messages/msg-1/modify",
                query: [:]
            ).validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["addLabelIds"] as? [String] == ["STARRED"])
            #expect(json["removeLabelIds"] as? [String] == ["INBOX"])
            return "modify-message"
        }

        let sent = try await harness.service.modifyMessage(
            id: "msg-1",
            addLabelIDs: ["STARRED"],
            removeLabelIDs: ["INBOX"]
        )

        #expect(sent.id == "msg-1")
        #expect(sent.threadId == "thread-1")
        #expect(sent.labelIds == ["STARRED", "UNREAD"])
    }

    @Test func archiveBatchModifyRemovesInboxForMessageIDs() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "batch-modify",
            fixtures: ["batch-modify": ""],
            responseOverrides: ["batch-modify": .init(statusCode: 204)]
        ) { request in
            try RequestMatch(
                request: request,
                method: "POST",
                path: "/gmail/v1/users/me/messages/batchModify",
                query: [:]
            ).validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["ids"] as? [String] == ["msg-1", "msg-2"])
            #expect(json["removeLabelIds"] as? [String] == ["INBOX"])
            return "batch-modify"
        }

        try await harness.service.batchModifyMessages(
            ids: ["msg-1", "msg-2"],
            addLabelIDs: [],
            removeLabelIDs: ["INBOX"]
        )
    }

    @Test(arguments: [0, 1_001])
    func batchModifyRejectsInvalidMessageCountsBeforeTransport(count: Int) async throws {
        let transportCalls = LockedCallCounter()
        let harness = try GmailServiceWriteHarness(
            tokenTag: "bmi-\(count)",
            fixtures: [:]
        ) { _ in
            transportCalls.increment()
            return "unexpected"
        }

        await #expect(throws: GmailServiceError.invalidBatchModifyMessageCount(count)) {
            try await harness.service.batchModifyMessages(
                ids: (0..<count).map { "message-\($0)" },
                addLabelIDs: [],
                removeLabelIDs: ["INBOX"]
            )
        }
        #expect(transportCalls.value == 0)
    }

    @Test func batchModifyAcceptsExactlyOneThousandMessageIDs() async throws {
        let expectedIDs = (0..<1_000).map { "message-\($0)" }
        let harness = try GmailServiceWriteHarness(
            tokenTag: "bm-max",
            fixtures: ["batch-modify-maximum": ""],
            responseOverrides: ["batch-modify-maximum": .init(statusCode: 204)]
        ) { request in
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["ids"] as? [String] == expectedIDs)
            return "batch-modify-maximum"
        }

        try await harness.service.batchModifyMessages(
            ids: expectedIDs,
            addLabelIDs: [],
            removeLabelIDs: ["INBOX"]
        )
    }

    @Test func createDraftPostsWrappedRawMessage() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "draft-create",
            fixtures: [
                "draft-create": #"{"id":"draft-1","message":{"id":"msg-draft-1","threadId":"thread-9","labelIds":["DRAFT"]}}"#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "POST",
                path: "/gmail/v1/users/me/drafts",
                query: [:]
            ).validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let message = try #require(json["message"] as? [String: Any])
            #expect(message["raw"] as? String == "draft-raw")
            #expect(message["threadId"] as? String == "thread-9")
            return "draft-create"
        }

        let draft = try await harness.service.createDraft(raw: "draft-raw", threadID: "thread-9")

        #expect(draft.id == "draft-1")
        #expect(draft.message?.id == "msg-draft-1")
        #expect(draft.message?.threadId == "thread-9")
    }

    @Test func updateDraftPutsDraftIDAndWrappedMessage() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "draft-update",
            fixtures: [
                "draft-update": #"{"id":"draft-1","message":{"id":"msg-draft-2","threadId":"thread-10","labelIds":["DRAFT"]}}"#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "PUT",
                path: "/gmail/v1/users/me/drafts/draft-1",
                query: [:]
            ).validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["id"] as? String == "draft-1")
            let message = try #require(json["message"] as? [String: Any])
            #expect(message["raw"] as? String == "draft-raw-updated")
            #expect(message["threadId"] as? String == "thread-10")
            return "draft-update"
        }

        let draft = try await harness.service.updateDraft(
            id: "draft-1",
            raw: "draft-raw-updated",
            threadID: "thread-10"
        )

        #expect(draft.id == "draft-1")
        #expect(draft.message?.id == "msg-draft-2")
        #expect(draft.message?.threadId == "thread-10")
    }

    @Test func sendDraftPostsDraftID() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "draft-send",
            fixtures: [
                "draft-send": #"{"id":"msg-sent","threadId":"thread-11","labelIds":["SENT"]}"#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "POST",
                path: "/gmail/v1/users/me/drafts/send",
                query: [:]
            ).validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["id"] as? String == "draft-1")
            return "draft-send"
        }

        let sent = try await harness.service.sendDraft(id: "draft-1")

        #expect(sent.id == "msg-sent")
        #expect(sent.threadId == "thread-11")
        #expect(sent.labelIds == ["SENT"])
    }

    @Test func deleteDraftUsesExactEncodedPathAndEmptyBody() async throws {
        let harness = try GmailServiceWriteHarness(
            tokenTag: "draft-delete",
            fixtures: ["draft-delete": ""],
            responseOverrides: ["draft-delete": .init(statusCode: 204)]
        ) { request in
            try RequestMatch(
                request: request,
                method: "DELETE",
                path: "/gmail/v1/users/me/drafts/gmail/draft ?#%",
                query: [:]
            ).validate()
            #expect(request.url.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/drafts/gmail%2Fdraft%20%3F%23%25")
            #expect(request.body == nil || request.body?.isEmpty == true)
            return "draft-delete"
        }

        try await harness.service.deleteDraft(id: "gmail/draft ?#%")
    }

    @Test(arguments: [400, 404, 429, 503])
    func deleteDraftPreservesTypedHTTPClassification(statusCode: Int) async throws {
        let name = "draft-delete-\(statusCode)"
        let harness = try GmailServiceWriteHarness(
            tokenTag: name,
            fixtures: [name: #"{"error":{"message":"redacted"}}"#],
            responseOverrides: [name: .init(statusCode: statusCode)]
        ) { request in
            try RequestMatch(
                request: request,
                method: "DELETE",
                path: "/gmail/v1/users/me/drafts/draft",
                query: [:]
            ).validate()
            return name
        }

        do {
            try await harness.service.deleteDraft(id: "draft")
            Issue.record("expected typed request failure")
        } catch let GmailServiceError.requestFailed(failure) {
            #expect(failure.statusCode == statusCode)
            if statusCode == 429 || statusCode == 503 {
                guard case .retryAfter = failure.outcome else {
                    Issue.record("expected retryAfter")
                    return
                }
            } else {
                #expect(failure.outcome == .permanentFailure)
            }
        }
    }
}

private final class LockedCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private struct GmailServiceWriteHarness {
    let service: GmailService
    private let tokenStore: OAuthTokenStore
    private let fixturesDirectory: URL
    private let email = "person@example.com"

    init(
        tokenTag: String,
        fixtures: [String: String],
        responseOverrides: [String: FixtureResponseOverride] = [:],
        fixtureName: @escaping @Sendable (GmailHTTPRequest) throws -> String
    ) throws {
        self.tokenStore = makeTokenStore(tokenTag)
        try tokenStore.store(
            OAuthTokenPair(accessToken: "access-secret-\(tokenTag)", refreshToken: "refresh-secret-\(tokenTag)"),
            email: email
        )
        self.fixturesDirectory = try makeTemporaryDirectory()
        for (name, body) in fixtures {
            let override = responseOverrides[name] ?? FixtureResponseOverride()
            try writeFixture(
                named: name,
                body: body,
                statusCode: override.statusCode,
                headers: override.headers,
                into: fixturesDirectory
            )
        }

        let transport = ReplayGmailHTTPTransport(
            fixturesDirectory: fixturesDirectory,
            allowReplays: true,
            fixtureName: fixtureName
        )
        self.service = GmailService(
            account: Account(id: "acc-1", email: email, displayName: "Person", avatarColor: "#505058"),
            tokenStore: tokenStore,
            transport: transport
        )
    }
}

private struct FixtureResponseOverride {
    var statusCode = 200
    var headers = ["Content-Type": "application/json"]
}

private struct RequestMatch {
    let request: GmailHTTPRequest
    let method: String
    let path: String
    let query: [String: [String]]

    func validate() throws {
        #expect(request.method == method)
        #expect(request.url.path == path)
        let components = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        let actual = Dictionary(grouping: components.queryItems ?? [], by: \.name)
            .mapValues { items in items.compactMap(\.value).sorted() }
        let expected = query.mapValues { $0.sorted() }
        #expect(actual == expected)
        #expect(request.headers["Authorization"]?.hasPrefix("Bearer ") == true)
        #expect(request.headers["Authorization"]?.contains("access-secret") == true)
    }
}

private func writeFixture(
    named name: String,
    body: String,
    statusCode: Int,
    headers: [String: String],
    into directory: URL
) throws {
    let encodedBody = Data(body.utf8).base64EncodedString()
    let fixture = """
    {
      "statusCode": \(statusCode),
      "headers": \(try encodeJSONString(headers)),
      "bodyBase64": "\(encodedBody)"
    }
    """
    try fixture.write(to: directory.appending(path: "\(name).json"), atomically: true, encoding: .utf8)
}

private func encodeJSONString(_ value: [String: String]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    return try #require(String(data: data, encoding: .utf8))
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func makeTokenStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-gmail-write-access-\(tag)-\(run)",
        refreshService: "zenmail-gmail-write-refresh-\(tag)-\(run)"
    )
}
