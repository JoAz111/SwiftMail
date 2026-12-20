// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import Foundation

/// Real Gmail requests and a disk-backed outbox. Only the remote mailbox is synthetic.
enum OfflineActionJourney {
    typealias Failure = OffscreenGoldens.Failure

    static func run(folder: URL) async throws {
        let account = OfflineCalendarJourney.accounts[0]
        let remote = MailboxFixture()
        let cache = OAuthAccessTokenMemoryCache()
        cache.store("synthetic", email: account.email.lowercased())
        let gmail = GmailService(account: account, tokenStore: .init(accessTokenCache: cache), transport: remote)
        let url = folder.appendingPathComponent("offline-actions.sqlite")
        try await archiveOffline(url, account, gmail, remote)

        let db = try MailPersistenceController(storeURL: url)
        let now = Date()
        for (elapsed, expected) in [(0, 1), (5, 1), (90, 2), (120, 3)] {
            let queue = NativeActionQueue(persistence: db, serviceFactory: { _ in gmail },
                                          now: { now.addingTimeInterval(Double(elapsed)) })
            try await queue.drainReadyActionsOrThrow(account: account)
            guard await remote.writes == expected,
                  try db.activeActionCount(accountID: account.id) == (expected == 3 ? 0 : 1) else {
                throw Failure("Archive ignored throttling or lost a write after a dropped reply")
            }
        }

        let sync = NativeMailSyncEngine(persistence: db, serviceFactory: { _ in gmail })
        do {
            try await sync.sync(account: account)
            throw Failure("Expected interrupted label history")
        } catch GmailServiceError.transportFailed {}
        let labels = try db.threadLabels(accountID: account.id, threadID: "abc") ?? []
        guard labels.contains("STARRED"), !labels.contains("INBOX"),
              try db.accountSyncState(accountID: account.id).historyID == "12" else {
            throw Failure("An older history page undid the archive or lost a remote star")
        }
        try await sync.sync(account: account)
        try await sync.sync(account: account)
        let final = try db.threadLabels(accountID: account.id, threadID: "abc") ?? []
        guard final.contains("INBOX"), final.contains("STARRED"),
              try db.accountSyncState(accountID: account.id).historyID == "15",
              await remote.fullReads == 1, await remote.bodyReads == 1 else {
            throw Failure("The later remote move failed to supersede the local archive")
        }
        print("Gmail E2E matched one new body in 97 messages, offline archive, 403, lost reply, remote star and move.")
    }

    private static func archiveOffline(_ url: URL, _ account: Account, _ gmail: GmailService,
                                       _ remote: MailboxFixture) async throws {
        let db = try MailPersistenceController(storeURL: url)
        try db.upsertAccount(account, makeActive: true)
        try db.markAccountSynced(accountID: account.id, historyID: "10", needsFullSync: false)
        let worker = NativeMailSyncEngine(persistence: db, serviceFactory: { _ in gmail })
        try await worker.sync(account: account)
        try await worker.sync(account: account)
        let ids = try db.messageIDsForThread(accountID: account.id, threadID: "abc")
        guard ids.count == 97, try db.threadHasCompleteLocalContent(accountID: account.id, threadID: "abc"),
              await remote.fullReads == 1, await remote.bodyReads == 1 else {
            throw Failure("Gmail downloaded old bodies again or lost content")
        }
        let payload = NativeUserActionPayload(threadID: "abc", messageIDs: ids, until: nil)
        _ = try db.stageMailboxIntent(accountID: account.id, kind: .archive, dedupeKey: "archive-abc",
                                      payload: payload, operationRequestID: UUID())
        let queue = NativeActionQueue(persistence: db, serviceFactory: { _ in gmail }, isNetworkOnline: { false })
        try await queue.drainReadyActionsOrThrow(account: account)
        guard await remote.writes == 0, try db.activeActionCount(accountID: account.id) == 1,
              try db.threadProjection(accountID: account.id, mailbox: .inbox).isEmpty else {
            throw Failure("Offline archive was not staged locally")
        }
    }
}

private actor MailboxFixture: GmailHTTPTransport {
    typealias Object = [String: Any]
    private(set) var writes = 0
    private(set) var fullReads = 0
    private(set) var bodyReads = 0
    private var revision = 10
    private var interrupt = true

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        let url = request.url
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        switch url.lastPathComponent {
        case "history":
            return try history(value("startHistoryId"), next: value("pageToken") != nil)
        case "abc":
            let full = value("format") == "full"
            if full { fullReads += 1 }
            let messages = (1...(revision == 11 ? 96 : 97)).map { message($0, full: full) }
            return try reply(["id": "abc", "historyId": String(revision), "messages": messages])
        case "97":
            bodyReads += 1
            return try reply(message(97, full: true))
        case "batchModify":
            guard let data = request.body, let body = try JSONSerialization.jsonObject(with: data) as? Object,
                  (body["ids"] as? [String])?.count == 97, body["removeLabelIds"] as? [String] == ["INBOX"],
                  body["addLabelIds"] as? [String] == [] else { throw ScheduleError.invalid }
            writes += 1
            if writes == 1 {
                return try reply(["error": ["errors": [["reason": "rateLimitExceeded"]]]], status: 403)
            }
            revision = 14
            if writes == 2 { throw URLError(.networkConnectionLost) }
            return try reply([:])
        default:
            throw ScheduleError.invalid
        }
    }

    private func history(_ cursor: String?, next: Bool) throws -> GmailHTTPResponse {
        func record(_ id: Int, _ key: String, _ messageID: String, _ labels: [String]) -> Object {
            let reference = ["id": messageID, "threadId": "abc"]
            return ["id": String(id), key: [["message": reference, "labelIds": labels]]]
        }
        switch cursor {
        case "10", "11":
            revision += 1
            let added = record(revision, "messagesAdded", revision == 11 ? "1" : "97", ["INBOX"])
            return try reply(["historyId": String(revision), "history": [added]])
        case "12" where !next:
            return try reply(["historyId": "14", "nextPageToken": "last",
                              "history": [record(13, "labelsAdded", "1", ["STARRED"])]])
        case "12":
            if interrupt { interrupt = false; throw URLError(.timedOut) }
            let removed = (1...97).map { record(14, "labelsRemoved", String($0), ["INBOX"]) }
            return try reply(["historyId": "14", "history": removed])
        case "14":
            return try reply(["historyId": "15", "history": [record(15, "labelsAdded", "1", ["INBOX"])]])
        default:
            throw ScheduleError.invalid
        }
    }

    private func message(_ index: Int, full: Bool) -> Object {
        var payload: Object = ["mimeType": "text/plain", "headers": [["name": "Subject", "value": "Project"]]]
        if full { payload["body"] = ["data": "aGVsbG8", "size": 5] }
        let labels = revision < 14 ? ["INBOX"] : (index == 1 ? ["STARRED"] : [])
        return ["id": String(index), "threadId": "abc", "labelIds": labels, "payload": payload,
                "internalDate": String(1_735_732_800_000 + index)]
    }

    private func reply(_ body: Object, status: Int = 200) throws -> GmailHTTPResponse {
        .init(statusCode: status, headers: status == 403 ? ["Retry-After": "60"] : [:],
              body: try JSONSerialization.data(withJSONObject: body))
    }
}
#endif
