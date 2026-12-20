// SPDX-License-Identifier: MIT

import Foundation

/// The account is bound by the engine, never inferred from the foreground mailbox.
struct GoogleCalendarClient: CalendarRemote {
    let accountID: String
    let transport: any GmailHTTPTransport
    let bearer: @Sendable (Bool) async throws -> String

    private struct Reminder: Decodable {
        let method: String
        let minutes: Int
    }
    private struct Reminders: Decodable {
        let useDefault: Bool?
        let overrides: [Reminder]?
    }

    private struct Page<Item: Decodable>: Decodable {
        let nextPageToken, nextSyncToken: String?
        let items: [Item]?
        let defaultReminders: [Reminder]?
    }

    private struct Source: Decodable {
        let id, summary, accessRole: String
        let summaryOverride, backgroundColor: String?
        let primary, selected: Bool?
    }

    func sources() async throws -> [ScheduleSource] {
        let items: [Source] = try await pages(["users", "me", "calendarList"], [
            "maxResults": "250", "minAccessRole": "reader",
            "fields": "nextPageToken,items(id,summary,summaryOverride,backgroundColor,primary,selected,accessRole)"
        ])
        return items.map {
            ScheduleSource(accountID: accountID, calendarID: $0.id, name: $0.summaryOverride ?? $0.summary,
                           color: $0.backgroundColor ?? "#648FCA", primary: $0.primary == true,
                           selected: $0.selected ?? ($0.primary == true),
                           writable: $0.accessRole == "writer" || $0.accessRole == "owner")
        }.sorted { a, b in
            a.primary != b.primary ? a.primary : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private struct Stamp: Decodable {
        let date, dateTime, timeZone: String?
        var instant: Date? {
            if let dateTime {
                return (try? Date(dateTime, strategy: .iso8601))
                    ?? (try? Date(dateTime, strategy: .iso8601.time(includingFractionalSeconds: true)))
            }
            guard let parts = date?.split(separator: "-").compactMap({ Int($0) }), parts.count == 3 else { return nil }
            return Calendar.schedule.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
    }

    private struct Event: Decodable {
        struct Attendee: Decodable {
            let email, displayName, responseStatus: String?
            let `self`: Bool?
        }
        struct Organizer: Decodable { let `self`: Bool? }
        let id: String
        let status, etag, summary, location, description, recurringEventId, eventType: String?
        let htmlLink, hangoutLink: String?
        let start, end, originalStartTime: Stamp?
        let attendees: [Attendee]?
        let organizer: Organizer?
        let reminders: Reminders?
    }

    func events(in source: ScheduleSource, during interval: DateInterval) async throws -> [ScheduleEvent] {
        try await changes(in: source, during: interval, cursor: nil).events
    }

    func changes(in source: ScheduleSource, during interval: DateInterval,
                 cursor: String?) async throws -> CalendarBatch {
        guard source.accountID == accountID, interval.duration > 0 else { throw ScheduleError.invalid }
        let path = ["calendars", source.calendarID, "events"]
        var query = [
            "singleEvents": "true", "showDeleted": "true", "maxResults": "500",
            "fields": "nextPageToken,nextSyncToken,defaultReminders,items(id,reminders,status,etag,summary,location,description,start,end,htmlLink,hangoutLink,recurringEventId,originalStartTime,eventType,organizer(self),attendees(email,displayName,self,responseStatus))"
        ]
        if let cursor {
            query["syncToken"] = cursor
        } else {
            query["timeMin"] = interval.start.ISO8601Format()
            query["timeMax"] = interval.end.ISO8601Format()
        }
        var entries = [String: ScheduleEvent]()
        var removed = Set<String>()
        for _ in 0..<40 {
            let data = try await request("GET", path, query)
            let page = try JSONDecoder().decode(Page<Event>.self, from: data)
            for item in page.items ?? [] {
                if item.status == "cancelled" {
                    entries[item.id] = nil
                    removed.insert(item.id)
                } else {
                    var event = try map(item, source)
                    let alerts = item.reminders?.useDefault == true ? page.defaultReminders : item.reminders?.overrides
                    event.alerts = alerts?.filter { $0.method == "popup" }.map(\.minutes)
                    removed.remove(item.id)
                    entries[event.eventID] = event
                }
            }
            guard let next = page.nextPageToken, !next.isEmpty else {
                return CalendarBatch(events: Array(entries.values), removed: removed,
                                     cursor: page.nextSyncToken, full: cursor == nil)
            }
            guard query["pageToken"] != next else { throw ScheduleError.invalid }
            query["pageToken"] = next
        }
        throw ScheduleError.tooManyEvents
    }

    private func map(_ item: Event, _ source: ScheduleSource) throws -> ScheduleEvent {
        func link(_ raw: String?) -> URL? {
            guard let raw, let url = URL(string: raw), url.scheme == "https", url.host != nil else { return nil }
            return url
        }
        guard let start = item.start?.instant, let end = item.end?.instant,
              end >= start else { throw ScheduleError.invalid }
        let me = item.attendees?.first { $0.`self` == true }
        return ScheduleEvent(
            source: source, eventID: item.id, etag: item.etag, title: item.summary ?? "",
            start: start, end: max(end, start.addingTimeInterval(60)), allDay: item.start?.date != nil,
            recurring: item.recurringEventId != nil,
            editable: source.writable && item.etag != nil && item.organizer?.`self` == true
                && (item.eventType ?? "default") == "default",
            location: item.location ?? "", notes: item.description ?? "",
            guests: item.attendees?.compactMap { attendee in
                guard let email = attendee.email, !email.isEmpty else { return nil }
                let name = attendee.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
                return ScheduleEvent.Guest(email: email, name: name?.isEmpty == false ? name : nil)
            } ?? [],
            meeting: link(item.hangoutLink), link: link(item.htmlLink),
            ownEmail: item.organizer?.`self` == true ? nil : me?.email, response: me?.responseStatus,
            seriesID: item.recurringEventId, originalStart: item.originalStartTime?.instant,
            timeZone: item.start?.timeZone
        )
    }

    func reconcile(_ edit: ScheduleEdit) async throws -> Bool {
        let source = edit.change.source
        guard source.accountID == accountID else { throw ScheduleError.invalid }
        let path = ["calendars", source.calendarID, "events", edit.key]
        do {
            let data = try await request("GET", path, [:])
            let value = try JSONDecoder().decode(Event.self, from: data)
            if value.status == "cancelled" {
                if case .delete = edit.change { return true }
                throw ScheduleError.stale
            }
            return try edit.matches(map(value, source))
        } catch ProviderSyncError.missing {
            if case .delete = edit.change { return true }
            if case .save(let draft) = edit.change, draft.original == nil { return false }
            throw ScheduleError.stale
        }
    }

    func apply(_ change: ScheduleChange) async throws {
        let source = change.source
        guard source.accountID == accountID, source.writable else { throw ScheduleError.forbidden }
        let path = ["calendars", source.calendarID, "events"]
        var query = ["sendUpdates": "all"]
        switch change {
        case .delete(let event):
            guard event.editable, let tag = event.etag else { throw ScheduleError.forbidden }
            _ = try await request("DELETE", path + [event.eventID], query, tag: tag)
        case .respond(let event, let response):
            guard let tag = event.etag, let email = event.ownEmail, event.response != nil,
                  ["accepted", "declined", "tentative"].contains(response) else { throw ScheduleError.invalid }
            let fields: [String: Any] = ["attendeesOmitted": true, "attendees": [["email": email, "responseStatus": response]]]
            _ = try await request("PATCH", path + [event.eventID], query, body: fields, tag: tag)
        case .save(let draft):
            guard draft.valid else { throw ScheduleError.invalid }
            func stamp(_ date: Date) -> [String: String] {
                if draft.allDay {
                    var calendar = Calendar.schedule
                    calendar.timeZone = TimeZone(identifier: draft.timeZone) ?? .current
                    let c = calendar.dateComponents([.year, .month, .day], from: date)
                    return ["date": String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)]
                }
                return ["dateTime": date.ISO8601Format(), "timeZone": draft.original?.timeZone ?? draft.timeZone]
            }
            var fields: [String: Any] = ["summary": draft.title, "location": draft.location]
            if draft.notes != draft.original?.notes { fields["description"] = draft.notes }
            if draft.start != draft.original?.start || draft.end != draft.original?.end {
                fields["start"] = stamp(draft.start)
                fields["end"] = stamp(draft.end)
            }
            if let original = draft.original {
                guard original.source.id == source.id, original.editable, let tag = original.etag,
                      original.allDay == draft.allDay else { throw ScheduleError.invalid }
                _ = try await request("PATCH", path + [original.eventID], query, body: fields, tag: tag)
            } else {
                fields["id"] = draft.id
                let guests = RecipientParsing.parse(draft.guests)
                if !guests.isEmpty { fields["attendees"] = guests.map { ["email": $0] } }
                if !draft.repeats.isEmpty { fields["recurrence"] = ["RRULE:FREQ=" + draft.repeats] }
                if draft.addMeeting {
                    query["conferenceDataVersion"] = "1"
                    fields["conferenceData"] = ["createRequest": ["requestId": draft.id, "conferenceSolutionKey": ["type": "hangoutsMeet"]]]
                }
                _ = try await request("POST", path, query, body: fields)
            }
        }
    }

    private func pages<Item: Decodable>(_ path: [String], _ params: [String: String]) async throws -> [Item] {
        var query = params
        var result = [Item]()
        for _ in 0..<10 {
            let data = try await request("GET", path, query)
            let page = try JSONDecoder().decode(Page<Item>.self, from: data)
            result.append(contentsOf: page.items ?? [])
            guard let token = page.nextPageToken, !token.isEmpty else { return result }
            query["pageToken"] = token
        }
        throw ScheduleError.tooManyEvents
    }

    private func request(_ method: String, _ path: [String], _ query: [String: String],
                         body: [String: Any]? = nil, tag: String? = nil) async throws -> Data {
        var url = URLComponents(string: "https://www.googleapis.com/calendar/v3/")!
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        url.percentEncodedPath += try path.map { segment in
            guard !segment.isEmpty, segment != ".", segment != "..",
                  let escaped = segment.addingPercentEncoding(withAllowedCharacters: allowed) else { throw ScheduleError.invalid }
            return escaped
        }.joined(separator: "/")
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let endpoint = url.url else { throw ScheduleError.invalid }
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        for retry in [false, true] {
            try Task.checkCancellation()
            let token = try await bearer(retry)
            var headers = ["Authorization": "Bearer " + token, "Accept": "application/json"]
            if data != nil { headers["Content-Type"] = "application/json" }
            if let tag { headers["If-Match"] = tag }
            try Task.checkCancellation()
            let response = try await transport.send(GmailHTTPRequest(method: method, url: endpoint, headers: headers, body: data))
            switch response.statusCode {
            case 200..<300: return response.body
            case 401: continue
            case 403 where response.googleRateLimited: throw ProviderSyncError.throttled(response.retryAfter)
            case 403: throw ScheduleError.forbidden
            case 410 where query["syncToken"] != nil: throw ProviderSyncError.expired
            case 429, 500...599: throw ProviderSyncError.throttled(response.retryAfter)
            case 404 where method == "GET": throw ProviderSyncError.missing
            case 404, 409, 410, 412: throw ScheduleError.stale
            case 400: throw ScheduleError.invalid
            default: throw ScheduleError.unavailable
            }
        }
        throw ScheduleError.disconnected
    }
}
