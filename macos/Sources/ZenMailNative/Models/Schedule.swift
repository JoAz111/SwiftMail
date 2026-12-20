// SPDX-License-Identifier: MIT

import Foundation

extension Calendar {
    static var schedule: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.timeZone = .current
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }
}

struct ScheduleSource: Identifiable, Hashable, Sendable {
    let accountID: String
    let calendarID: String
    let name: String
    let color: String
    let primary: Bool
    let selected: Bool
    let writable: Bool
    var id: String { accountID + "\u{1f}" + calendarID }
}

struct ScheduleEvent: Identifiable, Equatable, Sendable {
    let source: ScheduleSource
    let eventID: String
    let etag: String?
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let recurring: Bool
    let editable: Bool
    let location: String
    let notes: String
    struct Guest: Equatable, Sendable {
        let email: String
        let name: String?
    }
    let guests: [Guest]
    let meeting: URL?
    let link: URL?
    let ownEmail: String?
    let response: String?
    var id: String { source.id + "\u{1f}" + eventID }
    var displayTitle: String { title.isEmpty ? "Busy" : title }
}

struct ScheduleDraft: Identifiable, Equatable, Sendable {
    // Reusing the insert ID makes a retry after an interrupted POST idempotent.
    let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    let original: ScheduleEvent?
    var source: ScheduleSource
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var location: String
    var notes: String
    var guests = ""
    var repeats = ""
    var addMeeting = false

    init(source: ScheduleSource, start: Date, end: Date, allDay: Bool = false, original: ScheduleEvent? = nil) {
        self.source = source
        self.original = original
        self.title = original?.title ?? ""
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = original?.location ?? ""
        self.notes = original?.notes ?? ""
    }

    var valid: Bool {
        source.writable && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        end > start && RecipientParsing.firstInvalid(in: guests) == nil
    }
}

enum ScheduleChange: Sendable {
    case save(ScheduleDraft)
    case delete(ScheduleEvent)
    case respond(ScheduleEvent, String)

    var source: ScheduleSource {
        switch self {
        case .save(let draft): draft.source
        case .delete(let event), .respond(let event, _): event.source
        }
    }
}

enum ScheduleError: LocalizedError {
    case disconnected, forbidden, stale, unavailable, invalid, tooManyEvents
    var errorDescription: String? {
        switch self {
        case .disconnected: "Connect Google Calendar for this account."
        case .forbidden: "Check Calendar API access in your Google Cloud project and your calendar permissions."
        case .stale: "This event changed on Google Calendar. Refresh and review it before saving again."
        case .unavailable: "Couldn’t reach Google Calendar. Check your connection and refresh."
        case .invalid: "Check the event times, guests and calendar permissions."
        case .tooManyEvents: "Too many events to show at once. Choose a shorter date range."
        }
    }
}

protocol ScheduleProvider: Sendable {
    func calendarSources(accountID: String) async throws -> [ScheduleSource]
    func events(in source: ScheduleSource, during interval: DateInterval) async throws -> [ScheduleEvent]
    func changeEvent(_ change: ScheduleChange) async throws
}
