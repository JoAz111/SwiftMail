// SPDX-License-Identifier: MIT

import CoreData

/// The store belongs to MailPersistenceController. Each job uses a short-lived
/// private context and exchanges values only. A failed save rolls back its cursor.
struct CalendarStorage: Sendable {
    let db: MailPersistenceController

    private func perform<T: Sendable>(
        _ body: @Sendable @escaping (NSManagedObjectContext) throws -> T
    ) async throws -> T {
        let context = db.newBackgroundContext()
        return try await context.perform {
            context.mergePolicy = NSErrorMergePolicy
            let value = try body(context)
            if context.hasChanges { try context.save() }
            return value
        }
    }

    private func rows(_ table: String, accounts: [String], calendar: String? = nil,
                      interval: DateInterval? = nil, in context: NSManagedObjectContext) throws -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: table)
        var filters = [NSPredicate(format: "accountID IN %@", accounts)]
        if let calendar { filters.append(NSPredicate(format: "calendarID == %@", calendar)) }
        if let interval {
            filters.append(NSPredicate(format: "start < %@ AND end > %@", interval.end as NSDate, interval.start as NSDate))
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: filters)
        request.returnsObjectsAsFaults = false
        return try context.fetch(request)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ row: NSManagedObject) throws -> T {
        guard let data = row.value(forKey: "payload") as? Data else { throw ScheduleError.invalid }
        return try JSONDecoder().decode(type, from: data)
    }

    private func put<T: Encodable>(_ value: T, table: String, source: ScheduleSource, key: String,
                                   interval: DateInterval? = nil, replacing old: NSManagedObject? = nil,
                                   in context: NSManagedObjectContext) throws {
        let row = old ?? NSEntityDescription.insertNewObject(forEntityName: table, into: context)
        if old == nil {
            row.setValue(source.accountID, forKey: "accountID")
            row.setValue(source.calendarID, forKey: "calendarID")
            row.setValue(key, forKey: "key")
        }
        if let interval {
            row.setValue(interval.start, forKey: "start")
            row.setValue(interval.end, forKey: "end")
        }
        row.setValue(try JSONEncoder().encode(value), forKey: "payload")
    }

    func snapshot(_ accounts: [String], during interval: DateInterval?) async throws -> ScheduleSnapshot {
        guard !accounts.isEmpty else { return ScheduleSnapshot() }
        return try await perform { context in
            var result = ScheduleSnapshot()
            result.sources = try rows("ScheduleSource", accounts: accounts, in: context).map {
                try decode(ScheduleSource.self, $0)
            }.sorted { a, b in
                if a.primary != b.primary { return a.primary }
                return a.name == b.name ? a.id < b.id : a.name < b.name
            }
            let sources = Dictionary(uniqueKeysWithValues: result.sources.map { ($0.id, $0) })
            for row in try rows("ScheduleWindow", accounts: accounts, in: context) {
                guard let account = row.value(forKey: "accountID") as? String,
                      let calendar = row.value(forKey: "calendarID") as? String else { throw ScheduleError.invalid }
                result.windows[account + "\u{1f}" + calendar, default: []].append(try decode(ScheduleWindow.self, row))
            }
            result.edits = try rows("ScheduleEdit", accounts: accounts, in: context)
                .map { try decode(ScheduleEdit.self, $0) }.sorted { $0.created < $1.created }
            guard let interval else { return result }
            var events = [String: ScheduleEvent]()
            for row in try rows("ScheduleEntry", accounts: accounts, interval: interval, in: context) {
                var event = try decode(ScheduleEvent.self, row)
                guard let source = sources[event.source.id] else { continue }
                event.source = source
                events[event.id] = event
            }
            for edit in result.edits where edit.failure == nil {
                let source = edit.change.source
                events[source.id + "\u{1f}" + edit.key] = nil
                if let event = edit.overlay(), event.start < interval.end, event.end > interval.start {
                    events[event.id] = event
                }
            }
            result.events = events.values.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
            return result
        }
    }

    func replaceSources(_ sources: [ScheduleSource], account: String) async throws {
        guard sources.allSatisfy({ $0.accountID == account && !$0.calendarID.isEmpty }),
              Set(sources.map(\.id)).count == sources.count else { throw ScheduleError.invalid }
        try await perform { context in
            var active = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
            for row in try rows("ScheduleSource", accounts: [account], in: context) {
                let old = try decode(ScheduleSource.self, row)
                if let source = active.removeValue(forKey: old.id) {
                    if old != source {
                        try put(source, table: "ScheduleSource", source: source, key: "", replacing: row, in: context)
                    }
                    continue
                }
                context.delete(row)
                for table in ["ScheduleEntry", "ScheduleWindow"] {
                    try rows(table, accounts: [account], calendar: old.calendarID, in: context).forEach(context.delete)
                }
            }
            for source in active.values {
                try put(source, table: "ScheduleSource", source: source, key: "", in: context)
            }
        }
    }

    func commit(_ page: CalendarBatch, source: ScheduleSource, window: ScheduleWindow,
                primary: Bool, acknowledged: Set<UUID> = []) async throws {
        let slot = primary ? "main" : "browse"
        guard page.events.allSatisfy({ $0.source.id == source.id && $0.start < $0.end }),
              page.cursor == window.cursor else { throw ScheduleError.invalid }
        try await perform { context in
            func scoped(_ table: String) throws -> [NSManagedObject] {
                try rows(table, accounts: [source.accountID], calendar: source.calendarID, in: context)
            }
            let ranges = try scoped("ScheduleWindow")
            let existing = ranges.first { $0.value(forKey: "key") as? String == slot }
            var keep = [window.interval]
            for row in ranges where row != existing {
                keep.append(try decode(ScheduleWindow.self, row).interval)
            }
            let incoming = Dictionary(page.events.map { ($0.eventID, $0) }, uniquingKeysWith: { _, last in last })
            try merge(incoming, removed: page.removed, full: page.full, keep: keep, source: source, in: context)
            try put(window, table: "ScheduleWindow", source: source, key: slot,
                    interval: window.interval, replacing: existing, in: context)
            if !acknowledged.isEmpty {
                for row in try scoped("ScheduleEdit") {
                    let edit = try decode(ScheduleEdit.self, row)
                    if acknowledged.contains(edit.id) { context.delete(row) }
                }
            }
        }
    }

    private func merge(_ incoming: [String: ScheduleEvent], removed: Set<String>, full: Bool,
                       keep: [DateInterval], source: ScheduleSource, in context: NSManagedObjectContext) throws {
        var events = incoming.filter { _, event in
            keep.contains { $0.start < event.end && $0.end > event.start }
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: "ScheduleEntry")
        let scope = NSPredicate(format: "accountID == %@ AND calendarID == %@", source.accountID, source.calendarID)
        if full {
            request.predicate = scope
        } else {
            let keys = removed.union(incoming.keys)
            if keys.isEmpty { return }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                scope, NSPredicate(format: "key IN %@", Array(keys))
            ])
        }
        request.returnsObjectsAsFaults = false
        for row in try context.fetch(request) {
            guard let key = row.value(forKey: "key") as? String,
                  let start = row.value(forKey: "start") as? Date,
                  let end = row.value(forKey: "end") as? Date else { throw ScheduleError.invalid }
            if let event = events.removeValue(forKey: key) {
                if try decode(ScheduleEvent.self, row) != event {
                    try put(event, table: "ScheduleEntry", source: source, key: key,
                            interval: DateInterval(start: event.start, end: event.end), replacing: row, in: context)
                }
            } else if removed.contains(key) || incoming[key] != nil ||
                (full && start < keep[0].end && end > keep[0].start) ||
                !keep.contains(where: { start < $0.end && end > $0.start }) {
                context.delete(row)
            }
        }
        for (key, event) in events {
            try put(event, table: "ScheduleEntry", source: source, key: key,
                    interval: DateInterval(start: event.start, end: event.end), in: context)
        }
    }
}
extension CalendarStorage {
    // Insert and update are deliberately separate. A second drag must never
    // replace a request that is already on the wire.
    func enqueue(_ change: ScheduleChange) async throws {
        let source = change.source
        let edit = ScheduleEdit(id: UUID(), change: change, created: Date())
        try await perform { context in
            guard let row = try rows("ScheduleSource", accounts: [source.accountID],
                                     calendar: source.calendarID, in: context).first,
                  try decode(ScheduleSource.self, row).writable else { throw ScheduleError.forbidden }
            switch change {
            case .save(let draft):
                guard draft.valid, draft.original?.pending != true else { throw ScheduleError.invalid }
            case .respond(let event, _), .delete(let event):
                guard !event.pending else { throw ScheduleError.invalid }
            }
            try put(edit, table: "ScheduleEdit", source: source, key: edit.key, in: context)
        }
    }

    func update(_ edit: ScheduleEdit, discard: Bool = false) async throws {
        let source = edit.change.source
        try await perform { context in
            let edits = try rows("ScheduleEdit", accounts: [source.accountID], calendar: source.calendarID, in: context)
            guard let row = edits.first(where: { $0.value(forKey: "key") as? String == edit.key }),
                  try decode(ScheduleEdit.self, row).id == edit.id else { throw ScheduleError.stale }
            if discard {
                guard try decode(ScheduleEdit.self, row).failure != nil else { throw ScheduleError.invalid }
                context.delete(row)
            } else {
                try put(edit, table: "ScheduleEdit", source: source, key: edit.key, replacing: row, in: context)
            }
        }
    }
}
