// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppAuth
import Foundation

enum OfflineGraphJourney {
    typealias Failure = OffscreenGoldens.Failure

    static func run(folder: URL) async throws {
        let service = GraphFixture()
        let credentials = OfflineGoogleJourney.Credentials()
        let client = NativeOAuthClient(tokenStore: credentials, graphTransport: service) { request in
            guard request.configuration.tokenEndpoint.host == "login.microsoftonline.com",
                  request.clientSecret == nil, request.codeVerifier != nil || request.refreshToken != nil else {
                throw Failure("Wrong identity endpoint or missing PKCE")
            }
            return OIDTokenResponse(request: request, parameters: [
                "access_token": "fixture" as NSString, "refresh_token": "next" as NSString,
                "token_type": "Bearer" as NSString, "expires_in": 3600 as NSNumber
            ])
        }
        var grant = MailboxAccess.newAccount(microsoft: true)
        grant.clientID = UUID().uuidString
        let login = try await client.startOAuth(access: grant)
        guard login.authURL.contains("code_challenge="), login.authURL.contains("Calendars.ReadWrite") else {
            throw Failure("Missing Graph scope or PKCE")
        }
        let state = try await client.debugPendingState()
        let account = try await client.finishOAuth(callbackURL: login.callbackScheme + "://auth?code=test&state=" + state)
        guard account.isMicrosoft, try await client.access(for: account.email) == grant else {
            throw Failure("Graph account lost its provider")
        }
        let api = MicrosoftGraph(account: account, transport: service) { force in
            try await client.graphBearer(email: account.email, force: force)
        }
        let url = folder.appendingPathComponent("graph-\(UUID().uuidString).sqlite")
        let database = try MailPersistenceController(storeURL: url)
        try database.upsertAccount(account, makeActive: true)
        let cache = CalendarStorage(db: database)
        let now = Date(timeIntervalSince1970: 1_736_942_400)
        let job = CalendarJob(storage: cache, remote: api, now: now)
        try await checkCalendar(job, account: account)
    }

    private static func checkCalendar(_ job: CalendarJob, account: Account) async throws {
        let range = ScheduleWindow.primary(at: job.now)
        let id = account.id
        for _ in 0..<2 {
            let report = try await job.run(account: id, visible: range, discover: false)
            guard report.error == nil else { throw Failure("Graph calendar failed") }
        }
        let snapshot = try await job.storage.snapshot([id], during: range)
        guard let event = snapshot.events.first, event.title == "Rescheduled", event.editable,
              snapshot.sources.count == 2, snapshot.events.count == 1 else {
            throw Failure("Graph delta lost an event or removed the wrong occurrence")
        }
        var draft = ScheduleDraft(source: event.source, start: event.start, end: event.end, original: event)
        draft.title = "Reviewed"
        try await job.storage.enqueue(.save(draft))
        _ = try await job.run(account: id, visible: range, discover: false)
        let edited = try await job.storage.snapshot([id], during: range)
        guard edited.edits.isEmpty, edited.events.first?.title == draft.title else {
            throw Failure("Graph conditional edit did not round trip")
        }
        try await job.storage.enqueue(.delete(event))
        _ = try await job.run(account: id, visible: range, discover: false)
        let stale = try await job.storage.snapshot([id], during: range)
        guard stale.edits.first?.failure != nil, stale.events.count == 1 else {
            throw Failure("A stale calendar operation overwrote a newer event")
        }
        print("Graph E2E matched sign-in, PKCE, refresh, two calendars, paging, tombstones and edit conflicts.")
    }
}

private actor GraphFixture: GmailHTTPTransport {
    typealias Object = MicrosoftGraph.Object
    private var renewed = false
    private var changed = false

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        guard request.headers["Authorization"] == "Bearer fixture",
              request.url.host == "graph.microsoft.com" else { throw ScheduleError.invalid }
        if request.url.path == "/v1.0/me" {
            return try json(["id": "work", "mail": "alex@office.example", "displayName": "Alex"])
        }
        guard request.headers["Prefer"]?.contains("ImmutableId") == true else { throw ScheduleError.invalid }
        if !renewed {
            renewed = true
            return .init(statusCode: 401, headers: [:], body: Data())
        }
        switch request.url.path {
        case "/v1.0/me/calendars":
            return try json(["value": [["id": "main", "name": "Work", "isDefaultCalendar": true, "canEdit": true],
                                       ["id": "other", "name": "Shared", "canEdit": false]]])
        case "/v1.0/me/calendars/other/calendarView":
            return try json(["value": []])
        case "/v1.0/me/calendarView/delta":
            return try delta(request.url)
        case "/v1.0/me/calendars/main/events/a":
            if request.method == "PATCH" {
                guard request.headers["If-Match"] == "v1",
                      let data = request.body, let body = try JSONSerialization.jsonObject(with: data) as? Object,
                      body["subject"] as? String == "Reviewed" else { throw ScheduleError.invalid }
                changed = true
            } else if request.method != "GET" { throw OffscreenGoldens.Failure("Unconditional Graph delete") }
            return try json(event("a"))
        default: throw OffscreenGoldens.Failure("Unexpected Graph route")
        }
    }

    private func event(_ id: String) -> Object {
        ["id": id, "@odata.etag": changed ? "v2" : "v1", "subject": changed ? "Reviewed" : "Rescheduled",
         "start": ["dateTime": "2025-01-15T12:00:00.0000000", "timeZone": "UTC"],
         "end": ["dateTime": "2025-01-15T13:00:00.0000000", "timeZone": "UTC"], "isOrganizer": true]
    }

    private func delta(_ url: URL) throws -> GmailHTTPResponse {
        let prefix = "https://graph.microsoft.com/v1.0/me/calendarView/delta?"
        if url.query?.contains("startDateTime=") == true {
            return try json(["value": [event("b")], "@odata.nextLink": prefix + "page=two%2B"])
        }
        guard url.absoluteString == prefix + "page=two%2B" || url.absoluteString == prefix + "state=done%2B" else {
            throw OffscreenGoldens.Failure("Graph continuation changed")
        }
        let removed: Object = ["id": "b", "@removed": ["reason": "deleted"]]
        return try json(["value": [event("a"), removed], "@odata.deltaLink": prefix + "state=done%2B"])
    }

    private func json(_ object: Object) throws -> GmailHTTPResponse {
        .init(statusCode: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: object))
    }
}
#endif
