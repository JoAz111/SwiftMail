// SPDX-License-Identifier: MIT

import Foundation

/// One account pass. Scheduling and retries belong to NativeSyncScheduler.
struct CalendarJob: Sendable {
    let storage: CalendarStorage
    let remote: any CalendarRemote
    let now: Date

    func run(account: String, visible: DateInterval?, discover: Bool) async throws -> CalendarJobs.Report {
        let existing = try await storage.snapshot([account], during: nil)
        let sources: [ScheduleSource]
        if discover || existing.sources.isEmpty {
            sources = try await remote.sources()
            try Task.checkCancellation()
            try await storage.replaceSources(sources, account: account)
        } else {
            sources = existing.sources
        }
        let visibleByID = UserDefaults.standard.dictionary(forKey: ScheduleStore.visibilityKey) as? [String: Bool]
        var report = CalendarJobs.Report()
        for var edit in existing.edits where edit.failure == nil {
            guard !sources.contains(where: { $0.id == edit.change.source.id && $0.writable }) else { continue }
            edit.failure = ScheduleError.forbidden.localizedDescription
            try await storage.update(edit)
        }
        for source in sources {
            try Task.checkCancellation()
            let edits = existing.edits.filter { $0.change.source.id == source.id && $0.failure == nil }
            guard (visibleByID?[ScheduleStore.key(source)] ?? source.selected) || !edits.isEmpty else { continue }
            do {
                let sent = source.writable ? try await push(edits) : []
                try await pull(source, windows: existing.windows[source.id] ?? [], visible: visible, sent: sent)
            } catch let error as ScheduleError where error != .disconnected {
                report.error = source.name + " · " + error.localizedDescription
            }
        }
        return report
    }

    private func push(_ edits: [ScheduleEdit]) async throws -> Set<UUID> {
        var sent = Set<UUID>()
        for var edit in edits {
            try Task.checkCancellation()
            do {
                var accepted = edit.accepted
                if !accepted && edit.dispatched { accepted = try await remote.reconcile(edit) }
                if !accepted {
                    edit.dispatched = true
                    try await storage.update(edit)
                    try await remote.apply(edit.change)
                }
                edit.accepted = true
                try await storage.update(edit)
                sent.insert(edit.id)
            } catch let error as ScheduleError where [.invalid, .stale, .forbidden].contains(error) {
                edit.failure = error.localizedDescription
                try await storage.update(edit)
            }
        }
        return sent
    }

    private func pull(_ source: ScheduleSource, windows: [ScheduleWindow],
                      visible: DateInterval?, sent: Set<UUID>) async throws {
        let main = ScheduleWindow.primary(at: now)
        let previous = windows.first { $0.interval == main && $0.covers(main) }
        let changes: CalendarBatch
        do {
            changes = try await remote.changes(in: source, during: main, cursor: previous?.cursor)
        } catch ProviderSyncError.expired {
            // The local edits and last readable window survive a failed replacement.
            changes = try await remote.changes(in: source, during: main, cursor: nil)
        }
        try Task.checkCancellation()
        let window = ScheduleWindow(interval: main, cursor: changes.cursor, refreshed: now, zone: TimeZone.current.identifier)
        try await storage.commit(changes, source: source, window: window, primary: true,
                                 acknowledged: window.covers(visible ?? main) ? sent : [])
        guard let visible, !window.covers(visible) else { return }
        let page = try await remote.changes(in: source, during: visible, cursor: nil)
        try Task.checkCancellation()
        let browse = ScheduleWindow(interval: visible, cursor: page.cursor, refreshed: now, zone: TimeZone.current.identifier)
        try await storage.commit(page, source: source, window: browse, primary: false, acknowledged: sent)
    }
}
