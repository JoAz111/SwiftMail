// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Engine Parity Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeEngineParityTests {
    @Test func seededNativeProfileExercisesCoreSurfacesWithoutBridge() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(id: "acct-1", email: "owner@example.com", displayName: "Owner", avatarColor: "#505058")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(paritySnapshot(threadID: "thread-inbox", messageID: "msg-inbox", sender: "Ada", email: "ada@example.com", subject: "Roadmap"))
        try persistence.upsertSyncedThread(paritySnapshot(threadID: "thread-pitch", messageID: "msg-pitch", sender: "Noise", email: "noise@example.com", subject: "Pitch"))
        let queue = ParityActionQueue()
        let service = ParityGmailService()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            actionQueue: queue
        )

        #expect(try await engine.accounts() == [account])
        #expect(try await engine.threads(in: .inbox).map(\.id).sorted() == ["thread-inbox", "thread-pitch"])
        #expect(try await engine.searchThreads(query: "road", pageToken: nil).threads.map(\.id) == ["thread-inbox"])

        try await engine.archive(threadID: "thread-inbox")
        #expect(try await engine.threads(in: .inbox).map(\.id).contains("thread-inbox") == false)
        #expect(await queue.kinds == [.archive])

        let draft = try await engine.saveDraft(DraftSaveRequest(
            draftID: "draft-local-1",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["friend@example.com"],
            cc: [],
            bcc: [],
            subject: "Draft",
            bodyHTML: "<p>Hello</p>"
        ))
        #expect(draft.subject == "Draft")

        let sent = try await engine.send(OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Roadmap",
            bodyHTML: "<p>Reply</p>",
            threadID: "thread-inbox"
        ))
        #expect(sent.threadID == "thread-inbox")
        #expect(try await engine.messages(threadID: "thread-inbox").contains { $0.senderEmail == account.email })

        let html = EmailHTMLDocument.makeRendered(messages: try await engine.messages(threadID: "thread-inbox")).parentHTML
        #expect(html.contains("zen-msg"))
    }
}

private func paritySnapshot(
    threadID: String,
    messageID: String,
    sender: String,
    email: String,
    subject: String
) -> MailSyncThreadSnapshot {
    let timestamp = Date(timeIntervalSince1970: 1_718_114_400)
    return MailSyncThreadSnapshot(
        accountID: "acct-1",
        threadID: threadID,
        historyID: "100",
        subject: subject,
        snippet: "Preview",
        labels: ["INBOX"],
        categories: ["Priority"],
        unread: true,
        starred: false,
        archived: false,
        lastMessageAt: timestamp,
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: messageID,
                threadID: threadID,
                rfcMessageID: "<\(messageID)@example.test>",
                inReplyTo: nil,
                references: [],
                senderName: sender,
                senderEmail: email,
                recipients: [],
                date: timestamp,
                subject: subject,
                bodyPreview: "Preview",
                bodyHTML: "<p>Preview</p>",
                bodyText: "Preview",
                sanitizedHTML: "<p>Preview</p>",
                labels: ["INBOX"]
            ),
        ],
        attachments: []
    )
}

private actor ParityActionQueue: NativeMailboxActionQueue {
    private(set) var kinds: [NativeActionKind] = []

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws {
        _ = try await enqueueAndRun(
            kind: kind,
            targetID: targetID,
            dedupeKey: dedupeKey,
            payload: payload,
            account: account,
            requestID: UUID()
        )
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        kinds.append(kind)
        return NativeQueuedActionReceipt(
            actionID: requestID.uuidString,
            status: .completed,
            inserted: true,
            dedupeReason: .new
        )
    }
}

private final class ParityGmailService: NativeGmailSendService, NativeGmailDraftService, @unchecked Sendable {
    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { GTLRGmail_ListLabelsResponse() }
    func listRawThreadPage(labelIDs: [String], maxResults: Int?, pageToken: String?, query: String?, includeSpamTrash: Bool) async throws -> GmailRawThreadPage {
        if query != nil {
            return try decodeJSON(#"{"threads":[{"id":"thread-inbox"}]}"#)
        }
        return try decodeJSON(#"{"threads":[]}"#)
    }
    func fetchRawThread(id: String) async throws -> GmailRawThread {
        try paritySearchThread(id: id)
    }
    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeJSON(#"{"history":[]}"#)
    }
    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        try decodeJSON(#"{"id":"sent-1","threadId":"\#(threadID ?? "sent-thread")"}"#)
    }
    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        try decodeJSON(#"{"id":"draft-1","message":{"id":"draft-msg-1","threadId":"\#(threadID ?? "draft-thread")"}}"#)
    }
    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        try decodeJSON(#"{"id":"\#(id)","message":{"id":"draft-msg-1","threadId":"\#(threadID ?? "draft-thread")"}}"#)
    }
    func sendDraft(id: String) async throws -> GmailSentMessage {
        try decodeJSON(#"{"id":"sent-draft-1"}"#)
    }
}

private func decodeJSON<T: Decodable>(_ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func paritySearchThread(id: String) throws -> GmailRawThread {
    let html = Data("<p>Roadmap</p>".utf8)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let data = try JSONSerialization.data(withJSONObject: [
        "id": id,
        "historyId": "101",
        "messages": [[
            "id": "search-message",
            "threadId": id,
            "labelIds": ["INBOX"],
            "internalDate": "1718114400000",
            "payload": [
                "mimeType": "text/html",
                "headers": [
                    ["name": "Subject", "value": "Roadmap"],
                    ["name": "From", "value": "Owner <owner@example.com>"],
                    ["name": "To", "value": "friend@example.com"],
                    ["name": "Date", "value": "Tue, 11 Jun 2024 12:00:00 +0000"],
                    ["name": "Message-ID", "value": "<search-message@example.test>"],
                ],
                "body": ["data": html, "size": 14],
            ],
        ]],
    ])
    return try JSONDecoder().decode(GmailRawThread.self, from: data)
}
