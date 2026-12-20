// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import Foundation

enum OfflineSyncJourney {
    typealias Failure = OffscreenGoldens.Failure

    static func run(folder: URL) async throws {
        let url = folder.appendingPathComponent("calendar-\(UUID().uuidString).sqlite")
        let account = OfflineCalendarJourney.accounts[0]
        let db = try MailPersistenceController(storeURL: url)
        try db.upsertAccount(account, makeActive: true)
        let transport = DeltaFixture()
        let api = GoogleCalendarClient(accountID: account.id, transport: transport) { _ in "fake" }
        let now = Date(timeIntervalSince1970: 1_736_942_400)
        let window = ScheduleWindow.primary(at: now)
        let cache = CalendarStorage(db: db)
        let job = CalendarJob(storage: cache, remote: api, now: now)
        let ids = [account.id]
        let scheduler = NativeSyncScheduler()
        await scheduler.start(accountsProvider: { [account] }, calendar: { id, _, discover in
            try await job.run(account: id, visible: nil, discover: discover)
        }, sync: { _ in })
        for _ in 0..<200 {
            if await scheduler.calendarReports()[account.id] != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await scheduler.stop()
        let initial = try await cache.snapshot(ids, during: window)
        guard let source = initial.sources.first, initial.events.count == 1,
              initial.windows[source.id]?.first?.cursor == "one" else { throw Failure("Missing initial window") }
        do {
            _ = try await job.run(account: account.id, visible: nil, discover: false)
            throw Failure("Accepted partial calendar page")
        } catch URLError.networkConnectionLost {}
        let failed = try await cache.snapshot(ids, during: window)
        guard failed.events == initial.events, failed.windows == initial.windows else { throw Failure("Cursor skipped a page") }
        _ = try await job.run(account: account.id, visible: nil, discover: false)
        let deleted = try await cache.snapshot(ids, during: window)
        guard deleted.events.isEmpty, deleted.windows[source.id]?.first?.cursor == "two" else {
            throw Failure("Cancelled event survived delta")
        }
        _ = try await job.run(account: account.id, visible: nil, discover: false)
        guard try await cache.snapshot(ids, during: window).events.count == 1 else {
            throw Failure("Expired calendar token did not recover")
        }
        try await restart(cache, url, source, now, api, transport)
        print("Shared store E2E matched calendar paging, interrupted delta, tombstone, expired token and replay.")
    }

    private static func restart(_ cache: CalendarStorage, _ url: URL, _ source: ScheduleSource,
                                _ now: Date, _ api: GoogleCalendarClient, _ transport: DeltaFixture) async throws {
        let id = source.accountID
        let window = ScheduleWindow.primary(at: now)
        var draft = ScheduleDraft(source: source, start: now, end: now.addingTimeInterval(1800))
        draft.title = "Offline meeting"
        draft.guests = "guest@example.test"
        try await cache.enqueue(.save(draft))
        let reopened = CalendarStorage(db: try MailPersistenceController(storeURL: url))
        let pending = try await reopened.snapshot([id], during: window)
        let alerts = CalendarAlerts.planned(pending.events, account: id, now: window.start)
        guard alerts.count == 1 else { throw Failure("Duplicate or missing reminder") }
        guard try reopened.db.hasUnfinishedWork(accountID: id), pending.edits.count == 1,
              pending.events.contains(where: { $0.pending && $0.eventID == draft.id }) else {
            throw Failure("Lost the pending edit on restart")
        }
        let job = CalendarJob(storage: reopened, remote: api, now: now)
        do {
            _ = try await job.run(account: id, visible: nil, discover: false)
            throw Failure("Expected a lost reply to create")
        } catch URLError.timedOut {}
        _ = try await job.run(account: id, visible: nil, discover: false)
        let confirmed = try await reopened.snapshot([id], during: window)
        guard await transport.posts == 1, confirmed.edits.isEmpty,
              confirmed.events.contains(where: { !$0.pending && $0.eventID == draft.id }) else {
            throw Failure("Create replay duplicated or lost an invitation")
        }
        _ = try reopened.db.removeAccount(id: id)
        let removed = try await reopened.snapshot([id], during: window)
        guard removed.sources.isEmpty, removed.windows.isEmpty, removed.events.isEmpty, removed.edits.isEmpty else {
            throw Failure("Calendar data survived account removal")
        }
    }
}

private actor DeltaFixture: GmailHTTPTransport {
    typealias Object = [String: Any]
    private var interrupt = true
    private var expired = false
    private var created: Object?
    private(set) var posts = 0

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        func reply(_ body: Object, _ status: Int = 200) throws -> GmailHTTPResponse {
            GmailHTTPResponse(statusCode: status, headers: [:], body: try JSONSerialization.data(withJSONObject: body))
        }
        let url = request.url
        guard url.host == "www.googleapis.com", request.headers["Authorization"] == "Bearer fake" else {
            throw ScheduleError.invalid
        }
        if url.path.hasSuffix("calendarList") {
            return try reply(["items": [["id": "studio", "summary": "Work", "primary": true, "accessRole": "owner"]]])
        }
        if request.method == "POST" {
            posts += 1
            created = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? Object
            throw URLError(.timedOut)
        }
        if let created, url.lastPathComponent == created["id"] as? String { return try reply(created) }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let args = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        if let cursor = args["syncToken"] {
            guard args["timeMin"] == nil, args["timeMax"] == nil, args["orderBy"] == nil else {
                throw ScheduleError.invalid
            }
            if cursor == "one" {
                if args["pageToken"] == nil {
                    return try reply(["items": [["id": "e", "status": "cancelled"]], "nextPageToken": "last"])
                }
                if interrupt { interrupt = false; throw URLError(.networkConnectionLost) }
                return try reply(["nextSyncToken": "two", "items": []])
            }
            if cursor == "two" { expired = true; return try reply([:], 410) }
            return try reply(["nextSyncToken": "four", "items": [created].compactMap { $0 }])
        }
        let event: Object = ["id": "e", "summary": "Planning", "start": ["date": "2025-01-15"],
                             "end": ["date": "2025-01-16"], "etag": "v1",
                             "reminders": ["useDefault": true]]
        return try reply(["items": [event], "nextSyncToken": expired ? "three" : "one",
                          "defaultReminders": [["method": "popup", "minutes": 10]]])
    }
}
#endif
