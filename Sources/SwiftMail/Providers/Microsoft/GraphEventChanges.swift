// SPDX-License-Identifier: MIT

import Foundation

extension MicrosoftGraph {
    func apply(_ change: ScheduleChange) async throws {
        let source = change.source
        guard source.accountID == account.id, source.writable else { throw ScheduleError.forbidden }
        let path = ["calendars", source.calendarID, "events"]
        switch change {
        case .save(let draft):
            guard draft.valid else { throw ScheduleError.invalid }
            if let event = draft.original {
                guard event.editable, event.source.id == source.id else { throw ScheduleError.forbidden }
                let tag = try await verify(event)
                _ = try await request(endpoint(path + [event.eventID]), method: "PATCH",
                                      body: fields(draft), tag: tag)
            } else {
                _ = try await request(endpoint(path), method: "POST", body: fields(draft))
            }
        case .delete(let event):
            guard event.editable else { throw ScheduleError.forbidden }
            let tag = try await verify(event)
            _ = try await request(endpoint(path + [event.eventID]), method: "DELETE", tag: tag)
        case .respond(let event, let value):
            let actions = ["accepted": "accept", "tentative": "tentativelyAccept", "declined": "decline"]
            guard event.ownEmail == account.email, let action = actions[value] else { throw ScheduleError.invalid }
            let tag = try await verify(event)
            _ = try await request(endpoint(["events", event.eventID, action]), method: "POST",
                                  body: ["sendResponse": true], tag: tag)
        }
    }

    private func verify(_ event: ScheduleEvent) async throws -> String {
        guard let tag = event.etag else { throw ScheduleError.invalid }
        let remote = try await currentEvent(event.eventID, source: event.source)
        guard remote.etag == tag else { throw ScheduleError.stale }
        return tag
    }

    private func fields(_ draft: ScheduleDraft) throws -> Object {
        var data: Object = [:]
        let old = draft.original
        if old?.title != draft.title { data["subject"] = draft.title }
        if old?.location != draft.location { data["location"] = ["displayName": draft.location] }
        if old?.notes != draft.notes {
            // A text replacement would remove the service-owned meeting data.
            guard old?.meeting == nil else { throw ScheduleError.invalid }
            data["body"] = ["contentType": "text", "content": draft.notes]
        }
        let zone = TimeZone(identifier: draft.timeZone) ?? .current
        if draft.start != old?.start || draft.end != old?.end {
            data["start"] = stamp(draft.start, draft.allDay, zone)
            data["end"] = stamp(draft.end, draft.allDay, zone)
            data["isAllDay"] = draft.allDay
        }
        guard old == nil else { return data }
        data["transactionId"] = draft.id
        data["attendees"] = RecipientParsing.parse(draft.guests).map {
            ["emailAddress": ["address": $0], "type": "required"] as Object
        }
        if draft.addMeeting {
            data["isOnlineMeeting"] = true
            data["onlineMeetingProvider"] = "teamsForBusiness"
        }
        if !draft.repeats.isEmpty { data["recurrence"] = try recurrence(draft, zone) }
        return data
    }

    private func stamp(_ date: Date, _ allDay: Bool, _ zone: TimeZone) -> [String: String] {
        var calendar = Calendar.schedule
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let clock = allDay ? "00:00:00" : String(format: "%02d:%02d:%02d", parts.hour!, parts.minute!, parts.second!)
        let day = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        return ["dateTime": day + "T" + clock, "timeZone": zone.identifier]
    }

    private func recurrence(_ draft: ScheduleDraft, _ zone: TimeZone) throws -> Object {
        var calendar = Calendar.schedule
        calendar.timeZone = zone
        var pattern: Object = ["interval": 1]
        switch draft.repeats {
        case "DAILY": pattern["type"] = "daily"
        case "WEEKLY":
            let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            pattern["type"] = "weekly"
            pattern["daysOfWeek"] = [days[calendar.component(.weekday, from: draft.start) - 1]]
            pattern["firstDayOfWeek"] = "monday"
        case "MONTHLY", "YEARLY":
            let yearly = draft.repeats == "YEARLY"
            pattern["type"] = yearly ? "absoluteYearly" : "absoluteMonthly"
            pattern["dayOfMonth"] = calendar.component(.day, from: draft.start)
            if yearly { pattern["month"] = calendar.component(.month, from: draft.start) }
        default: throw ScheduleError.invalid
        }
        let day = String(stamp(draft.start, true, zone)["dateTime"]!.prefix(10))
        return ["pattern": pattern, "range": ["type": "noEnd", "startDate": day]]
    }
}
