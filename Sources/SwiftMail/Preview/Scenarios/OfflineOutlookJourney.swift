// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import Foundation

enum OfflineOutlookJourney {
    typealias Failure = OffscreenGoldens.Failure

    static func run(folder: URL) async throws {
        let service = OutlookFixture()
        let account = Account(id: "ms:studio", email: "hello@outlook.example", displayName: "Alex", avatarColor: "#12AAFF")
        let graph = MicrosoftGraph(account: account, transport: service) { _ in "synthetic" }
        let url = folder.appendingPathComponent("outlook-\(UUID().uuidString).sqlite")
        let db = try MailPersistenceController(storeURL: url)
        try db.upsertAccount(account, makeActive: true)
        try await mixedAccounts(graph, service: service, db: db, folder: folder)
        let first = try db.threadProjection(accountID: account.id, mailbox: .inbox)
        guard first.map(\.id) == ["chat"], try db.threadRequiresContentHydration(accountID: account.id, threadID: "chat")
        else { throw Failure("Outlook folder baseline failed") }
        let worker = NativeMailSyncEngine(persistence: db, serviceFactory: { _ in graph })
        try await worker.hydrateThread(id: "chat", account: account)
        let reader = try db.messageProjection(accountID: account.id, threadID: "chat")
        guard reader.count == 1, try db.threadHasCompleteLocalContent(accountID: account.id, threadID: "chat"),
              try db.searchThreadProjection(accountID: account.id, query: "Outlook", limit: 20).count == 1
        else { throw Failure("Outlook reader or local search failed") }
        let queue = NativeActionQueue(persistence: db, serviceFactory: { _ in graph })
        try await queue.enqueueAndRun(kind: .archive, targetID: "chat", dedupeKey: "archive-chat",
                                     payload: .init(threadID: "chat", messageIDs: ["letter"], until: nil),
                                     account: account)
        let reopened = try MailPersistenceController(storeURL: url)
        _ = try await GraphMailJob(graph: graph, db: reopened, emit: { _ in }).run()
        guard await service.archived, try reopened.threadProjection(accountID: account.id, mailbox: .inbox).isEmpty,
              try reopened.threadExists(accountID: account.id, threadID: "chat") else {
            throw Failure("Moving a message erased the conversation")
        }
        let send = NativeSendService(persistence: reopened, gmailServiceFactory: { _ in graph },
            attachmentStagingStore: OutgoingAttachmentStagingStore(rootURL: folder))
        let outgoing = OutgoingEmail(to: ["person@example.test"], subject: "Synthetic reply", bodyHTML: "<p>Hello</p>")
        let result = try await send.send(outgoing, account: account)
        guard result.gmailMessageID == "outgoing", await service.sent == 1 else {
            throw Failure("Expected one accepted and verified Outlook dispatch")
        }
        print("Outlook E2E matched folder sync, cached search, HTML hydration, archive, relaunch and MIME send.")
    }
    private static func mixedAccounts(_ graph: MicrosoftGraph, service: OutlookFixture,
                                      db: MailPersistenceController, folder: URL) async throws {
        let google = OfflineCalendarJourney.accounts[0]
        try db.upsertAccount(google, makeActive: false)
        try db.markAccountSynced(accountID: google.id, historyID: "10", needsFullSync: false)
        let gmail = SampleTransport(folder: folder, interrupt: false)
        let worker = NativeMailSyncEngine(persistence: db, serviceFactory: { _ in gmail })
        let pass = GraphMailJob(graph: graph, db: db, emit: { _ in })
        let scheduler = NativeSyncScheduler()
        await scheduler.start(accountsProvider: { [graph.account, google] }) { item in
            if item.isMicrosoft {
                _ = try await pass.run()
            } else {
                try await worker.sync(account: item)
                await service.googleFinished()
            }
        }
        await scheduler.stop()
        guard await service.overlap, try db.messageIDsForThread(accountID: google.id, threadID: "f000").count == 2,
              try db.threadExists(accountID: google.id, threadID: "chat") == false,
              try db.threadExists(accountID: graph.account.id, threadID: "f000") == false else {
            throw Failure("A stalled Graph request blocked Gmail or crossed account boundaries")
        }
    }

}

private actor OutlookFixture: GmailHTTPTransport {
    typealias Object = MicrosoftGraph.Object
    private(set) var archived = false
    private(set) var sent = 0
    private var gmailReady = false
    private(set) var overlap = false

    func googleFinished() { gmailReady = true }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        guard request.url.host == "graph.microsoft.com", request.headers["Authorization"] == "Bearer synthetic" else {
            throw ScheduleError.invalid
        }
        let path = request.url.path
        if path == "/v1.0/$batch" { return try batch(request) }
        if path.contains("/mailFolders/"), path.hasSuffix("/messages/delta") {
            if path.contains("/inbox/"), !overlap {
                for _ in 0..<200 where !gmailReady { try await Task.sleep(for: .milliseconds(10)) }
                overlap = gmailReady
            }
            let next = "https://graph.microsoft.com" + path + "?state=1"
            var values = [Object]()
            if path.contains("/inbox/") {
                if request.url.query == "state=1" {
                    values = [["id": "letter", "@removed": ["reason": "deleted"]]]
                } else {
                    values = [["id": "letter", "conversationId": "chat", "isRead": false]]
                }
            }
            return try json(["value": values, "@odata.deltaLink": next])
        }
        switch (request.method, path) {
        case ("GET", "/v1.0/me/messages"):
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
            let filter = query?.first { $0.name == "$filter" }?.value
            return try json(["value": [message(outgoing: filter == "conversationId eq 'reply'")]])
        case ("GET", "/v1.0/me/messages/letter"):
            return try json(message())
        case ("POST", "/v1.0/me/messages/letter/move"):
            guard let body = request.body, let query = try JSONSerialization.jsonObject(with: body) as? Object,
                  query["destinationId"] as? String == "archive" else { throw ScheduleError.invalid }
            archived = true
            return try json(message())
        case ("POST", "/v1.0/me/messages"):
            guard let data = request.body, let bytes = Data(base64Encoded: data),
                  String(decoding: bytes, as: UTF8.self).contains("person@example.test") else {
                throw ScheduleError.invalid
            }
            return try json(["id": "outgoing", "isDraft": true])
        case ("POST", "/v1.0/me/messages/outgoing/send"):
            sent += 1
            return .init(statusCode: 202, headers: [:], body: Data())
        case ("GET", "/v1.0/me/messages/outgoing"):
            return try json(message(outgoing: true))
        default: throw OffscreenGoldens.Failure("Unexpected Outlook route")
        }
    }

    private func batch(_ request: GmailHTTPRequest) throws -> GmailHTTPResponse {
        guard let body = request.body, let data = try JSONSerialization.jsonObject(with: body) as? Object,
              let calls = data["requests"] as? [Object], !calls.isEmpty else { throw ScheduleError.invalid }
        var responses = [Object]()
        for call in calls.reversed() {
            guard let url = call["url"] as? String, let id = call["id"] as? String else { throw ScheduleError.invalid }
            let folder = URL(string: url)!.lastPathComponent
            let payload: Object = url.contains("/mailFolders/") ? ["id": folder] : ["value": [message()]]
            responses.append(["id": id, "status": 200, "body": payload])
        }
        return try json(["responses": responses])
    }

    private func message(outgoing: Bool = false) -> Object {
        ["id": outgoing ? "outgoing" : "letter", "conversationId": outgoing ? "reply" : "chat",
         "parentFolderId": outgoing ? "sentitems" : (archived ? "archive" : "inbox"),
         "isRead": outgoing, "isDraft": false, "subject": "Outlook synthetic message",
         "bodyPreview": "Hello", "body": ["contentType": "html", "content": "<p>Hello</p>"],
         "receivedDateTime": "2025-01-15T12:00:00Z", "internetMessageId": "<sample@example.test>",
         "from": ["emailAddress": ["address": "person@example.test"]]]
    }

    private func json(_ object: Object) throws -> GmailHTTPResponse {
        .init(statusCode: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: object))
    }
}
#endif
