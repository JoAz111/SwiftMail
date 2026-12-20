// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import Foundation
import Synchronization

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
        let payload = NativeUserActionPayload(threadID: "chat", messageIDs: ["letter"], until: nil)
        _ = try db.stageMailboxIntent(accountID: account.id, kind: .archive, dedupeKey: "archive-chat",
                                      payload: payload, operationRequestID: UUID())
        let queue = NativeActionQueue(persistence: db, serviceFactory: { _ in graph })
        try await queue.drainReadyActionsOrThrow(account: account)
        guard try db.activeActionCount(accountID: account.id) == 1 else { throw Failure("Lost a move after timeout") }
        let reopened = try MailPersistenceController(storeURL: url)
        let retry = NativeActionQueue(persistence: reopened, serviceFactory: { _ in graph },
                                      now: { Date().addingTimeInterval(60) })
        try await retry.drainReadyActionsOrThrow(account: account)
        _ = try await GraphMailJob(graph: graph, db: reopened, emit: { _ in }).run()
        guard await service.moves == 1, try reopened.activeActionCount(accountID: account.id) == 0,
              try reopened.threadProjection(accountID: account.id, mailbox: .inbox).isEmpty,
              try reopened.threadLabels(accountID: account.id, threadID: "chat")?.contains("STARRED") == true else {
            throw Failure("A retried move duplicated, deleted the conversation or lost its remote flag")
        }
        try await recover(graph, store: reopened, url: url)
        let send = NativeSendService(persistence: reopened, gmailServiceFactory: { _ in graph },
            attachmentStagingStore: OutgoingAttachmentStagingStore(rootURL: folder))
        let outgoing = OutgoingEmail(to: ["person@example.test"], subject: "Synthetic reply", bodyHTML: "<p>Hello</p>")
        let result = try await send.send(outgoing, account: account)
        guard result.gmailMessageID == "outgoing", await service.sent == 1 else {
            throw Failure("Expected one accepted and verified Outlook dispatch")
        }
        print("Outlook E2E matched folder sync, cached search, HTML hydration, archive, relaunch and MIME send.")
    }

    private static func recover(_ graph: MicrosoftGraph, store: MailPersistenceController, url: URL) async throws {
        let id = graph.account.id
        let updates = Mutex<[Int]>([])
        let pass = GraphMailJob(graph: graph, db: store) { event in
            if event.kind == .emailUpdated { updates.withLock { $0.append(event.changedThreadIDs.count) } }
        }
        try await pass.run()
        guard updates.withLock({ $0 == [22] }), try await pass.run() else {
            throw Failure("Expected a single update for the page and a resumable Outlook reset")
        }
        do {
            try await pass.run()
            throw Failure("Expected an interrupted Outlook reset")
        } catch ProviderSyncError.throttled {}
        let db = try MailPersistenceController(storeURL: url)
        guard try db.threadProjection(accountID: id, mailbox: .inbox).count == 22 else {
            throw Failure("An incomplete baseline erased cached mail")
        }
        let resumed = GraphMailJob(graph: graph, db: db, emit: { _ in })
        guard try await resumed.run(), try await !resumed.run(),
              try db.threadExists(accountID: id, threadID: "old0"),
              try db.threadProjection(accountID: id, mailbox: .inbox).map(\.id) == ["fresh"] else {
            throw Failure("Outlook reset lost a move, retained ghosts or stalled new mail")
        }
        let restarted = try MailPersistenceController(storeURL: url)
        let notices = Mutex<[String]>([])
        let replay = NativeMailSyncEngine(persistence: restarted, serviceFactory: { _ in graph }) { event in
            if event.kind == .newMail, let thread = event.threadID { notices.withLock { $0.append(thread) } }
        }
        try await replay.replayPendingNotices(accountID: id)
        guard notices.withLock({ $0 == ["fresh"] }) else { throw Failure("Lost or duplicated an Outlook alert") }
        print("Outlook E2E recovered an expired delta across restart, repaired 22 conversations and replayed one alert.")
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
            } else if await service.firstGooglePass() {
                // A second pass must run before the stalled Outlook request returns.
                await scheduler.enqueue(item.id)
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
    private(set) var moves = 0
    private var expired = false
    private var interrupted = false
    private var googleStarted = false
    private(set) var sent = 0
    private var gmailReady = false
    private(set) var overlap = false

    func firstGooglePass() -> Bool {
        defer { googleStarted = true }
        return !googleStarted
    }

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
            return try delta(request.url)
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
            moves += 1
            throw URLError(.networkConnectionLost)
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

    private func delta(_ url: URL) throws -> GmailHTTPResponse {
        let link = "https://graph.microsoft.com" + url.path + "?state="
        func page(_ values: [Object], _ state: String) throws -> GmailHTTPResponse {
            try json(["value": values, "@odata.deltaLink": link + state])
        }
        guard url.path.contains("/inbox/") else { return try page([], "1") }
        switch url.query {
        case "state=1":
            return try page([["id": "letter", "@removed": ["reason": "deleted"]]], "2")
        case "state=2":
            return try page((0..<22).map { ["id": "old\($0)", "conversationId": "old\($0)", "isRead": true] }, "3")
        case "state=3":
            expired = true
            return try json(["error": ["code": "SyncStateNotFound"]], status: 400)
        case "state=4" where !interrupted:
            interrupted = true
            return try json([:], status: 503)
        case "state=4":
            return try page([], "5")
        case "state=5":
            return try page([["id": "fresh", "conversationId": "fresh", "isRead": false]], "6")
        case "state=6":
            return try page([], "6")
        default:
            if expired { return try json(["value": [], "@odata.nextLink": link + "4"]) }
            return try page([["id": "letter", "conversationId": "chat", "isRead": false]], "1")
        }
    }

    private func conversation(_ url: String) throws -> [Object] {
        let items = URLComponents(string: url)?.queryItems
        guard let filter = items?.first(where: { $0.name == "$filter" })?.value,
              let thread = filter.split(separator: "'").dropFirst().first.map(String.init) else {
            throw ScheduleError.invalid
        }
        if thread == "chat" { return [message()] }
        if expired && thread.hasPrefix("old") && thread != "old0" { return [] }
        var row = message()
        row["id"] = thread
        row["conversationId"] = thread
        row["parentFolderId"] = expired && thread == "old0" ? "archive" : "inbox"
        row["isRead"] = thread != "fresh"
        return [row]
    }

    private func batch(_ request: GmailHTTPRequest) throws -> GmailHTTPResponse {
        guard let body = request.body, let data = try JSONSerialization.jsonObject(with: body) as? Object,
              let calls = data["requests"] as? [Object], !calls.isEmpty else { throw ScheduleError.invalid }
        var responses = [Object]()
        for call in calls.reversed() {
            guard let url = call["url"] as? String, let id = call["id"] as? String else { throw ScheduleError.invalid }
            let folder = URL(string: url)!.lastPathComponent
            let payload: Object = url.contains("/mailFolders/") ? ["id": folder] : ["value": try conversation(url)]
            responses.append(["id": id, "status": 200, "body": payload])
        }
        return try json(["responses": responses])
    }

    private func message(outgoing: Bool = false) -> Object {
        ["id": outgoing ? "outgoing" : "letter", "conversationId": outgoing ? "reply" : "chat",
         "parentFolderId": outgoing ? "sentitems" : (moves > 0 ? "archive" : "inbox"),
         "flag": ["flagStatus": moves > 0 ? "flagged" : "notFlagged"],
         "isRead": outgoing, "isDraft": false, "subject": "Outlook synthetic message",
         "bodyPreview": "Hello", "body": ["contentType": "html", "content": "<p>Hello</p>"],
         "receivedDateTime": "2025-01-15T12:00:00Z", "internetMessageId": "<sample@example.test>",
         "from": ["emailAddress": ["address": "person@example.test"]]]
    }

    private func json(_ object: Object, status: Int = 200) throws -> GmailHTTPResponse {
        .init(statusCode: status, headers: [:], body: try JSONSerialization.data(withJSONObject: object))
    }
}
#endif
