// SPDX-License-Identifier: MIT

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
    var rows: [ThreadListRowPresentation]

    var id: String { bucket }
}

struct ThreadListRows: Equatable, Sendable {
    static let empty = ThreadListRows(entries: [])

    private(set) var sections: [ThreadListSection]
    var threads: [MailThread]
    var ids: [MailThread.ID]
    /// Flat rows and their date buckets, parallel to `threads`. Category tabs
    /// and one-row patches reuse these values instead of rebuilding rows.
    private(set) var rows: [ThreadListRowPresentation]
    private(set) var buckets: [String]
    /// True when every bucket's rows are adjacent (never A, B, A). Only then
    /// can a row be spliced into its section without re-deriving section order.
    private(set) var isContiguous: Bool

    /// Groups ordered rows into sections by first bucket appearance.
    init(entries: [(bucket: String, row: ThreadListRowPresentation)]) {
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
    mutating func replace(at index: Int, with row: ThreadListRowPresentation) -> Bool {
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
    mutating func remove(at index: Int) -> Bool {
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
    mutating func insert(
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

    var counts: [String: Int]
    let tabs: [String]
    var allRows: ThreadListRows
    var leadingPrefetchIdentity: String
    /// Inputs that make a previous projection's rows reusable.
    let splitInbox: SplitInboxSettings
    let rowContext: ThreadListRowContext
    var categoryRows = LazyCategoryRows()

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

    init(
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

    static func leadingPrefetchIdentity(_ ids: [MailThread.ID]) -> String {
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
