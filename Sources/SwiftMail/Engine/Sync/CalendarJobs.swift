// SPDX-License-Identifier: MIT

import Foundation

struct CalendarJobs {
    struct Report: Sendable {
        var disconnected = false
        var error: String?
        var retry: SyncRetryReason?
    }
    typealias Work = @Sendable (String, DateInterval?, Bool) async throws -> Report
    var work: Work?
    var visible: DateInterval?
    var active = [String: (id: UUID, task: Task<Void, Never>)]()
    var waiting = [String: Bool]()
    var discovery = [String: Date]()
    var next = [String: Date]()
    var limited = [String: SyncRetry]()
    var reports = [String: Report]()
}

extension NativeSyncScheduler {
    func pollCalendars(_ accounts: [String], constrained: Bool) {
        guard calendarJobs.work != nil else { return }
        let now = Date()
        let delay: TimeInterval = calendarJobs.visible == nil || constrained ? 300 : 60
        for id in accounts where calendarJobs.active[id] == nil {
            guard (calendarJobs.next[id] ?? .distantPast) <= now else { continue }
            calendarJobs.next[id] = now.addingTimeInterval(delay)
            let discover = (calendarJobs.discovery[id] ?? .distantPast) <= now
            if discover { calendarJobs.discovery[id] = now.addingTimeInterval(900) }
            enqueueCalendar(id, discover: discover)
        }
    }

    func requestCalendar(_ accounts: [String], interval: DateInterval?, force: Bool) {
        calendarJobs.visible = interval
        guard let interval else { return }
        let primary = ScheduleWindow.primary(at: Date())
        for id in accounts {
            let due = calendarJobs.next[id] ?? .distantPast
            if force || due <= Date() || interval.start < primary.start || interval.end > primary.end {
                enqueueCalendar(id, discover: force)
            }
        }
    }

    func enqueueCalendar(_ id: String, discover: Bool) {
        guard calendarJobs.work != nil, shouldSync(accountID: id, targetAccountID: nil),
              (calendarJobs.limited[id]?.due ?? .distantPast) <= Date() else { return }
        calendarJobs.waiting[id] = discover || calendarJobs.waiting[id] == true
        startCalendarWork()
    }

    private func startCalendarWork() {
        guard let work = calendarJobs.work else { return }
        // Bound global calendar concurrency. Nothing in the mail path awaits these tasks.
        while calendarJobs.active.count < 3,
              let id = calendarJobs.waiting.keys.first(where: { calendarJobs.active[$0] == nil }) {
            let discover = calendarJobs.waiting.removeValue(forKey: id) ?? false
            let token = UUID()
            let interval = calendarJobs.visible
            let task = Task(priority: .utility) { [weak self] in
                var report = CalendarJobs.Report()
                do {
                    try Task.checkCancellation()
                    report = try await work(id, interval, discover)
                } catch ScheduleError.disconnected {
                    report.disconnected = true
                } catch {
                    report.retry = SyncRetry.transient(error)
                    report.error = (error as? ScheduleError ?? .unavailable).localizedDescription
                }
                await self?.calendarCompleted(id, token: token, report: report)
            }
            calendarJobs.active[id] = (token, task)
        }
    }

    private func calendarCompleted(_ id: String, token: UUID, report: CalendarJobs.Report) {
        guard calendarJobs.active[id]?.id == token else { return }
        calendarJobs.active[id] = nil
        calendarJobs.reports[id] = report
        calendarJobs.next[id] = Date().addingTimeInterval(calendarJobs.visible == nil ? 300 : 60)
        if let retry = report.retry {
            calendarJobs.limited[id, default: SyncRetry()].postpone(until: retry.deadline)
            calendarJobs.next[id] = calendarJobs.limited[id]?.due
            calendarJobs.waiting[id] = nil
        } else {
            calendarJobs.limited[id] = nil
        }
        startCalendarWork()
        Task { @MainActor in
            NotificationCenter.default.post(name: .calendarSnapshotChanged, object: nil)
        }
    }

    func cancelCalendar(_ id: String) {
        calendarJobs.waiting[id] = nil
        calendarJobs.active.removeValue(forKey: id)?.task.cancel()
        calendarJobs.reports[id] = nil
        calendarJobs.discovery[id] = nil
        calendarJobs.next[id] = nil
        calendarJobs.limited[id] = nil
    }

    func cancelCalendars() {
        for job in calendarJobs.active.values { job.task.cancel() }
        calendarJobs.active.removeAll()
        for id in calendarJobs.reports.keys where calendarJobs.reports[id]?.disconnected == false {
            calendarJobs.reports[id]?.error = "Offline. Showing the last saved calendar."
        }
        Task { @MainActor in
            NotificationCenter.default.post(name: .calendarSnapshotChanged, object: nil)
        }
        calendarJobs.waiting.removeAll()
        calendarJobs.next.removeAll()
    }

    func calendarReports() -> [String: CalendarJobs.Report] { calendarJobs.reports }
}
