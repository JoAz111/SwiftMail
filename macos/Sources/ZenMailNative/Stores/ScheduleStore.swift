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
    private static let visibilityKey = "zen.calendar.visibility"
    private var visibility: [String: Bool]
    private(set) var sources = [ScheduleSource]()
    private(set) var events = [ScheduleEvent]()
    private(set) var disconnected = Set<String>()
    private(set) var errors = [String: String]()
    private(set) var loading = false
    private(set) var saving = false
    private(set) var loaded = false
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

    private func key(_ source: ScheduleSource) -> String {
        // Calendar identifiers often contain an email address.
        Data(SHA256.hash(data: Data(source.id.utf8))).base64EncodedString()
    }

    func isVisible(_ source: ScheduleSource) -> Bool { visibility[key(source)] ?? source.selected }

    var visibleSources: [ScheduleSource] {
        // A shared calendar may be subscribed through several Google accounts.
        var seen = Set<String>()
        return sources.filter { isVisible($0) && seen.insert($0.calendarID).inserted }
    }

    func toggle(_ source: ScheduleSource) {
        visibility[key(source)] = !isVisible(source)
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
        saveError = nil
        search = ""
        searching = false
        refresh()
    }

    private static func message(_ error: Error) -> String {
        (error as? ScheduleError ?? .unavailable).localizedDescription
    }

    // Replace the window atomically. A slow response from an earlier month or
    // a removed account must never replace the active selection.
    func load(accountIDs: [String], discover: Bool) async {
        generation &+= 1
        let ticket = generation
        let window = interval
        loading = events.isEmpty
        defer { if generation == ticket { loading = false } }
        if discover || needsDiscovery || !loaded {
            var found = [ScheduleSource]()
            var missing = Set<String>()
            var failures = [String: String]()
            for id in accountIDs {
                do { found += try await provider.calendarSources(accountID: id) }
                catch ScheduleError.disconnected { missing.insert(id) }
                catch {
                    failures[id] = Self.message(error)
                    found += sources.filter { $0.accountID == id }
                }
                guard !Task.isCancelled, generation == ticket else { return }
            }
            sources = found
            disconnected = missing
            errors = failures
            needsDiscovery = !failures.isEmpty
            loaded = true
        }
        let visible = visibleSources
        var results = [ScheduleEvent]()
        var issues = errors.filter { accountIDs.contains($0.key) }
        // At most four calendars in flight, including their paginated reads.
        for start in stride(from: 0, to: visible.count, by: 4) {
            await withTaskGroup(of: (ScheduleSource, Result<[ScheduleEvent], Error>).self) { group in
                for source in visible[start..<min(visible.count, start + 4)] {
                    group.addTask { [provider] in
                        do { return (source, .success(try await provider.events(in: source, during: window))) }
                        catch { return (source, .failure(error)) }
                    }
                }
                for await (source, result) in group {
                    switch result {
                    case .success(let entries): results += entries
                    case .failure(let error):
                        issues[source.id] = "\(source.name) · \(Self.message(error))"
                        results += events.filter { $0.source.id == source.id && $0.start < window.end && $0.end > window.start }
                    }
                }
            }
            guard !Task.isCancelled, generation == ticket else { return }
        }
        guard !Task.isCancelled, generation == ticket, interval == window else { return }
        errors = issues
        var seen = Set<String>()
        events = results.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
            .filter { seen.insert($0.id).inserted }
        if let selected, !saving { self.selected = events.first { $0.id == selected.id } }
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
