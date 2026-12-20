// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import Foundation

/// Exercise the production API adapter, account routing and workspace with
/// synthetic HTTPS responses. No credentials, Keychain or network session.
struct OfflineCalendarJourney: ScheduleProvider {
    typealias Failure = OffscreenGoldens.Failure
    let transport = CalendarFixture()
    static let accounts = [
        Account(id: "work", email: "alex@studio.example", displayName: "Alex Reed", avatarColor: "#3498db"),
        Account(id: "home", email: "alex@example.com", displayName: "Alex Reed", avatarColor: "#16a085")
    ]

    private func client(_ id: String) -> GoogleCalendarClient {
        GoogleCalendarClient(accountID: id, transport: transport) { refresh in
            if id == "offline" { throw ScheduleError.disconnected }
            return refresh ? "renewed-" + id : id
        }
    }

    func scheduleSnapshot(accounts: [String], during interval: DateInterval) async throws -> ScheduleSnapshot {
        var result = ScheduleSnapshot()
        for id in accounts {
            do {
                let sources = try await client(id).sources()
                result.sources += sources
                for source in sources {
                    result.events += try await client(id).events(in: source, during: interval)
                    result.windows[source.id] = [ScheduleWindow(interval: interval, cursor: nil,
                        refreshed: Date(), zone: TimeZone.current.identifier)]
                }
            } catch ScheduleError.disconnected { result.disconnected.insert(id) }
        }
        result.events.sort { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
        return result
    }

    func changeEvent(_ change: ScheduleChange) async throws {
        try await client(change.source.accountID).apply(change)
    }

    @MainActor
    func run() async throws -> ScheduleStore {
        let clock = Calendar.schedule.date(from: DateComponents(year: 2025, month: 1, day: 15, hour: 11, minute: 24))!
        let store = ScheduleStore(provider: self, defaults: nil, clock: { clock })
        let ids = Self.accounts.map(\.id)
        store.date = Calendar.schedule.date(from: DateComponents(year: 2025, month: 1, day: 15, hour: 10))!
        await store.load(accountIDs: ids + ["offline"], discover: true)
        guard store.disconnected == ["offline"], store.errors.isEmpty,
              store.sources.count == 6, store.visibleSources.count == 5,
              store.events.filter(\.allDay).count == 1,
              let shared = store.sources.first(where: { !$0.writable }),
              let home = store.sources.first(where: { $0.accountID == "home" && $0.primary }),
              let event = store.events.first(where: { $0.recurring }),
              let invite = store.events.first(where: { $0.ownEmail != nil }),
              !invite.editable, invite.meeting != nil, invite.guests.first?.name == "Jo Lee", event.editable,
              await transport.renewed else { throw Failure("Calendar account, page or recurrence mismatch") }
        store.toggle(shared)
        guard store.visibleSources.count == 5 else { throw Failure("A second subscription should remain visible") }
        store.toggle(shared)
        store.toggle(home)
        guard store.events.allSatisfy({ $0.source.id != home.id }) else { throw Failure("Hidden events left visible") }
        store.toggle(home)
        let reference = store.date
        store.prepareFromMail(subject: "Studio meeting", accountID: "home")
        guard store.draft?.source == home, store.draft?.title == "Studio meeting",
              store.draft?.guests.isEmpty == true, store.draft?.notes.isEmpty == true else {
            throw Failure("Message draft crossed calendars or copied extra mail data")
        }
        store.dismiss()
        store.date = reference
        store.create(at: store.date)
        guard var draft = store.draft else { throw Failure("Missing event draft") }
        draft.source = home
        draft.title = "Planning"
        draft.guests = "jo@example.com"
        draft.repeats = "WEEKLY"
        draft.addMeeting = true
        await store.submit(.save(draft))
        guard store.saveError == nil, !store.presenting else { throw Failure("Could not create an event") }
        store.edit(event)
        guard var edit = store.draft else { throw Failure("Missing occurrence") }
        edit.location = "Studio B"
        await store.submit(.save(edit))
        guard store.saveError == ScheduleError.stale.localizedDescription, store.draft != nil else {
            throw Failure("Stale edit silently replaced an occurrence")
        }
        store.dismiss()
        store.edit(event)
        guard var current = store.draft else { throw Failure("Cannot reopen occurrence") }
        current.location = "Studio C"
        await store.submit(.save(current))
        guard !store.presenting, store.saveError == nil else { throw Failure("Could not edit occurrence") }
        await store.submit(.respond(invite, "accepted"))
        await store.submit(.delete(event))
        guard await transport.writes == ["create", "conflict", "edit", "reply", "delete"] else {
            throw Failure("Unexpected event mutation")
        }
        guard Calendar.schedule.isDate(store.date, inSameDayAs: event.start) else {
            throw Failure("Saving the edit did not reveal the edited day")
        }
        store.reset()
        // Return to the fixed midweek selection for both appearance references.
        store.date = reference
        guard store.events.isEmpty, store.sources.isEmpty else { throw Failure("Calendar data survived account removal") }
        await store.load(accountIDs: ids, discover: true)
        print("Calendar E2E matched two accounts, shared calendar, token renewal, paging, create, conflict, RSVP and delete.")
        return store
    }
}

actor CalendarFixture: GmailHTTPTransport {
    private(set) var renewed = false
    private(set) var writes = [String]()

    private typealias Object = [String: Any]

    private func response(_ body: Object = [:], status: Int = 200) throws -> GmailHTTPResponse {
        GmailHTTPResponse(statusCode: status, headers: [:], body: try JSONSerialization.data(withJSONObject: body))
    }

    func send(_ request: GmailHTTPRequest) async throws -> GmailHTTPResponse {
        let parts = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!
        let args = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let path = parts.path
        let token = request.headers["Authorization"]
        guard parts.host == "www.googleapis.com", path.hasPrefix("/calendar/v3/") else { throw ScheduleError.invalid }
        if request.method != "GET" {
            return try write(request, args: args, path: path, token: token)
        }

        if path.hasSuffix("/users/me/calendarList") {
            if token == "Bearer work" && !renewed { return try response(status: 401) }
            if token == "Bearer renewed-work" { renewed = true }
            func calendar(_ id: String, _ name: String, _ color: String, primary: Bool = false) -> Object {
                ["id": id, "summary": name, "accessRole": id == "shared" ? "reader" : "owner",
                 "primary": primary, "selected": true, "backgroundColor": color]
            }
            let shared = calendar("shared", "Holidays", "#e5b27b")
            if token == "Bearer home" {
                return try response(["items": [calendar("home@example.com", "Personal", "#56b898", primary: true),
                                                calendar("family", "Family", "#dc8096"), shared]])
            }
            if args["pageToken"] == "next" { return try response(["items": [shared]]) }
            return try response(["items": [calendar("work", "Studio", "#649ae0", primary: true),
                                           calendar("team", "Team", "#ac93db")], "nextPageToken": "next"])
        }
        return try events(path: path, args: args)
    }

    private func write(
        _ request: GmailHTTPRequest, args: [String: String], path: String, token: String?
    ) throws -> GmailHTTPResponse {
        guard args["sendUpdates"] == "all" else { throw ScheduleError.invalid }
        let body = try request.body.map { try JSONSerialization.jsonObject(with: $0) as? Object } ?? nil
        if request.method == "POST", token == "Bearer home", path.hasSuffix("/home@example.com/events"),
           args["conferenceDataVersion"] == "1", body?["conferenceData"] != nil,
           body?["recurrence"] as? [String] == ["RRULE:FREQ=WEEKLY"],
           (body?["attendees"] as? [[String: String]])?.first?["email"] == "jo@example.com" {
            writes.append("create")
            return try response()
        }
        guard token == "Bearer work", request.headers["If-Match"] == "\"v1\"" else { throw ScheduleError.invalid }
        if request.method == "PATCH", path.hasSuffix("/weekly_1"), body?["location"] as? String == "Studio B" {
            writes.append("conflict")
            return try response(status: 412)
        }
        if request.method == "PATCH", path.hasSuffix("/weekly_1"), body?["location"] as? String == "Studio C",
           body?["recurrence"] == nil, body?["attendees"] == nil, body?["start"] == nil {
            writes.append("edit")
            return try response()
        }
        if path.hasSuffix("/invite"), request.method == "PATCH",
           body?["attendeesOmitted"] as? Bool == true,
           body?["attendees"] as? [[String: String]] == [["email": "alex@studio.example", "responseStatus": "accepted"]] {
            writes.append("reply")
            return try response()
        }
        if request.method == "DELETE", path.hasSuffix("/weekly_1") {
            writes.append("delete")
            return try response(status: 204)
        }
        throw ScheduleError.invalid
    }

    private func events(path: String, args: [String: String]) throws -> GmailHTTPResponse {
        guard args["singleEvents"] == "true", let lower = args["timeMin"], let upper = args["timeMax"],
              let from = try? Date(lower, strategy: .iso8601), let to = try? Date(upper, strategy: .iso8601)
        else { throw ScheduleError.invalid }
        let cal = Calendar.schedule
        var rows = [Object]()
        func add(_ day: Int, _ hour: Int, _ minutes: Int, _ title: String, _ id: String = "", at minute: Int = 0) {
            let start = cal.date(from: DateComponents(year: 2025, month: 1, day: day, hour: hour, minute: minute))!
            let end = start.addingTimeInterval(Double(minutes) * 60)
            guard end > from, start < to else { return }
            var row: Object = ["summary": title, "id": id.isEmpty ? "e\(rows.count)" : id, "etag": "\"v1\"",
                               "start": ["dateTime": start.ISO8601Format()], "end": ["dateTime": end.ISO8601Format()]]
            row["organizer"] = ["self": true]
            if id == "weekly_1" { row["recurringEventId"] = "weekly" }
            if id == "invite" {
                row["organizer"] = ["self": false]
                row["attendees"] = [["email": "jo@example.com", "displayName": "Jo Lee"],
                                    ["email": "alex@studio.example", "displayName": "Alex Reed", "self": true, "responseStatus": "needsAction"]]
                row["hangoutLink"] = "https://meet.google.com/example"
            }
            rows.append(row)
        }
        switch path.split(separator: "/").dropLast().last {
        case "work":
            add(13, 9, 60, "Weekly planning", "weekly_1")
            add(13, 13, 105, "Design review", "invite")
            add(14, 10, 90, "Prototype")
            add(15, 9, 120, "Deep work")
            add(16, 13, 90, "Client review")
            add(17, 10, 75, "Sketches")
        case "team":
            add(13, 15, 45, "Team sync")
            add(14, 14, 75, "Roadmap")
            add(15, 10, 60, "1:1")
            add(16, 9, 45, "Standup")
            add(17, 14, 60, "Friday demo")
        case "home@example.com":
            add(12, 10, 75, "Long run")
            add(14, 8, 60, "Swim")
            add(15, 12, 60, "Lunch with Jo")
            add(16, 16, 60, "Dentist")
            add(17, 8, 60, "Yoga")
        case "family":
            add(12, 13, 90, "Lunch at Mom’s")
            add(15, 15, 75, "Piano lesson")
            add(18, 9, 150, "Coastal hike")
            add(18, 23, 120, "Night train")
        case "shared":
            if from < cal.date(from: DateComponents(year: 2025, month: 1, day: 18))!,
               to > cal.date(from: DateComponents(year: 2025, month: 1, day: 17))! {
                rows.append(["id": "break", "summary": "School break", "start": ["date": "2025-01-17"], "end": ["date": "2025-01-18"]])
            }
        default: throw ScheduleError.invalid
        }
        return try response(["items": rows])
    }
}
#endif
