// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Gmail Service Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import GoogleAPIClientForREST_Gmail
import Security
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct GmailServiceTests {
    @Test func fetchProfileBuildsExpectedEndpointAndParsesFixture() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "profile",
            fixtures: [
                "profile": #"""
                {
                  "emailAddress": "person@example.com",
                  "historyId": "12345",
                  "messagesTotal": 42,
                  "threadsTotal": 7
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/profile",
                query: [:]
            ).validate()
            return "profile"
        }

        let profile = try await harness.service.fetchProfile()

        #expect(profile.emailAddress == "person@example.com")
        #expect(profile.historyId?.uint64Value == 12345)
        #expect(profile.messagesTotal?.intValue == 42)
        #expect(profile.threadsTotal?.intValue == 7)
    }

    /// Every Gmail call builds its URL through GTLR. If that completion hops
    /// through the main queue, sync traffic contends with (and stalls behind)
    /// UI work. With the main thread blocked, the request must still reach
    /// the transport.
    @MainActor
    @Test func requestConstructionDoesNotHopThroughTheMainThread() async throws {
        let reachedTransport = DispatchSemaphore(value: 0)
        let harness = try GmailServiceHarness(
            tokenTag: "off-main-callback",
            fixtures: [
                "profile": #"{ "emailAddress": "person@example.com", "historyId": "1" }"#
            ]
        ) { _ in
            reachedTransport.signal()
            return "profile"
        }
        let service = harness.service

        let fetch = Task.detached { try await service.fetchProfile() }
        let reached = blockCurrentThread(until: reachedTransport, seconds: 5)

        #expect(reached, "GTLR request construction waited on the (blocked) main queue")
        _ = try await fetch.value
    }

    @Test func listLabelsBuildsExpectedEndpointAndParsesFixture() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "labels",
            fixtures: [
                "labels": #"""
                {
                  "labels": [
                    { "id": "INBOX", "name": "INBOX", "type": "system" },
                    { "id": "Label_1", "name": "Receipts", "type": "user" }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/labels",
                query: [:]
            ).validate()
            return "labels"
        }

        let response = try await harness.service.fetchLabels()

        let labels = try #require(response.labels)
        #expect(labels.count == 2)
        #expect(labels[0].identifier == "INBOX")
        #expect(labels[1].name == "Receipts")
    }

    @Test func fetchLabelBuildsExpectedEndpointAndParsesFixture() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "label-get",
            fixtures: [
                "label": #"""
                {
                  "id": "Label_1",
                  "name": "Receipts",
                  "type": "user",
                  "messagesUnread": 3,
                  "threadsUnread": 2,
                  "color": {
                    "backgroundColor": "#5399f8",
                    "textColor": "#ffffff"
                  }
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/labels/Label_1",
                query: [:]
            ).validate()
            return "label"
        }

        let label = try await harness.service.fetchLabel(id: "Label_1")

        #expect(label.identifier == "Label_1")
        #expect(label.name == "Receipts")
        #expect(label.messagesUnread?.intValue == 3)
        #expect(label.threadsUnread?.intValue == 2)
        #expect(label.color?.backgroundColor == "#5399f8")
    }

    @Test func listThreadsBuildsExpectedEndpointAndParsesFixture() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "thread-list",
            fixtures: [
                "threads": #"""
                {
                  "nextPageToken": "next-1",
                  "resultSizeEstimate": 99,
                  "threads": [
                    { "id": "thread-1", "snippet": "hello" },
                    { "id": "thread-2", "snippet": "world" }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/threads",
                query: [
                    "includeSpamTrash": ["true"],
                    "labelIds": ["INBOX", "UNREAD"],
                    "maxResults": ["25"],
                    "pageToken": ["page-1"],
                    "q": ["from:bob@example.com"],
                ]
            ).validate()
            return "threads"
        }

        let response = try await harness.service.listThreads(
            labelIDs: ["INBOX", "UNREAD"],
            maxResults: 25,
            pageToken: "page-1",
            query: "from:bob@example.com",
            includeSpamTrash: true
        )

        #expect(response.nextPageToken == "next-1")
        #expect(response.resultSizeEstimate?.intValue == 99)
        #expect(response.threads?.map { $0.identifier } == ["thread-1", "thread-2"])
    }

    @Test func fetchThreadBuildsExpectedEndpointAndParsesFixture() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "thread-get",
            fixtures: [
                "thread": #"""
                {
                  "id": "thread-1",
                  "historyId": "400",
                  "snippet": "full snippet",
                  "messages": [
                    { "id": "msg-1", "threadId": "thread-1" }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/threads/thread-1",
                query: ["format": ["full"]]
            ).validate()
            return "thread"
        }

        let thread = try await harness.service.fetchThread(id: "thread-1")

        #expect(thread.identifier == "thread-1")
        #expect(thread.historyId?.uint64Value == 400)
        #expect(thread.messages?.first?.identifier == "msg-1")
    }

    @Test func listRawDraftPageEncodesExactMessageIDQueryAndPageToken() async throws {
        let messageID = "<draft+lookup@example.com>"
        let harness = try GmailServiceHarness(
            tokenTag: "raw-draft-page",
            fixtures: [
                "raw-draft-page": #"""
                {
                  "nextPageToken": "next/page + 2",
                  "drafts": [
                    { "id": "draft-1", "message": { "id": "msg-1", "threadId": "thread-1" } },
                    { "id": "draft-2", "message": { "id": "msg-2", "threadId": "thread-2" } }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/drafts",
                query: [
                    "pageToken": ["page/token + 1"],
                    "q": ["rfc822msgid:\(messageID)"],
                ]
            ).validate()
            #expect(request.url.absoluteString.contains("q=rfc822msgid%3A%3Cdraft%2Blookup%40example.com%3E"))
            #expect(request.url.absoluteString.contains("pageToken=page%2Ftoken%20%2B%201"))
            return "raw-draft-page"
        }

        let page = try await harness.service.listRawDraftPage(
            rfcMessageID: messageID,
            pageToken: "page/token + 1"
        )

        #expect(page.nextPageToken == "next/page + 2")
        #expect(page.drafts.map(\.id) == ["draft-1", "draft-2"])
        #expect(page.drafts.compactMap(\.message?.id) == ["msg-1", "msg-2"])
    }

    @Test(arguments: [
        #"{"nextPageToken":"next-page","drafts":[]}"#,
        #"{"nextPageToken":"next-page"}"#,
    ])
    func listRawDraftPageDefaultsMissingOrEmptyDraftsToEmptyArray(fixture: String) async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-draft-page-empty",
            fixtures: ["raw-draft-page-empty": fixture]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/drafts",
                query: ["q": ["rfc822msgid:<draft@example.com>"]]
            ).validate()
            return "raw-draft-page-empty"
        }

        let page = try await harness.service.listRawDraftPage(
            rfcMessageID: "<draft@example.com>"
        )

        #expect(page.nextPageToken == "next-page")
        #expect(page.drafts.isEmpty)
    }

    @Test func listRawDraftPageWithoutAQueryWalksGmailCreatedDraftsByThread() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-draft-page-all",
            fixtures: [
                "raw-draft-page-all": #"{"drafts":[{"id":"draft-1","message":{"id":"msg-1","threadId":"thread-1"}}]}"#,
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/drafts",
                query: [
                    "maxResults": ["100"],
                    "pageToken": ["next/page"],
                ]
            ).validate()
            return "raw-draft-page-all"
        }

        let page = try await harness.service.listRawDraftPage(pageToken: "next/page")

        #expect(page.drafts.first?.id == "draft-1")
        #expect(page.drafts.first?.message?.threadId == "thread-1")
    }

    @Test func fetchRawDraftUsesEncodedResourcePathAndRequestsEditableContent() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-draft-get",
            fixtures: [
                "raw-draft-get": #"""
                {
                  "id": "gmail/draft ?#%",
                  "message": {
                    "id": "msg-1",
                    "threadId": "thread-1",
                    "labelIds": ["DRAFT"],
                    "payload": {
                      "headers": [
                        { "name": "Message-ID", "value": "<draft@example.com>" }
                      ]
                    }
                  }
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/drafts/gmail/draft ?#%",
                query: ["format": ["full"]]
            ).validate()
            #expect(request.url.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/drafts/gmail%2Fdraft%20%3F%23%25?format=full")
            return "raw-draft-get"
        }

        let draft = try await harness.service.fetchRawDraft(id: "gmail/draft ?#%")

        #expect(draft.id == "gmail/draft ?#%")
        #expect(draft.message?.id == "msg-1")
        #expect(draft.message?.payload?.headers?.first?.name == "Message-ID")
        #expect(draft.message?.payload?.headers?.first?.value == "<draft@example.com>")
    }

    @Test func listRawThreadPageDecodesThreadIDsAndNextPageToken() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-thread-page",
            fixtures: [
                "raw-thread-page": #"""
                {
                  "nextPageToken": "page-2",
                  "threads": [
                    { "id": "thread-1", "historyId": "101", "snippet": "one" },
                    { "id": "thread-2", "historyId": "102", "snippet": "two" }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/threads",
                query: ["labelIds": ["INBOX"], "maxResults": ["50"]]
            ).validate()
            return "raw-thread-page"
        }

        let page = try await harness.service.listRawThreadPage(labelIDs: ["INBOX"], maxResults: 50)

        #expect(page.nextPageToken == "page-2")
        #expect(page.threads.map(\.id) == ["thread-1", "thread-2"])
    }

    @Test(arguments: [
        #"""
        {
          "nextPageToken": "page-2",
          "threads": []
        }
        """#,
        #"""
        {
          "nextPageToken": "page-2"
        }
        """#,
    ])
    func listRawThreadPageDefaultsMissingOrEmptyThreadsToEmptyArray(fixture: String) async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-thread-page-empty",
            fixtures: ["raw-thread-page-empty": fixture]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/threads",
                query: [:]
            ).validate()
            return "raw-thread-page-empty"
        }

        let page = try await harness.service.listRawThreadPage()

        #expect(page.nextPageToken == "page-2")
        #expect(page.threads.isEmpty)
    }

    @Test func fetchRawThreadDecodesFullMessagesForParser() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-thread-get",
            fixtures: [
                "raw-thread-get": #"""
                {
                  "id": "thread-1",
                  "historyId": "700",
                  "messages": [
                    {
                      "id": "msg-1",
                      "threadId": "thread-1",
                      "labelIds": ["INBOX", "UNREAD", "IMPORTANT"],
                      "internalDate": "1760000000000",
                      "payload": {
                        "mimeType": "text/plain",
                        "headers": [
                          { "name": "From", "value": "Ada <ada@example.com>" },
                          { "name": "To", "value": "jordan@example.com" },
                          { "name": "Subject", "value": "Hello" },
                          { "name": "Message-ID", "value": "<msg-1@example.com>" }
                        ],
                        "body": { "data": "SGVsbG8" }
                      }
                    }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/threads/thread-1",
                query: ["format": ["full"]]
            ).validate()
            return "raw-thread-get"
        }

        let thread = try await harness.service.fetchRawThread(id: "thread-1")

        #expect(thread.id == "thread-1")
        #expect(thread.historyId == "700")
        #expect(thread.messages.map(\.id) == ["msg-1"])
        #expect(thread.messages.first?.labelIds == ["INBOX", "UNREAD", "IMPORTANT"])
    }

    @Test func fetchRawThreadMetadataRequestsHeadersWithoutMessageBodies() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-thread-metadata",
            fixtures: [
                "raw-thread-metadata": #"""
                {
                  "id": "thread-1",
                  "messages": [{
                    "id": "msg-1",
                    "threadId": "thread-1",
                    "labelIds": ["INBOX"],
                    "snippet": "Recent preview",
                    "internalDate": "1760000000000",
                    "payload": {
                      "headers": [
                        { "name": "From", "value": "Ada <ada@example.com>" },
                        { "name": "Subject", "value": "Hello" }
                      ]
                    }
                  }]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/threads/thread-1",
                // Only the headers the parser reads: every other header
                // (Received, DKIM, ARC, …) is bytes downloaded and decoded
                // for nothing on each metadata row.
                query: [
                    "format": ["metadata"],
                    "metadataHeaders": [
                        "Message-ID", "In-Reply-To", "References", "From", "Reply-To",
                        "To", "Cc", "Bcc", "Subject", "Date",
                    ],
                ]
            ).validate()
            return "raw-thread-metadata"
        }

        let thread = try await harness.service.fetchRawThreadMetadata(id: "thread-1")

        #expect(thread.messages.first?.snippet == "Recent preview")
        #expect(thread.messages.first?.payload?.body == nil)
    }

    /// Gmail returns only `metadataHeaders` for metadata rows. If the parser
    /// starts reading a header the request doesn't ask for, metadata rows
    /// silently lose that field. Parsing a header set filtered to the request
    /// list must equal parsing the unfiltered set.
    @Test func metadataHeaderRequestCoversEveryHeaderTheParserReads() throws {
        let allHeaders: [(String, String)] = [
            ("Delivered-To", "me@example.com"),
            ("Received", "from mx.example.com by mx.google.com"),
            ("Return-Path", "<bounce@example.com>"),
            ("DKIM-Signature", "v=1; a=rsa-sha256; d=example.com"),
            ("Authentication-Results", "mx.google.com; spf=pass"),
            ("MIME-Version", "1.0"),
            ("Content-Type", "multipart/alternative; boundary=abc"),
            ("Content-Transfer-Encoding", "7bit"),
            ("Content-ID", "<cid-1@example.com>"),
            ("Content-Disposition", "inline"),
            ("Sender", "Bulk <bulk@example.com>"),
            ("List-Unsubscribe", "<mailto:unsubscribe@example.com>"),
            ("X-Mailer", "Example Mailer"),
            ("Message-Id", "<msg-1@example.com>"),
            ("In-Reply-To", "<parent@example.com>"),
            ("References", "<root@example.com> <parent@example.com>"),
            ("From", "Ada Lovelace <ada@example.com>"),
            ("Reply-To", "Replies <replies@example.com>"),
            ("To", "Grace Hopper <grace@example.com>, alan@example.com"),
            ("Cc", "Cc Person <cc@example.com>"),
            ("Bcc", "bcc@example.com"),
            ("Subject", "=?UTF-8?B?SGVsbG8gd29ybGQ=?="),
            ("Date", "Tue, 11 Jun 2024 11:00:00 +0000"),
        ]
        let requested = Set(GmailService.metadataHeaderNames.map { $0.lowercased() })
        let filtered = allHeaders.filter { requested.contains($0.0.lowercased()) }

        let parser = GmailMessageParser()
        let full = try parser.parse(try metadataMessage(headers: allHeaders))
        let metadataOnly = try parser.parse(try metadataMessage(headers: filtered))

        #expect(metadataOnly == full)
        #expect(full.replyTo.isEmpty == false)
        #expect(full.subject == "Hello world")
    }

    @Test func fetchRawMessageUsesFullFormatAndDecodesAttachmentTree() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-message-get",
            fixtures: [
                "raw-message-get": #"""
                {
                  "id": "msg-1",
                  "threadId": "thread-1",
                  "payload": {
                    "mimeType": "multipart/mixed",
                    "parts": [
                      {
                        "partId": "1",
                        "mimeType": "application/pdf",
                        "filename": "report.pdf",
                        "headers": [{ "name": "Content-ID", "value": "<report@example.test>" }],
                        "body": { "attachmentId": "fresh-id", "size": 17 }
                      }
                    ]
                  }
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/messages/msg-1",
                query: ["format": ["full"]]
            ).validate()
            return "raw-message-get"
        }

        let raw = try await harness.service.fetchRawMessage(id: "msg-1")

        #expect(raw.id == "msg-1")
        #expect(raw.payload?.parts?.first?.body?.attachmentId == "fresh-id")
        #expect(try GmailMessageParser().parse(raw).attachments.first?.contentID == "report@example.test")
    }

    @Test(arguments: [400, 404])
    func requestFailuresRetainStructuralHTTPStatus(statusCode: Int) async throws {
        let name = "status-\(statusCode)"
        let harness = try GmailServiceHarness(
            tokenTag: name,
            fixtures: [name: #"{"error":{"message":"redacted"}}"#],
            responseOverrides: [name: .init(statusCode: statusCode)]
        ) { request in
            try RequestMatch(request: request, method: "GET", path: "/gmail/v1/users/me/profile", query: [:]).validate()
            return name
        }

        do {
            _ = try await harness.service.fetchProfile()
            Issue.record("expected request failure")
        } catch let error as GmailServiceError {
            guard case .requestFailed(let failure) = error else {
                Issue.record("unexpected gmail service error: \(error)")
                return
            }
            #expect(failure.statusCode == statusCode)
            #expect(failure.summary.contains("status=\(statusCode)"))
        }
    }

    @Test func listHistoryBuildsExpectedEndpointAndParsesFixture() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "history",
            fixtures: [
                "history": #"""
                {
                  "historyId": "555",
                  "nextPageToken": "page-2",
                  "history": [
                    {
                      "id": "556",
                      "messagesAdded": [
                        {
                          "message": {
                            "id": "msg-1",
                            "threadId": "thread-1"
                          }
                        }
                      ]
                    }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/history",
                query: [
                    "historyTypes": ["labelAdded", "messageAdded"],
                    "labelId": ["INBOX"],
                    "maxResults": ["50"],
                    "pageToken": ["page-1"],
                    "startHistoryId": ["444"],
                ]
            ).validate()
            return "history"
        }

        let response = try await harness.service.listHistory(
            startHistoryID: 444,
            labelID: "INBOX",
            maxResults: 50,
            pageToken: "page-1",
            historyTypes: ["messageAdded", "labelAdded"]
        )

        #expect(response.historyId?.uint64Value == 555)
        #expect(response.nextPageToken == "page-2")
        #expect(response.history?.first?.messagesAdded?.first?.message?.identifier == "msg-1")
    }

    @Test func listRawHistoryPageDecodesChangedThreadIDsAndCursor() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-history",
            fixtures: [
                "raw-history": #"""
                {
                  "historyId": "900",
                  "nextPageToken": "next-history",
                  "history": [
                    {
                      "id": "899",
                      "messagesAdded": [{ "message": { "id": "msg-1", "threadId": "thread-1" } }],
                      "labelsRemoved": [{ "message": { "id": "msg-2", "threadId": "thread-2" } }]
                    }
                  ]
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/history",
                query: [
                    "historyTypes": ["labelAdded", "labelRemoved", "messageAdded", "messageDeleted"],
                    "startHistoryId": ["800"]
                ]
            ).validate()
            return "raw-history"
        }

        let page = try await harness.service.listRawHistoryPage(startHistoryID: 800)

        #expect(page.historyId == "900")
        #expect(page.nextPageToken == "next-history")
        #expect(page.changedThreadIDs == ["thread-1", "thread-2"])
    }

    @Test func listRawHistoryPageDefaultsMissingHistoryToEmptyArray() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "raw-history-empty",
            fixtures: [
                "raw-history-empty": #"""
                {
                  "historyId": "900",
                  "nextPageToken": "next-history"
                }
                """#
            ]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/history",
                query: [
                    "historyTypes": ["labelAdded", "labelRemoved", "messageAdded", "messageDeleted"],
                    "startHistoryId": ["800"]
                ]
            ).validate()
            return "raw-history-empty"
        }

        let page = try await harness.service.listRawHistoryPage(startHistoryID: 800)

        #expect(page.historyId == "900")
        #expect(page.nextPageToken == "next-history")
        #expect(page.history.isEmpty)
        #expect(page.changedThreadIDs.isEmpty)
    }

    @Test func retryableFailuresUseClassifierOutcomeAndRedactedSummary() async throws {
        let harness = try GmailServiceHarness(
            tokenTag: "retry",
            fixtures: [
                "retry": #"""
                {
                  "error": {
                    "code": 429,
                    "message": "Rate limit"
                  }
                }
                """#
            ],
            responseOverrides: [
                "retry": .init(
                    statusCode: 429,
                    headers: [
                        "Retry-After": "120",
                        "WWW-Authenticate": "Bearer secret-token"
                    ]
                )
            ]
        ) { request in
            try RequestMatch(request: request, method: "GET", path: "/gmail/v1/users/me/profile", query: [:]).validate()
            return "retry"
        }

        do {
            _ = try await harness.service.fetchProfile()
            Issue.record("expected retryable failure")
        } catch let error as GmailServiceError {
            guard case .requestFailed(let failure) = error else {
                Issue.record("unexpected gmail service error: \(error)")
                return
            }
            guard case .retryAfter(let retryDate) = failure.outcome else {
                Issue.record("expected retryAfter outcome, got \(failure.outcome)")
                return
            }
            #expect(retryDate != nil)
            #expect(failure.statusCode == 429)
            #expect(failure.summary.contains("status=429"))
            #expect(failure.summary.contains("WWW-Authenticate=Bearer [token]"))
            #expect(!failure.summary.contains("secret-token"))
        }
    }

    @Test(arguments: [401, 403])
    func authFailuresMapToLoginFailedStatus(statusCode: Int) async throws {
        let name = "auth-\(statusCode)"
        let harness = try GmailServiceHarness(
            tokenTag: name,
            fixtures: [
                name: #"""
                {
                  "error": {
                    "code": \#(statusCode),
                    "message": "Invalid Credentials"
                  }
                }
                """#
            ],
            responseOverrides: [
                name: .init(
                    statusCode: statusCode,
                    headers: ["WWW-Authenticate": "Bearer realm=\"gmail\", error=\"invalid_token\""]
                )
            ]
        ) { request in
            try RequestMatch(request: request, method: "GET", path: "/gmail/v1/users/me/profile", query: [:]).validate()
            return name
        }

        do {
            _ = try await harness.service.fetchProfile()
            Issue.record("expected auth failure")
        } catch let error as GmailServiceError {
            #expect(error.engineStatus == .loginFailed)
        }
    }

    /// An access token inside its expiry margin is refreshed before the
    /// request instead of burning a 401 + refresh + retry every hour.
    @Test func expiringAccessTokenRefreshesBeforeTheRequest() async throws {
        let clock = GmailTokenTestClock()
        let store = makeTokenStore("proactive-refresh", clock: clock)
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "expiring-access", refreshToken: "refresh-1"),
            email: "person@example.com",
            accessTokenExpiresAt: clock.now.addingTimeInterval(30)
        )
        let transport = ScriptedTransport(responses: [.success(profileResponse)])
        let refresher = RefresherSpy(result: .success("fresh-access"))
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: nil, avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { email in try await refresher.refresh(email: email) }
        )

        _ = try await service.fetchProfile()

        #expect(await refresher.callCount == 1)
        let requests = await transport.recordedRequests
        #expect(requests.count == 1)
        #expect(requests.first?.headers["Authorization"] == "Bearer fresh-access")
    }

    @Test func accessTokenWithTimeRemainingIsUsedWithoutRefreshing() async throws {
        let clock = GmailTokenTestClock()
        let store = makeTokenStore("no-proactive-refresh", clock: clock)
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "valid-access", refreshToken: "refresh-1"),
            email: "person@example.com",
            accessTokenExpiresAt: clock.now.addingTimeInterval(3600)
        )
        clock.advance(by: 30 * 60)
        let transport = ScriptedTransport(responses: [.success(profileResponse)])
        let refresher = RefresherSpy(result: .success("unexpected"))
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: nil, avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { email in try await refresher.refresh(email: email) }
        )

        _ = try await service.fetchProfile()

        #expect(await refresher.callCount == 0)
        #expect(await transport.recordedRequests.first?.headers["Authorization"] == "Bearer valid-access")
    }

    /// A transient refresh failure must not fail a request whose token may
    /// still be accepted; the 401 path stays the backstop.
    @Test func failedProactiveRefreshStillTriesTheCurrentToken() async throws {
        let clock = GmailTokenTestClock()
        let store = makeTokenStore("proactive-refresh-fails", clock: clock)
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "expiring-access", refreshToken: "refresh-1"),
            email: "person@example.com",
            accessTokenExpiresAt: clock.now.addingTimeInterval(30)
        )
        let transport = ScriptedTransport(responses: [.success(profileResponse)])
        let refresher = RefresherSpy(result: .failure(RefresherProbeError()))
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: nil, avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { email in try await refresher.refresh(email: email) }
        )

        _ = try await service.fetchProfile()

        #expect(await refresher.callCount == 1)
        #expect(await transport.recordedRequests.first?.headers["Authorization"] == "Bearer expiring-access")
    }

    @Test func authFailedRetriesOnceWithRefreshedTokenAndSucceeds() async throws {
        let store = makeTokenStore("retry-refresh")
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "stale-access", refreshToken: "refresh-1"),
            email: "person@example.com"
        )

        let unauthorized = GmailHTTPResponse(
            statusCode: 401,
            headers: ["WWW-Authenticate": "Bearer realm=\"gmail\", error=\"invalid_token\""],
            body: Data(#"{"error":{"code":401,"message":"Invalid Credentials"}}"#.utf8)
        )
        let success = GmailHTTPResponse(
            statusCode: 200,
            headers: [:],
            body: Data(#"{"emailAddress":"person@example.com","historyId":"1"}"#.utf8)
        )
        let transport = ScriptedTransport(responses: [.success(unauthorized), .success(success)])
        let refresher = RefresherSpy(result: .success("fresh-access"))

        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { email in try await refresher.refresh(email: email) }
        )

        let profile = try await service.fetchProfile()

        #expect(profile.emailAddress == "person@example.com")
        #expect(await refresher.callCount == 1)
        #expect(await refresher.capturedEmails == ["person@example.com"])
        let requests = await transport.recordedRequests
        #expect(requests.count == 2)
        #expect(requests[0].headers["Authorization"] == "Bearer stale-access")
        #expect(requests[1].headers["Authorization"] == "Bearer fresh-access")
    }

    @Test func authFailedSurfacesOriginalErrorWhenRefresherThrowsWithoutRetrying() async throws {
        let store = makeTokenStore("retry-refresh-fails")
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "stale-access", refreshToken: "refresh-1"),
            email: "person@example.com"
        )

        let unauthorized = GmailHTTPResponse(
            statusCode: 401,
            headers: ["WWW-Authenticate": "Bearer realm=\"gmail\", error=\"invalid_token\""],
            body: Data(#"{"error":{"code":401,"message":"Invalid Credentials"}}"#.utf8)
        )
        let transport = ScriptedTransport(responses: [.success(unauthorized)])
        let refresher = RefresherSpy(result: .failure(RefresherProbeError()))

        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { email in try await refresher.refresh(email: email) }
        )

        do {
            _ = try await service.fetchProfile()
            Issue.record("expected auth failure to surface")
        } catch let error as GmailServiceError {
            #expect(error == .requestFailed(GmailRequestFailure(
                outcome: .authFailed,
                statusCode: 401,
                summary: GmailRequestClassifier.sanitizedSummary(for: unauthorized)
            )))
        }

        #expect(await refresher.callCount == 1)
        let requests = await transport.recordedRequests
        #expect(requests.count == 1)
    }

    @Test(arguments: ["invalid_grant", "unauthorized_client"])
    func permanentRefreshRejectionRequiresReauthenticationWithoutRetrying(code: String) async throws {
        let store = makeTokenStore("reauth-\(code)")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(
            OAuthTokenPair(accessToken: "stale-access", refreshToken: "refresh-1"),
            email: email
        )
        let unauthorized = GmailHTTPResponse(
            statusCode: 401,
            headers: ["WWW-Authenticate": "Bearer realm=\"gmail\", error=\"invalid_token\""],
            body: Data(#"{"error":{"code":401,"message":"Invalid Credentials"}}"#.utf8)
        )
        let transport = ScriptedTransport(responses: [.success(unauthorized)])
        let refresher = RefresherSpy(result: .failure(NativeOAuthClientError.reauthenticationRequired))
        let service = GmailService(
            account: Account(id: "acc-1", email: email, displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { address in try await refresher.refresh(email: address) }
        )

        do {
            _ = try await service.fetchProfile()
            Issue.record("\(code) should require account reauthentication")
        } catch let error as GmailServiceError {
            #expect(error == .reauthRequired(email))
            #expect(error.engineStatus == .loginFailed)
            #expect(!error.localizedDescription.contains(email))
            #expect(!String(describing: error).contains(email))
        }

        #expect(await refresher.callCount == 1)
        #expect(await refresher.capturedEmails == [email])
        #expect(await transport.recordedRequests.count == 1)
        #expect(try store.tokens(email: email) == OAuthTokenPair(accessToken: "stale-access", refreshToken: "refresh-1"))
    }

    @Test func cancelledRefreshRethrowsCancellationWithoutRetrying() async throws {
        let store = makeTokenStore("refresh-cancelled")
        let email = "person@example.com"
        defer { store.clear(email: email) }
        try store.store(
            OAuthTokenPair(accessToken: "stale-access", refreshToken: "refresh-1"),
            email: email
        )
        let unauthorized = GmailHTTPResponse(
            statusCode: 401,
            headers: ["WWW-Authenticate": "Bearer realm=\"gmail\", error=\"invalid_token\""],
            body: Data(#"{"error":{"code":401,"message":"Invalid Credentials"}}"#.utf8)
        )
        let transport = ScriptedTransport(responses: [.success(unauthorized)])
        let refresher = RefresherSpy(result: .failure(CancellationError()))
        let service = GmailService(
            account: Account(id: "acc-1", email: email, displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport,
            tokenRefresher: { address in try await refresher.refresh(email: address) }
        )

        await #expect(throws: CancellationError.self) {
            _ = try await service.fetchProfile()
        }

        #expect(await refresher.callCount == 1)
        #expect(await transport.recordedRequests.count == 1)
    }

    @Test func transportCancellationRethrowsCancellationUnwrapped() async throws {
        let store = makeTokenStore("transport-cancel")
        try store.store(
            OAuthTokenPair(accessToken: "access-secret", refreshToken: "refresh-secret"),
            email: "person@example.com"
        )
        let transport = ScriptedTransport(responses: [.failure(CancellationError())])
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport
        )

        await #expect(throws: CancellationError.self) {
            _ = try await service.fetchProfile()
        }
    }

    @Test(arguments: ["threads", "history"])
    func negativeMaxResultsFailsBeforeNetwork(route: String) async throws {
        let transport = CountingTransport(
            response: GmailHTTPResponse(statusCode: 200, headers: [:], body: Data("{}".utf8))
        )
        let store = makeTokenStore("negative-\(route)")
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "access-secret", refreshToken: "refresh-secret"),
            email: "person@example.com"
        )
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport
        )

        if route == "threads" {
            await #expect(throws: GmailServiceError.invalidMaxResults(-1)) {
                _ = try await service.listThreads(maxResults: -1)
            }
        } else {
            await #expect(throws: GmailServiceError.invalidMaxResults(-1)) {
                _ = try await service.listHistory(startHistoryID: 1, maxResults: -1)
            }
        }
        #expect(await transport.sendCount == 0)
    }

    @Test func emptyAccountFailsBeforeNetwork() async throws {
        let transport = CountingTransport(
            response: GmailHTTPResponse(statusCode: 200, headers: [:], body: Data("{}".utf8))
        )
        let service = GmailService(
            account: Account(id: "acc-1", email: "", displayName: "Person", avatarColor: "#505058"),
            tokenStore: makeTokenStore("empty-account"),
            transport: transport
        )

        await #expect(throws: GmailServiceError.missingAccount) {
            _ = try await service.fetchProfile()
        }
        #expect(await transport.sendCount == 0)
    }

    @Test func missingTokenFailsBeforeNetwork() async throws {
        let transport = CountingTransport(
            response: GmailHTTPResponse(statusCode: 200, headers: [:], body: Data("{}".utf8))
        )
        let store = makeTokenStore("missing-token")
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: transport
        )

        await #expect(throws: GmailServiceError.missingTokens("person@example.com")) {
            _ = try await service.fetchProfile()
        }
        #expect(await transport.sendCount == 0)
    }

    @Test func keychainReadFailureStaysDistinctAndFailsBeforeNetwork() async throws {
        let transport = CountingTransport(
            response: GmailHTTPResponse(statusCode: 200, headers: [:], body: Data("{}".utf8))
        )
        let tokenFixture = makeTokenStoreFixture("invalid-keychain")
        defer { tokenFixture.store.clear(email: "person@example.com") }
        try storeRawSecret(
            Data([0xFF]),
            service: tokenFixture.accessService,
            account: "person@example.com"
        )
        try storeRawSecret(
            Data("refresh-secret".utf8),
            service: tokenFixture.refreshService,
            account: "person@example.com"
        )
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: tokenFixture.store,
            transport: transport
        )

        await #expect(throws: GmailServiceError.tokenLookupFailed(errSecSuccess)) {
            _ = try await service.fetchProfile()
        }
        #expect(await transport.sendCount == 0)
    }

    @Test func transportThrownErrorIsWrappedAndRedacted() async throws {
        let store = makeTokenStore("transport-redaction")
        defer { store.clear(email: "person@example.com") }
        try store.store(
            OAuthTokenPair(accessToken: "access-secret", refreshToken: "refresh-secret"),
            email: "person@example.com"
        )
        let bearerToken = "Bearer top-secret-token"
        let service = GmailService(
            account: Account(id: "acc-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058"),
            tokenStore: store,
            transport: ThrowingTransport(error: TransportProbeError(message: "request failed \(bearerToken) body={\"raw\":\"token-body\"}"))
        )

        do {
            _ = try await service.fetchProfile()
            Issue.record("expected wrapped transport failure")
        } catch let error as GmailServiceError {
            let description = error.localizedDescription
            #expect(description.contains("top-secret-token") == false)
            #expect(description.contains("token-body") == false)
            #expect(String(describing: error).contains("top-secret-token") == false)
            #expect(String(describing: error).contains("token-body") == false)
        }
    }
}

private struct GmailServiceHarness {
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

/// Deliberately blocks the calling (main) thread; synchronous so the
/// semaphore wait is not performed from an async context.
private func blockCurrentThread(until semaphore: DispatchSemaphore, seconds: Double) -> Bool {
    semaphore.wait(timeout: .now() + seconds) == .success
}

private func metadataMessage(headers: [(String, String)]) throws -> GmailRawMessage {
    let headerJSON = headers.map { ["name": $0.0, "value": $0.1] }
    let json: [String: Any] = [
        "id": "msg-1",
        "threadId": "thread-1",
        "internalDate": "1718103600000",
        "payload": ["mimeType": "multipart/alternative", "headers": headerJSON],
    ]
    return try JSONDecoder().decode(
        GmailRawMessage.self,
        from: JSONSerialization.data(withJSONObject: json)
    )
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

private actor CountingTransport: GmailHTTPTransport {
    let response: GmailHTTPResponse
    private(set) var sendCount = 0

    init(response: GmailHTTPResponse) {
        self.response = response
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        sendCount += 1
        return response
    }
}

private actor ScriptedTransport: GmailHTTPTransport {
    private var responses: [Result<GmailHTTPResponse, any Error>]
    private(set) var recordedRequests: [GmailHTTPRequest] = []

    init(responses: [Result<GmailHTTPResponse, any Error>]) {
        self.responses = responses
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        recordedRequests.append(request)
        guard !responses.isEmpty else {
            throw GmailHTTPTransportError.invalidResponse
        }
        return try responses.removeFirst().get()
    }
}

private actor RefresherSpy {
    private let result: Result<String, any Error>
    private(set) var callCount = 0
    private(set) var capturedEmails: [String] = []

    init(result: Result<String, any Error>) {
        self.result = result
    }

    func refresh(email: String) async throws -> String {
        callCount += 1
        capturedEmails.append(email)
        return try result.get()
    }
}

private struct RefresherProbeError: Error {}

private actor ThrowingTransport: GmailHTTPTransport {
    let error: any Error

    init(error: any Error) {
        self.error = error
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        throw error
    }
}

private struct TransportProbeError: Error {
    let message: String
}

extension TransportProbeError: LocalizedError {
    var errorDescription: String? { message }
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

private let profileResponse = GmailHTTPResponse(
    statusCode: 200,
    headers: [:],
    body: Data(#"{"emailAddress":"person@example.com","historyId":"1"}"#.utf8)
)

private final class GmailTokenTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date()
    var now: Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current += interval } }
}

private func makeTokenStore(_ tag: String, clock: GmailTokenTestClock) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-gmail-service-access-\(tag)-\(run)",
        refreshService: "zenmail-gmail-service-refresh-\(tag)-\(run)",
        idService: "zenmail-gmail-service-id-\(tag)-\(run)",
        accessTokenCache: OAuthAccessTokenMemoryCache(now: { clock.now })
    )
}

private func makeTokenStore(_ tag: String) -> OAuthTokenStore {
    makeTokenStoreFixture(tag).store
}

private func makeTokenStoreFixture(_ tag: String) -> (store: OAuthTokenStore, accessService: String, refreshService: String) {
    let run = UUID().uuidString.prefix(8)
    let accessService = "zenmail-gmail-service-access-\(tag)-\(run)"
    let refreshService = "zenmail-gmail-service-refresh-\(tag)-\(run)"
    return (
        store: OAuthTokenStore(
            accessService: accessService,
            refreshService: refreshService
        ),
        accessService: accessService,
        refreshService: refreshService
    )
}

private func storeRawSecret(_ data: Data, service: String, account: String) throws {
    let normalized = account.lowercased()
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: normalized,
    ]
    SecItemDelete(query as CFDictionary)
    var add = query
    add[kSecValueData as String] = data
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else {
        throw OAuthTokenStoreError.keychain(status)
    }
}
