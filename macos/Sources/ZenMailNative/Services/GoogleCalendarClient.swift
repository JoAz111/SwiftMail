// SPDX-License-Identifier: MIT

import Foundation

/// The account is bound by the engine, never inferred from the foreground mailbox.
struct GoogleCalendarClient: Sendable {
    let accountID: String
    let transport: any GmailHTTPTransport
    let bearer: @Sendable (Bool) async throws -> String

    private struct Page<Item: Decodable>: Decodable {
        let nextPageToken: String?
        let items: [Item]?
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
        let date, dateTime: String?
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
        let start, end: Stamp?
        let attendees: [Attendee]?
        let organizer: Organizer?
    }

    func events(in source: ScheduleSource, during interval: DateInterval) async throws -> [ScheduleEvent] {
        guard source.accountID == accountID else { throw ScheduleError.invalid }
        let items: [Event] = try await pages(["calendars", source.calendarID, "events"], [
            "timeMin": interval.start.ISO8601Format(), "timeMax": interval.end.ISO8601Format(),
            "singleEvents": "true", "orderBy": "startTime", "maxResults": "500",
            "fields": "nextPageToken,items(id,status,etag,summary,location,description,start,end,htmlLink,hangoutLink,recurringEventId,eventType,organizer(self),attendees(email,displayName,self,responseStatus))"
        ])
        func link(_ raw: String?) -> URL? {
            guard let raw, let url = URL(string: raw), url.scheme == "https", url.host != nil else { return nil }
            return url
        }
        return items.compactMap { item in
            guard item.status != "cancelled", let start = item.start?.instant, let end = item.end?.instant,
                  end >= start else { return nil }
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
                ownEmail: item.organizer?.`self` == true ? nil : me?.email, response: me?.responseStatus
            )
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
                    let c = Calendar.schedule.dateComponents([.year, .month, .day], from: date)
                    return ["date": String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)]
                }
                return ["dateTime": date.ISO8601Format(), "timeZone": TimeZone.current.identifier]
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
            case 403: throw ScheduleError.forbidden
            case 404, 409, 410, 412: throw ScheduleError.stale
            case 400: throw ScheduleError.invalid
            default: throw ScheduleError.unavailable
            }
        }
        throw ScheduleError.disconnected
    }
}
