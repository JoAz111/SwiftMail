// SPDX-License-Identifier: MIT

import Foundation

struct ScheduleWindow: Codable, Sendable, Equatable {
    let interval: DateInterval
    let cursor: String?
    let refreshed: Date
    let zone: String

    func covers(_ range: DateInterval) -> Bool {
        interval.start <= range.start && interval.end >= range.end && zone == TimeZone.current.identifier
    }

    static func primary(at now: Date) -> DateInterval {
        let cal = Calendar.schedule
        let start = cal.dateInterval(of: .weekOfYear, for: now)!.start
        return DateInterval(start: cal.date(byAdding: .weekOfYear, value: -4, to: start)!,
                            end: cal.date(byAdding: .weekOfYear, value: 12, to: start)!)
    }
}

struct CalendarBatch: Sendable {
    let events: [ScheduleEvent]
    let removed: Set<String>
    let cursor: String?
    let full: Bool
}

struct ScheduleSnapshot: Sendable {
    var sources = [ScheduleSource]()
    var events = [ScheduleEvent]()
    var windows = [String: [ScheduleWindow]]()
    var edits = [ScheduleEdit]()
    var disconnected = Set<String>()
    var errors = [String: String]()

}

protocol CalendarRemote: Sendable {
    func sources() async throws -> [ScheduleSource]
    func changes(in source: ScheduleSource, during interval: DateInterval, cursor: String?) async throws -> CalendarBatch
    func apply(_ change: ScheduleChange) async throws
    func reconcile(_ edit: ScheduleEdit) async throws -> Bool
}

struct ScheduleEdit: Codable, Sendable, Identifiable {
    let id: UUID
    let change: ScheduleChange
    let created: Date
    var failure: String?
    var dispatched = false
    var accepted = false

    var key: String {
        switch change {
        case .save(let draft): draft.original?.eventID ?? draft.id
        case .delete(let event), .respond(let event, _): event.eventID
        }
    }

    var title: String {
        switch change {
        case .save(let draft): draft.title
        case .delete(let event), .respond(let event, _): event.displayTitle
        }
    }

    func matches(_ current: ScheduleEvent) throws -> Bool {
        switch change {
        case .save(let draft):
            if draft.original == nil { return current.eventID == draft.id }
            if draft.title == current.title && draft.location == current.location &&
               draft.start == current.start && draft.end == current.end && draft.notes == current.notes { return true }
            guard draft.original?.etag == current.etag else { throw ScheduleError.stale }
        case .respond(let old, let reply):
            if current.response == reply { return true }
            guard old.etag == current.etag else { throw ScheduleError.stale }
        case .delete(let old):
            guard old.etag == current.etag else { throw ScheduleError.stale }
        }
        return false
    }

    func overlay() -> ScheduleEvent? {
        switch change {
        case .delete: return nil
        case .respond(var event, let response):
            event.response = response
            event.pending = true
            return event
        case .save(let draft):
            let old = draft.original
            return ScheduleEvent(source: draft.source, eventID: key, etag: old?.etag, title: draft.title,
                start: draft.start, end: draft.end, allDay: draft.allDay, recurring: old?.recurring ?? !draft.repeats.isEmpty,
                editable: false, location: draft.location, notes: draft.notes, guests: old?.guests ?? [],
                meeting: old?.meeting, link: old?.link, ownEmail: nil, response: nil, pending: true)
        }
    }
}

enum ProviderSyncError: Error {
    case expired, missing
    case throttled(TimeInterval)
}

extension GmailHTTPResponse {
    var retryDelay: TimeInterval {
        let value = headers.first { $0.key.lowercased() == "retry-after" }?.value
        return max(1, value.flatMap(Double.init) ?? 60)
    }
}

extension Notification.Name {
    static let calendarSnapshotChanged = Notification.Name("SwiftMail.calendarSnapshotChanged")
}
