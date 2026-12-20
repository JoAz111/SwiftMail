// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import Observation

enum ScheduleMode: String, CaseIterable {
    case day = "Day", week = "Week", month = "Month", agenda = "Agenda"
}

extension Calendar {
    func scheduleDays(from first: Date, count: Int) -> [Date] {
        (0..<count).compactMap { date(byAdding: .day, value: $0, to: first) }
    }

    func monthDays(_ date: Date) -> [Date] {
        let month = dateInterval(of: .month, for: date)!
        let first = dateInterval(of: .weekOfYear, for: month.start)!.start
        let days = dateComponents([.day], from: first, to: month.end).day!
        return scheduleDays(from: first, count: days > 35 ? 42 : 35)
    }
}

@MainActor @Observable
final class ScheduleStore {
    private let provider: any ScheduleProvider
    private let defaults: UserDefaults?
    nonisolated static let visibilityKey = "swiftmail.calendar.visibility"
    private var visibility: [String: Bool]
    private(set) var sources = [ScheduleSource]()
    private(set) var events = [ScheduleEvent]()
    private(set) var disconnected = Set<String>()
    private(set) var errors = [String: String]()
    private(set) var loading = false
    private(set) var saving = false
    private(set) var loaded = false
    private(set) var pending = [ScheduleEdit]()
    private(set) var incomplete = false
    private(set) var lastRefresh: Date?
    private(set) var revision = 0
    @ObservationIgnored private var generation = 0
    var preferredAccountID: String?
    private let clock: () -> Date
    var now: Date { clock() }
    private(set) var revealToday = 0
    var date: Date
    var mode = ScheduleMode.week
    var selected: ScheduleEvent?
    var draft: ScheduleDraft?
    var saveError: String?
    var search = ""
    var searching = false

    init(provider: any ScheduleProvider, defaults: UserDefaults? = .standard, clock: @escaping () -> Date = { .now }) {
        self.clock = clock
        self.date = clock()
        self.provider = provider
        self.defaults = defaults
        visibility = defaults?.dictionary(forKey: Self.visibilityKey) as? [String: Bool] ?? [:]
    }

    var days: [Date] {
        let cal = Calendar.schedule
        switch mode {
        case .day: return [cal.startOfDay(for: date)]
        case .week: return cal.scheduleDays(from: cal.dateInterval(of: .weekOfYear, for: date)!.start, count: 7)
        case .month: return cal.monthDays(date)
        case .agenda: return cal.scheduleDays(from: cal.startOfDay(for: date), count: 30)
        }
    }

    func events(on day: Date, calendar: Calendar, from entries: [ScheduleEvent]? = nil) -> [ScheduleEvent] {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        return (entries ?? events).filter { $0.start < tomorrow && $0.end > day }
    }

    var interval: DateInterval {
        let dates = days
        return DateInterval(start: dates[0], end: Calendar.schedule.date(byAdding: .day, value: 1, to: dates.last!)!)
    }

    func today() {
        date = now
        revealToday &+= 1
    }

    func open(_ event: ScheduleEvent) {
        saveError = nil
        selected = event
    }

    func step(_ delta: Int) {
        let unit: Calendar.Component = mode == .month ? .month : mode == .week ? .weekOfYear : .day
        date = Calendar.schedule.date(byAdding: unit, value: mode == .agenda ? 30 * delta : delta, to: date) ?? date
    }

    nonisolated static func key(_ source: ScheduleSource) -> String {
        // Calendar identifiers often contain an email address.
        Data(SHA256.hash(data: Data(source.id.utf8))).base64EncodedString()
    }

    func isVisible(_ source: ScheduleSource) -> Bool { visibility[Self.key(source)] ?? source.selected }

    var visibleSources: [ScheduleSource] {
        // Collapse identical read-only subscriptions only. Preserve editing identity.
        var seen = Set<String>()
        return sources.filter {
            let key = $0.writable || $0.primary || $0.accountID.hasPrefix("ms:") ? $0.id : $0.calendarID
            return isVisible($0) && seen.insert(key).inserted
        }
    }

    func toggle(_ source: ScheduleSource) {
        visibility[Self.key(source)] = !isVisible(source)
        defaults?.set(visibility, forKey: Self.visibilityKey)
        if !isVisible(source) { events.removeAll { $0.source.id == source.id } }
        revision &+= 1
    }

    @ObservationIgnored private var needsDiscovery = true
    func refresh() {
        needsDiscovery = true
        revision &+= 1
    }

    var presenting: Bool { draft != nil || selected != nil }

    func dismiss() {
        guard !saving else { return }
        draft = nil
        selected = nil
        saveError = nil
    }

    func reset() {
        generation &+= 1
        events = []
        sources = []
        disconnected = []
        errors = [:]
        selected = nil
        draft = nil
        loading = false
        loaded = false
        pending = []
        incomplete = false
        lastRefresh = nil
        saveError = nil
        search = ""
        searching = false
        refresh()
    }

    private static func message(_ error: Error) -> String {
        (error as? ScheduleError ?? .unavailable).localizedDescription
    }

    func load(accountIDs: [String], discover: Bool, localOnly: Bool = false) async {
        generation &+= 1
        let ticket = generation
        let window = interval
        loading = events.isEmpty
        defer { if generation == ticket { loading = false } }
        do {
            let cached = try await provider.scheduleSnapshot(accounts: accountIDs, during: window)
            guard !Task.isCancelled, ticket == generation, interval == window else { return }
            sources = cached.sources
            disconnected = cached.disconnected
            errors = cached.errors
            pending = cached.edits
            let visible = Set(visibleSources.map(\.id))
            let ranges = visible.compactMap { cached.windows[$0]?.first { $0.covers(window) } }
            let known = Set(sources.map(\.accountID)).union(disconnected)
            incomplete = ranges.count != visible.count || !Set(accountIDs).isSubset(of: known)
            lastRefresh = ranges.map(\.refreshed).min()
            let entries = cached.events.filter { visible.contains($0.source.id) }
            if entries != events { events = entries }
            if let selected, !saving { self.selected = events.first { $0.id == selected.id } }
            loaded = !sources.isEmpty || !errors.isEmpty || disconnected.count == accountIDs.count
            guard !localOnly else { return }
            let force = discover || needsDiscovery || incomplete
            needsDiscovery = false
            await provider.requestSchedule(accounts: accountIDs, during: window, force: force)
        } catch {
            guard ticket == generation else { return }
            errors = ["local": "Couldn’t read the local calendar. Refresh to try again."]
        }
    }

    func leaveCalendar() async {
        await provider.requestSchedule(accounts: [], during: nil, force: false)
    }

    func discard(_ edit: ScheduleEdit) async {
        do {
            try await provider.discardScheduleEdit(edit)
            revision &+= 1
        } catch { errors[edit.change.source.id] = Self.message(error) }
    }

    var writable: [ScheduleSource] { sources.filter(\.writable) }

    func create(at time: Date? = nil, until: Date? = nil, allDay: Bool = false) {
        let available = writable.filter(isVisible)
        guard let source = available.first(where: { $0.primary && $0.accountID == preferredAccountID })
                ?? available.first(where: \.primary) ?? available.first ?? writable.first else { return }
        let cal = Calendar.schedule
        let nextHour = cal.dateInterval(of: .hour, for: now)?.end
        let morning = cal.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
        let start = time ?? (cal.isDate(date, inSameDayAs: now) ? max(morning, nextHour ?? morning) : morning)
        let end = until ?? cal.date(byAdding: allDay ? .day : .hour, value: 1, to: start)!
        saveError = nil
        draft = ScheduleDraft(source: source, start: start, end: end, allDay: allDay)
    }

    // A mail subject can be sensitive. Start only on that mailbox's own
    // primary calendar and never copy recipients or the message body.
    func prepareFromMail(subject: String, accountID: String) {
        guard !presenting, let source = sources.first(where: {
            $0.accountID == accountID && $0.primary && $0.writable
        }) else { return }
        date = now
        create()
        draft?.source = source
        draft?.title = subject
    }

    func edit(_ event: ScheduleEvent, movingTo start: Date? = nil) {
        guard event.editable else { return }
        let next = start ?? event.start
        saveError = nil
        selected = nil
        draft = ScheduleDraft(source: event.source, start: next,
                              end: next.addingTimeInterval(event.end.timeIntervalSince(event.start)),
                              allDay: event.allDay, original: event)
    }

    func submit(_ change: ScheduleChange) async {
        guard !saving else { return }
        guard sources.contains(where: { $0.id == change.source.id && $0.writable }) else {
            saveError = ScheduleError.forbidden.localizedDescription
            return
        }
        saving = true
        saveError = nil
        defer { saving = false }
        do {
            try await provider.changeEvent(change)
            guard sources.contains(where: { $0.id == change.source.id }) else { return }
            if case .save(let item) = change {
                if !isVisible(item.source) { toggle(item.source) }
                date = item.start
            }
            draft = nil
            selected = nil
            revision &+= 1
        } catch {
            saveError = Self.message(error)
        }
    }
}
