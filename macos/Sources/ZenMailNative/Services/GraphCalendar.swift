// SPDX-License-Identifier: MIT

import Foundation

extension MicrosoftGraph: CalendarRemote {
    func sources() async throws -> [ScheduleSource] {
        let path = try endpoint(["calendars"], ["$select": "id,name,hexColor,isDefaultCalendar,canEdit"])
        let result = try await collection(path)
        return try result.items.map { item in
            guard let id = item["id"] as? String, !id.isEmpty else { throw ScheduleError.invalid }
            return ScheduleSource(accountID: account.id, calendarID: id,
                name: item["name"] as? String ?? "Calendar", color: item["hexColor"] as? String ?? "#377BC0",
                primary: item["isDefaultCalendar"] as? Bool == true,
                selected: true, writable: item["canEdit"] as? Bool == true)
        }
    }

    func changes(in source: ScheduleSource, during interval: DateInterval, cursor: String?) async throws -> CalendarBatch {
        guard source.accountID == account.id, interval.duration > 0 else { throw ScheduleError.invalid }
        let first: URL
        if let cursor, source.primary {
            first = try checkedLink(cursor)
        } else {
            let path = source.primary ? ["calendarView", "delta"] : ["calendars", source.calendarID, "calendarView"]
            first = try endpoint(path, ["startDateTime": interval.start.ISO8601Format(),
                                        "endDateTime": interval.end.ISO8601Format()])
        }
        let page = try await collection(first, prefer: #"outlook.timezone="UTC", outlook.body-content-type="text""#)
        guard !source.primary || page.delta != nil else { throw ScheduleError.invalid }
        var result = [String: ScheduleEvent]()
        var removed = Set<String>()
        for item in page.items {
            guard let id = item["id"] as? String else { throw ScheduleError.invalid }
            if item["@removed"] != nil || item["isCancelled"] as? Bool == true {
                result[id] = nil
                removed.insert(id)
            } else {
                result[id] = try graphEvent(item, source: source)
                removed.remove(id)
            }
        }
        return CalendarBatch(events: Array(result.values), removed: removed,
                             cursor: source.primary ? page.delta : nil, full: !source.primary || cursor == nil)
    }

    private func instant(_ value: Any?, allDay: Bool) throws -> Date {
        let stamp = value as? Object
        guard let raw = stamp?["dateTime"] as? String ?? value as? String else { throw ScheduleError.invalid }
        if allDay {
            let parts = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let date = Calendar.schedule.date(from: DateComponents(
                year: parts[0], month: parts[1], day: parts[2])) else { throw ScheduleError.invalid }
            return date
        }
        guard stamp == nil || (stamp?["timeZone"] as? String) == "UTC" else { throw ScheduleError.invalid }
        let iso = stamp != nil && !raw.hasSuffix("Z") ? raw + "Z" : raw
        return try Date(iso, strategy: .iso8601)
    }

    private func graphEvent(_ item: Object, source: ScheduleSource) throws -> ScheduleEvent {
        guard let id = item["id"] as? String else { throw ScheduleError.invalid }
        let allDay = item["isAllDay"] as? Bool == true
        let start = try instant(item["start"], allDay: allDay)
        let end = try instant(item["end"], allDay: allDay)
        guard end >= start else { throw ScheduleError.invalid }
        let guests = (item["attendees"] as? [Object] ?? []).compactMap { attendee -> ScheduleEvent.Guest? in
            guard let address = attendee["emailAddress"] as? Object,
                  let email = address["address"] as? String else { return nil }
            return .init(email: email, name: address["name"] as? String)
        }
        func link(_ value: Any?) -> URL? {
            guard let value = value as? String, let url = URL(string: value),
                  url.scheme == "https", url.host != nil else { return nil }
            return url
        }
        let tag = item["@odata.etag"] as? String
        let organizer = item["isOrganizer"] as? Bool == true
        let response = (item["responseStatus"] as? Object)?["response"] as? String
        let series = item["seriesMasterId"] as? String
        let reply = response == "tentativelyAccepted" ? "tentative" : response
        let body = item["body"] as? Object
        let notes = body?["contentType"] as? String == "text" ? body?["content"] : item["bodyPreview"]
        var event = ScheduleEvent(source: source, eventID: id, etag: tag, title: item["subject"] as? String ?? "",
            start: start, end: max(end, start.addingTimeInterval(60)), allDay: allDay, recurring: series != nil,
            editable: source.writable && tag != nil && organizer,
            location: (item["location"] as? Object)?["displayName"] as? String ?? "", notes: notes as? String ?? "",
            guests: guests, meeting: link((item["onlineMeeting"] as? Object)?["joinUrl"]),
            link: link(item["webLink"]), ownEmail: organizer ? nil : account.email,
            response: organizer ? nil : reply, seriesID: series,
            originalStart: try? instant(item["originalStart"], allDay: false),
            timeZone: item["originalStartTimeZone"] as? String)
        if item["isReminderOn"] as? Bool == true, let minutes = item["reminderMinutesBeforeStart"] as? Int {
            event.alerts = [minutes]
        }
        return event
    }

    func reconcile(_ edit: ScheduleEdit) async throws -> Bool {
        if case .save(let draft) = edit.change, draft.original == nil {
            // The same transactionId is retained on every retry.
            return false
        }
        do {
            let current = try await currentEvent(edit.key, source: edit.change.source)
            return try edit.matches(current)
        } catch ProviderSyncError.missing {
            if case .delete = edit.change { return true }
            throw ScheduleError.stale
        }
    }

    func currentEvent(_ key: String, source: ScheduleSource) async throws -> ScheduleEvent {
        guard source.accountID == account.id else { throw ScheduleError.invalid }
        let url = try endpoint(["calendars", source.calendarID, "events", key])
        let item = try await request(url, prefer: #"outlook.timezone="UTC", outlook.body-content-type="text""#)
        return try graphEvent(item, source: source)
    }
}
