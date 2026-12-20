// SPDX-License-Identifier: MIT
//
// This file provides shared Thread List Projection helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation
import OSLog
import Synchronization

/// Immutable values needed to draw one mailbox row. Expensive formatting and
/// collection shaping happen only when the thread window changes, never when
/// SwiftUI reevaluates a row during scrolling, hover, or selection.
struct ThreadListRowPresentation: Identifiable, Equatable, Sendable {
    struct UserLabel: Identifiable, Equatable, Sendable {
        let id: GmailLabel.ID
        let name: String
        let colorHex: String?
    }

    let thread: MailThread
    let senderSummary: String
    let dateLabel: String
    let hasAttachments: Bool
    let userLabelPills: [UserLabel]
    let additionalUserLabelCount: Int
    let accessibilityLabel: String
    let accessibilityValue: String

    var id: MailThread.ID { thread.id }

    init(
        thread: MailThread,
        now: Date = Date(),
        calendar: Calendar = .current,
        userLabelByID: [GmailLabel.ID: UserLabel] = [:],
        userLabelRankByID: [GmailLabel.ID: Int] = [:]
    ) {
        self.init(
            thread: thread,
            dateLabel: thread.date.map {
                ThreadDateLabel.rowLabel(for: $0, now: now, calendar: calendar)
            } ?? thread.dateLabel,
            userLabelByID: userLabelByID,
            userLabelRankByID: userLabelRankByID
        )
    }

    /// Builds a row around an already formatted date label, so the projector
    /// can serve labels from its per-day cache.
    init(
        thread: MailThread,
        dateLabel: String,
        userLabelByID: [GmailLabel.ID: UserLabel],
        userLabelRankByID: [GmailLabel.ID: Int]
    ) {
        self.thread = thread
        let fullSenderSummary = thread.senderSummary
        let latestSenderIsLikelyPerson = SenderIdentityHeuristics.isLikelyPerson(
            name: thread.sender,
            email: thread.senderEmail
        )
        let preservedSenderNames = latestSenderIsLikelyPerson ? [] : [thread.sender]
        if thread.participantNames.isEmpty {
            senderSummary = fullSenderSummary
        } else {
            let names = ThreadParticipantSummary.compactNames(
                from: thread.participantNames,
                preservingFullNames: Set(preservedSenderNames)
            )
            if names.count > 3, let first = names.first, let last = names.last {
                senderSummary = "\(first) … \(last)"
            } else {
                senderSummary = names.joined(separator: ", ")
            }
        }
        self.dateLabel = dateLabel
        hasAttachments = !thread.attachmentNames.isEmpty

        var seenLabelIDs = Set<GmailLabel.ID>()
        let appliedUserLabels = thread.labelIDs
            .compactMap { labelID -> UserLabel? in
                guard seenLabelIDs.insert(labelID).inserted else { return nil }
                return userLabelByID[labelID]
            }
            .sorted {
                userLabelRankByID[$0.id, default: .max]
                    < userLabelRankByID[$1.id, default: .max]
            }
        userLabelPills = Array(appliedUserLabels.prefix(2))
        additionalUserLabelCount = max(0, appliedUserLabels.count - userLabelPills.count)

        accessibilityLabel = thread.subject.isEmpty
            ? fullSenderSummary
            : "\(fullSenderSummary), \(thread.subject)"
        var values = [thread.isUnread ? "Unread" : "Read"]
        if thread.messageCount > 1 { values.append("\(thread.messageCount) messages") }
        if !appliedUserLabels.isEmpty {
            values.append("Labels: \(appliedUserLabels.map(\.name).joined(separator: ", "))")
        }
        if !thread.attachmentNames.isEmpty {
            values.append("\(thread.attachmentNames.count) attachments")
        }
        if !dateLabel.isEmpty { values.append(dateLabel) }
        accessibilityValue = values.joined(separator: ", ")
    }
}

struct ThreadListSection: Identifiable, Equatable, Sendable {
    let bucket: String
    fileprivate(set) var rows: [ThreadListRowPresentation]

    var id: String { bucket }
}

struct ThreadListRows: Equatable, Sendable {
    static let empty = ThreadListRows(entries: [])

    private(set) var sections: [ThreadListSection]
    private(set) var threads: [MailThread]
    private(set) var ids: [MailThread.ID]
    /// Flat rows and their date buckets, parallel to `threads`. Category tabs
    /// and one-row patches reuse these values instead of rebuilding rows.
    fileprivate private(set) var rows: [ThreadListRowPresentation]
    fileprivate private(set) var buckets: [String]
    /// True when every bucket's rows are adjacent (never A, B, A). Only then
    /// can a row be spliced into its section without re-deriving section order.
    fileprivate private(set) var isContiguous: Bool

    /// Groups ordered rows into sections by first bucket appearance.
    fileprivate init(entries: [(bucket: String, row: ThreadListRowPresentation)]) {
        var bucketOrder: [String] = []
        var rowsByBucket: [String: [ThreadListRowPresentation]] = [:]
        var contiguous = true
        var previousBucket: String?
        for (bucket, row) in entries {
            if rowsByBucket[bucket] == nil {
                bucketOrder.append(bucket)
            } else if bucket != previousBucket {
                contiguous = false
            }
            rowsByBucket[bucket, default: []].append(row)
            previousBucket = bucket
        }
        sections = bucketOrder.map {
            ThreadListSection(bucket: $0, rows: rowsByBucket[$0] ?? [])
        }
        rows = entries.map(\.row)
        buckets = entries.map(\.bucket)
        threads = rows.map(\.thread)
        ids = rows.map(\.id)
        isContiguous = contiguous
    }

    /// The rows whose presented categories include `category`, in list order.
    fileprivate func filtered(category: String) -> ThreadListRows {
        ThreadListRows(entries: zip(buckets, rows).compactMap { bucket, row in
            row.thread.categories.contains(category) ? (bucket, row) : nil
        })
    }

    fileprivate func sectionIndex(of bucket: String) -> Int? {
        sections.firstIndex { $0.bucket == bucket }
    }

    /// Replaces the row at `index` with one in the same bucket.
    fileprivate mutating func replace(at index: Int, with row: ThreadListRowPresentation) -> Bool {
        guard let section = sectionIndex(of: buckets[index]),
              let position = sections[section].rows.firstIndex(where: { $0.id == ids[index] })
        else { return false }
        sections[section].rows[position] = row
        rows[index] = row
        threads[index] = row.thread
        ids[index] = row.id
        return true
    }

    /// Removes the row at `index`; removal keeps a contiguous list contiguous.
    fileprivate mutating func remove(at index: Int) -> Bool {
        guard isContiguous,
              let section = sectionIndex(of: buckets[index]),
              let position = sections[section].rows.firstIndex(where: { $0.id == ids[index] })
        else { return false }
        sections[section].rows.remove(at: position)
        if sections[section].rows.isEmpty { sections.remove(at: section) }
        rows.remove(at: index)
        buckets.remove(at: index)
        threads.remove(at: index)
        ids.remove(at: index)
        return true
    }

    /// Inserts a row at `index` when the result stays contiguous: next to a
    /// row of the same bucket, or as a new section between two different ones.
    fileprivate mutating func insert(
        _ row: ThreadListRowPresentation,
        bucket: String,
        at index: Int
    ) -> Bool {
        guard isContiguous else { return false }
        let previousBucket = index > 0 ? buckets[index - 1] : nil
        let nextBucket = index < buckets.count ? buckets[index] : nil
        if previousBucket == bucket || nextBucket == bucket {
            let neighborID = previousBucket == bucket ? ids[index - 1] : ids[index]
            guard let section = sectionIndex(of: bucket),
                  let neighbor = sections[section].rows.firstIndex(where: { $0.id == neighborID })
            else { return false }
            sections[section].rows.insert(row, at: previousBucket == bucket ? neighbor + 1 : neighbor)
        } else {
            guard previousBucket != nextBucket || previousBucket == nil,
                  sectionIndex(of: bucket) == nil
            else { return false }
            let section = previousBucket.flatMap(sectionIndex(of:)).map { $0 + 1 } ?? 0
            sections.insert(ThreadListSection(bucket: bucket, rows: [row]), at: section)
        }
        rows.insert(row, at: index)
        buckets.insert(bucket, at: index)
        threads.insert(row.thread, at: index)
        ids.insert(row.id, at: index)
        return true
    }
}

/// Cached list shape for one bounded mailbox window. Inbox category variants
/// reuse the window's rows and are grouped only when a tab first asks.
struct ThreadListProjection: Equatable, Sendable {
    static let empty = ThreadListProjection(threads: [])

    fileprivate(set) var counts: [String: Int]
    let tabs: [String]
    fileprivate(set) var allRows: ThreadListRows
    fileprivate(set) var leadingPrefetchIdentity: String
    /// Inputs that make a previous projection's rows reusable.
    fileprivate let splitInbox: SplitInboxSettings
    fileprivate let rowContext: ThreadListRowContext
    fileprivate var categoryRows = LazyCategoryRows()

    init(
        threads: [MailThread],
        splitInbox: SplitInboxSettings = SplitInboxSettings(),
        userLabels: [GmailLabel] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        var projector = ThreadListProjector()
        self = projector.project(
            threads,
            splitInbox: splitInbox,
            userLabels: userLabels,
            now: now,
            calendar: calendar
        )
    }

    fileprivate init(
        allRows: ThreadListRows,
        tabs: [String],
        splitInbox: SplitInboxSettings,
        rowContext: ThreadListRowContext
    ) {
        self.allRows = allRows
        self.tabs = tabs
        self.splitInbox = splitInbox
        self.rowContext = rowContext
        counts = CategoryMapper.counts(for: allRows.threads)
        leadingPrefetchIdentity = Self.leadingPrefetchIdentity(allRows.ids)
    }

    fileprivate static func leadingPrefetchIdentity(_ ids: [MailThread.ID]) -> String {
        ids.prefix(24).joined(separator: "|")
    }

    /// The published list shape; the lazy tab cache is derived from `allRows`.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.counts == rhs.counts
            && lhs.tabs == rhs.tabs
            && lhs.allRows == rhs.allRows
            && lhs.leadingPrefetchIdentity == rhs.leadingPrefetchIdentity
    }

    func rows(mailbox: Mailbox, activeCategory: String) -> ThreadListRows {
        guard mailbox == .inbox, !tabs.isEmpty else {
            return allRows
        }
        guard tabs.contains(activeCategory) else { return .empty }
        return categoryRows.rows(for: activeCategory) { allRows.filtered(category: $0) }
    }
}

/// Category tab rows grouped on first read. The box is shared by copies of
/// one projection and replaced whenever the projection changes, so a read
/// during a SwiftUI body never mutates observed state.
private final class LazyCategoryStorage: Sendable {
    let rows = Mutex<[String: ThreadListRows]>([:])
}

private struct LazyCategoryRows: Sendable {
    private let storage = LazyCategoryStorage()

    func rows(for category: String, build: (String) -> ThreadListRows) -> ThreadListRows {
        if let cached = storage.rows.withLock({ $0[category] }) { return cached }
        let built = build(category)
        storage.rows.withLock { $0[category] = built }
        return built
    }
}

/// Row inputs other than the thread itself. A row memoized under one context
/// is reused only under an equal context.
private struct ThreadListRowContext: Equatable, Sendable {
    let dates: ThreadDateLabelCache.Context?
    let userLabels: [ThreadListRowPresentation.UserLabel]
}

/// Builds `ThreadListProjection`s and keeps what makes the next one cheap: the
/// per-day date-label cache and the previous projection's rows. A one-row
/// change (read, star, archive, undo) splices one row; any other change
/// rebuilds the list shape but reuses every row whose thread is unchanged.
struct ThreadListProjector: Sendable {
    private static let signposter = OSSignposter(
        subsystem: "app.zenmail.native",
        category: "interaction"
    )

    private var dateLabels = ThreadDateLabelCache()
    private let rowBuildObserver: (@Sendable () -> Void)?

    /// - Parameter rowBuildObserver: Test seam called once per row built.
    init(rowBuildObserver: (@Sendable () -> Void)? = nil) {
        self.rowBuildObserver = rowBuildObserver
    }

    /// Projects `threads`, patching `previous` when it was built from
    /// `previousThreads` under the same settings.
    ///
    /// - Parameters:
    ///   - threads: Newest-to-oldest bounded window.
    ///   - previousThreads: The window `previous` was projected from.
    ///   - previous: The currently published projection.
    /// - Returns: A projection equal to a full rebuild of `threads`.
    mutating func project(
        _ threads: [MailThread],
        replacing previousThreads: [MailThread]? = nil,
        previous: ThreadListProjection? = nil,
        splitInbox: SplitInboxSettings = SplitInboxSettings(),
        userLabels: [GmailLabel] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ThreadListProjection {
        let interval = Self.signposter.beginInterval("list.projection")
        defer { Self.signposter.endInterval("list.projection", interval) }

        let labels = UserLabelLookup(userLabels)
        let context = ThreadListRowContext(
            dates: dateLabels.prepare(now: now, calendar: calendar),
            userLabels: labels.ordered
        )
        let reusable = previous.flatMap { $0.rowContext == context ? $0 : nil }
        if let reusable,
           let previousThreads,
           reusable.splitInbox == splitInbox,
           let patched = patch(reusable, from: previousThreads, to: threads, labels: labels) {
            return patched
        }

        let memo = reusable.map {
            Dictionary($0.allRows.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        let entries = threads.map { thread in
            entry(for: thread, splitInbox: splitInbox, labels: labels, memo: memo)
        }
        return ThreadListProjection(
            allRows: ThreadListRows(entries: entries),
            tabs: CategoryMapper.tabs(for: splitInbox),
            splitInbox: splitInbox,
            rowContext: context
        )
    }

    /// Applies a single replace/remove/insert to `previous`, or returns nil
    /// when the change is anything else (the caller rebuilds instead).
    private mutating func patch(
        _ previous: ThreadListProjection,
        from old: [MailThread],
        to new: [MailThread],
        labels: UserLabelLookup
    ) -> ThreadListProjection? {
        guard previous.allRows.ids.count == old.count else { return nil }
        var rows = previous.allRows
        var counts = previous.counts
        let shared = min(old.count, new.count)
        let firstDifference = (0 ..< shared).first { old[$0] != new[$0] } ?? shared

        switch new.count - old.count {
        case 0:
            guard firstDifference < new.count else { return previous }
            let index = firstDifference
            guard new[index].id == old[index].id,
                  old[(index + 1)...].elementsEqual(new[(index + 1)...]),
                  rows.ids[index] == old[index].id
            else { return nil }
            let replaced = rows.rows[index]
            let entry = entry(
                for: new[index],
                splitInbox: previous.splitInbox,
                labels: labels,
                memo: [replaced.id: replaced]
            )
            guard entry.bucket == rows.buckets[index],
                  rows.replace(at: index, with: entry.row)
            else { return nil }
            Self.adjust(&counts, removing: replaced.thread, adding: entry.row.thread)
        case -1:
            let index = firstDifference
            guard old[(index + 1)...].elementsEqual(new[index...]),
                  rows.ids[index] == old[index].id
            else { return nil }
            let removed = rows.rows[index]
            guard rows.remove(at: index) else { return nil }
            Self.adjust(&counts, removing: removed.thread, adding: nil)
        case 1:
            let index = firstDifference
            guard old[index...].elementsEqual(new[(index + 1)...]) else { return nil }
            let entry = entry(for: new[index], splitInbox: previous.splitInbox, labels: labels, memo: [:])
            guard rows.insert(entry.row, bucket: entry.bucket, at: index) else { return nil }
            Self.adjust(&counts, removing: nil, adding: entry.row.thread)
        default:
            return nil
        }

        var patched = previous
        patched.allRows = rows
        patched.counts = counts
        patched.leadingPrefetchIdentity = ThreadListProjection.leadingPrefetchIdentity(rows.ids)
        patched.categoryRows = LazyCategoryRows()
        return patched
    }

    /// Mirrors `CategoryMapper.counts`, which counts each thread's first category.
    private static func adjust(_ counts: inout [String: Int], removing: MailThread?, adding: MailThread?) {
        if let category = removing?.categories.first {
            let remaining = (counts[category] ?? 0) - 1
            counts[category] = remaining > 0 ? remaining : nil
        }
        if let category = adding?.categories.first {
            counts[category, default: 0] += 1
        }
    }

    /// The presented row for `thread`, reusing a memoized row built from an
    /// identical presented thread.
    private mutating func entry(
        for thread: MailThread,
        splitInbox: SplitInboxSettings,
        labels: UserLabelLookup,
        memo: [MailThread.ID: ThreadListRowPresentation]
    ) -> (bucket: String, row: ThreadListRowPresentation) {
        var presented = thread
        presented.categories = CategoryMapper.displayCategories(
            labels: thread.labelIDs,
            existingCategories: thread.categories,
            aiCategory: thread.smartCategory,
            splitInbox: splitInbox
        )
        let dateLabels = presented.date.map { self.dateLabels.labels(for: $0) }
        let bucket = dateLabels?.bucket ?? presented.dateLabel
        if let memoized = memo[presented.id], memoized.thread == presented {
            return (bucket, memoized)
        }
        rowBuildObserver?()
        let row = ThreadListRowPresentation(
            thread: presented,
            dateLabel: dateLabels?.row ?? presented.dateLabel,
            userLabelByID: labels.byID,
            userLabelRankByID: labels.rankByID
        )
        return (bucket, row)
    }
}

/// Custom-label presentation keyed for row building, first occurrence wins.
private struct UserLabelLookup {
    var ordered: [ThreadListRowPresentation.UserLabel] = []
    var byID: [GmailLabel.ID: ThreadListRowPresentation.UserLabel] = [:]
    var rankByID: [GmailLabel.ID: Int] = [:]

    init(_ labels: [GmailLabel]) {
        for (rank, label) in labels.enumerated() where byID[label.id] == nil {
            let presented = ThreadListRowPresentation.UserLabel(
                id: label.id,
                name: label.name,
                colorHex: label.colorHex
            )
            ordered.append(presented)
            byID[label.id] = presented
            rankByID[label.id] = rank
        }
    }
}

/// Memoized `ThreadDateLabel` output. Row labels only change with the day
/// (today vs. earlier, current year), the locale, the time zone, or the
/// calendar, so one formatted value serves every thread in the same minute
/// (today and yesterday) or day (earlier dates) until one of those changes.
struct ThreadDateLabelCache: Sendable {
    struct Labels: Equatable, Sendable {
        let bucket: String
        let row: String
    }

    /// Everything the cached strings depend on besides the date itself.
    struct Context: Equatable, Sendable {
        fileprivate let todayStart: Date
        fileprivate let calendar: Calendar
        fileprivate let locale: Locale
        fileprivate let timeZone: TimeZone
        fileprivate let formattingCalendar: Calendar
    }

    /// Earlier-day labels depend on the day in both the grouping calendar and
    /// the formatter's (current) calendar; they match in production.
    private struct DayKey: Hashable {
        let dayStart: Date
        let formattingDayStart: Date
    }

    private static let entryLimit = 4_096
    private var context: Context?
    private var now = Date()
    private var labelsByMinute: [Int64: Labels] = [:]
    private var labelsByDay: [DayKey: Labels] = [:]

    /// Starts a projection pass, discarding every entry when the day, locale,
    /// time zone, or calendar changed since the last pass.
    @discardableResult
    mutating func prepare(now: Date, calendar: Calendar) -> Context {
        let current = Context(
            todayStart: calendar.startOfDay(for: now),
            calendar: calendar,
            locale: .current,
            timeZone: .current,
            formattingCalendar: .current
        )
        if current != context || labelsByMinute.count > Self.entryLimit {
            labelsByMinute.removeAll(keepingCapacity: true)
            labelsByDay.removeAll(keepingCapacity: true)
            context = current
        }
        self.now = now
        return current
    }

    mutating func labels(for date: Date) -> Labels {
        let minute = Int64((date.timeIntervalSinceReferenceDate / 60).rounded(.down))
        if let cached = labelsByMinute[minute] { return cached }
        let calendar = context?.calendar ?? .current
        let labels: Labels
        if let recent = ThreadDateLabel.recentBucket(for: date, now: now, calendar: calendar) {
            labels = Labels(bucket: recent, row: date.formatted(date: .omitted, time: .shortened))
        } else {
            let key = DayKey(
                dayStart: calendar.startOfDay(for: date),
                formattingDayStart: (context?.formattingCalendar ?? .current).startOfDay(for: date)
            )
            if let cached = labelsByDay[key] {
                labels = cached
            } else {
                let shortDate = ThreadDateLabel.shortDate(date, now: now, calendar: calendar)
                labels = Labels(bucket: shortDate, row: shortDate)
                labelsByDay[key] = labels
            }
        }
        labelsByMinute[minute] = labels
        return labels
    }
}
