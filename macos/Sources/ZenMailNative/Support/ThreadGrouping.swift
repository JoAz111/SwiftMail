// SPDX-License-Identifier: MIT

// Formats thread timestamps and groups ordered mailbox rows into Gmail-style date
// sections. It does not sort threads or read the wall clock implicitly when callers
// provide an explicit reference date.

import Foundation

/// Date presentation for the thread list: Gmail-style group buckets
/// ("Today", "Yesterday", "Jun 27") and per-row labels (time-of-day for
/// today and yesterday, short date otherwise). `now`/`calendar` are injectable
/// so tests don't depend on the wall clock.
enum ThreadDateLabel {
    static func recentBucket(for date: Date, now: Date, calendar: Calendar) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return nil
    }

    static func bucket(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        recentBucket(for: date, now: now, calendar: calendar) ?? shortDate(date, now: now, calendar: calendar)
    }

    static func rowLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if recentBucket(for: date, now: now, calendar: calendar) != nil {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return shortDate(date, now: now, calendar: calendar)
    }

    /// "Jun 27" within the current year, "Jun 27, 2024" for older mail.
    static func shortDate(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

extension MailThread {
    /// Compact label for the thread-list row ("2:14 PM" today or yesterday, "Jun 27" otherwise).
    var rowDateLabel: String {
        date.map { ThreadDateLabel.rowLabel(for: $0) } ?? dateLabel
    }

    /// Longer label for the reading pane header ("Jun 27, 2026 at 2:14 PM").
    var fullDateLabel: String {
        date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? dateLabel
    }
}

/// Groups threads into date sections, preserving list order. Threads with a
/// real timestamp bucket by day; ones without (preview data) fall back to
/// their display `dateLabel`.
enum ThreadGrouping {
    static func groups(
        _ threads: [MailThread],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [(bucket: String, threads: [MailThread])] {
        var order: [String] = []
        var map: [String: [MailThread]] = [:]
        for t in threads {
            let b = t.date.map { ThreadDateLabel.bucket(for: $0, now: now, calendar: calendar) } ?? t.dateLabel
            if map[b] == nil { order.append(b) }
            map[b, default: []].append(t)
        }
        return order.map { ($0, map[$0]!) }
    }
}
