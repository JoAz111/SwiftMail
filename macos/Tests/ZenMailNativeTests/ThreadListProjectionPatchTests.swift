// SPDX-License-Identifier: MIT
//
// This file contains executable tests for incremental thread-list projection. A
// one-row mailbox change (mark-read on j/k, star, archive) must cost one row
// build, not a rebuild of the whole bounded window, and the patched projection
// must stay identical to a full rebuild.

import Foundation
import Synchronization
import Testing
@testable import ZenMailNative

/// Counts row-presentation builds reported by the projector seam.
private final class RowBuildCounter: Sendable {
    private let storage = Mutex(0)
    var count: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
    func reset() { storage.withLock { $0 = 0 } }
}

/// Deterministic generator so a failing seed replays exactly.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private let patchCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar
}()
/// Mid-afternoon keeps "Today" rows from spilling across midnight.
private let patchNow = patchCalendar.date(
    from: DateComponents(year: 2026, month: 9, day: 25, hour: 15, minute: 30)
)!

private let patchLabels = [
    GmailLabel(id: "Label_A", name: "Alpha", colorHex: "#111111", unreadThreadCount: 0),
    GmailLabel(id: "Label_B", name: "Beta", colorHex: nil, unreadThreadCount: 0),
    GmailLabel(id: "Label_C", name: "Gamma", colorHex: "#333333", unreadThreadCount: 0),
]

private let categoryLabelPool = [
    "IMPORTANT", "CATEGORY_SOCIAL", "CATEGORY_PROMOTIONS", "CATEGORY_UPDATES",
    "CATEGORY_FORUMS", "Label_A", "Label_B", "Label_C",
]

private func patchThread(
    _ id: String,
    date: Date?,
    unread: Bool = false,
    starred: Bool = false,
    labels: [String] = [],
    smartCategory: String? = nil,
    participants: [String] = []
) -> MailThread {
    MailThread(
        id: id,
        sender: "Sender \(id)",
        senderEmail: "\(id)@example.com",
        subject: "Subject \(id)",
        snippet: "Snippet",
        dateLabel: "Label \(id)",
        categories: [],
        smartCategory: smartCategory,
        avatarText: "S",
        isUnread: unread,
        isStarred: starred,
        bodyPreview: "",
        bodyHTML: "",
        date: date,
        participantNames: participants,
        labelIDs: labels
    )
}

private func withUnread(_ thread: MailThread, _ unread: Bool) -> MailThread {
    MailThread(
        id: thread.id,
        sender: thread.sender,
        senderEmail: thread.senderEmail,
        subject: thread.subject,
        snippet: thread.snippet,
        dateLabel: thread.dateLabel,
        categories: thread.categories,
        smartCategory: thread.smartCategory,
        avatarText: thread.avatarText,
        isUnread: unread,
        isStarred: thread.isStarred,
        isDraft: thread.isDraft,
        bodyPreview: thread.bodyPreview,
        bodyHTML: thread.bodyHTML,
        date: thread.date,
        messageCount: thread.messageCount,
        participantNames: thread.participantNames,
        attachmentNames: thread.attachmentNames,
        labelIDs: thread.labelIDs
    )
}

private func randomThread(id: String, using rng: inout SplitMix64) -> MailThread {
    // Mostly the last four days, occasionally last year or undated, so rows
    // cross "Today", "Yesterday", short-date, and dateLabel buckets.
    let date: Date?
    switch Int.random(in: 0 ..< 20, using: &rng) {
    case 0: date = nil
    case 1: date = patchNow.addingTimeInterval(-Double.random(in: 300 ... 400, using: &rng) * 86_400)
    default: date = patchNow.addingTimeInterval(-Double.random(in: 0 ... 4 * 86_400, using: &rng))
    }
    let labels = categoryLabelPool.filter { _ in Int.random(in: 0 ..< 4, using: &rng) == 0 }
    let smart = [nil, "priority", "newsletters", "notifications", "other"]
        .randomElement(using: &rng)!
    return patchThread(
        id,
        date: date,
        unread: Bool.random(using: &rng),
        starred: Bool.random(using: &rng),
        labels: labels,
        smartCategory: smart,
        participants: Bool.random(using: &rng) ? [] : ["Ann Lee", "Bo Chen"]
    )
}

private func newestFirst(_ threads: [MailThread]) -> [MailThread] {
    threads.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
}

/// Every category tab a view could show, plus the unfiltered rows.
private func allVisibleRows(_ projection: ThreadListProjection) -> [ThreadListRows] {
    [projection.rows(mailbox: .allMail, activeCategory: "")]
        + projection.tabs.map { projection.rows(mailbox: .inbox, activeCategory: $0) }
}

@Test func patchedProjectionMatchesFullRebuildAcrossRandomMutationSequences() {
    let splitModes = [
        SplitInboxSettings(mode: .off),
        SplitInboxSettings(mode: .gmail),
        SplitInboxSettings(mode: .ai),
    ]
    for seed in UInt64(1) ... 80 {
        var rng = SplitMix64(state: seed)
        let split = splitModes[Int(seed) % splitModes.count]
        var nextID = 0
        func makeID() -> String {
            nextID += 1
            return "t\(nextID)"
        }
        var threads = newestFirst((0 ..< Int.random(in: 0 ... 40, using: &rng)).map { _ in
            randomThread(id: makeID(), using: &rng)
        })
        // Some seeds keep an unsorted window so non-contiguous date buckets
        // (A, B, A) exercise the patch fallback.
        if seed % 7 == 0 { threads.shuffle(using: &rng) }
        var projector = ThreadListProjector()
        var projection = projector.project(
            threads, splitInbox: split, userLabels: patchLabels, now: patchNow, calendar: patchCalendar
        )
        for step in 0 ..< 30 {
            let previous = threads
            switch Int.random(in: 0 ..< 7, using: &rng) {
            case 0 where !threads.isEmpty:
                let index = Int.random(in: threads.indices, using: &rng)
                threads[index] = withUnread(threads[index], !threads[index].isUnread)
            case 1 where !threads.isEmpty:
                threads[Int.random(in: threads.indices, using: &rng)].isStarred.toggle()
            case 2 where !threads.isEmpty:
                threads.remove(at: Int.random(in: threads.indices, using: &rng))
            case 3:
                threads.insert(
                    randomThread(id: makeID(), using: &rng),
                    at: Int.random(in: 0 ... threads.count, using: &rng)
                )
            case 4 where !threads.isEmpty:
                let index = Int.random(in: threads.indices, using: &rng)
                threads[index].labelIDs = categoryLabelPool.filter { _ in Bool.random(using: &rng) }
            case 5 where !threads.isEmpty:
                // A date change moves the row into another bucket.
                let index = Int.random(in: threads.indices, using: &rng)
                threads[index].date = patchNow.addingTimeInterval(-Double.random(in: 0 ... 3 * 86_400, using: &rng))
            default:
                // Page merge / reload: several rows change at once.
                threads = newestFirst(threads + (0 ..< 3).map { _ in randomThread(id: makeID(), using: &rng) })
            }
            projection = projector.project(
                threads,
                replacing: previous,
                previous: projection,
                splitInbox: split,
                userLabels: patchLabels,
                now: patchNow,
                calendar: patchCalendar
            )
            let rebuilt = ThreadListProjection(
                threads: threads,
                splitInbox: split,
                userLabels: patchLabels,
                now: patchNow,
                calendar: patchCalendar
            )
            #expect(projection == rebuilt, "seed \(seed) step \(step)")
            #expect(allVisibleRows(projection) == allVisibleRows(rebuilt), "seed \(seed) step \(step)")
            if projection != rebuilt { return }
        }
    }
}

@Test func singleRowChangesOnAFullWindowBuildOneRowNotTheWindow() {
    let counter = RowBuildCounter()
    var projector = ThreadListProjector(rowBuildObserver: counter.increment)
    let split = SplitInboxSettings(mode: .gmail)
    var threads = (0 ..< MailStore.threadWindowLimit).map { index in
        patchThread(
            "t\(index)",
            date: patchNow.addingTimeInterval(-Double(index) * 1_800),
            unread: true,
            labels: index.isMultiple(of: 3) ? ["IMPORTANT"] : ["CATEGORY_UPDATES"]
        )
    }
    var projection = projector.project(
        threads, splitInbox: split, userLabels: patchLabels, now: patchNow, calendar: patchCalendar
    )
    // Showing a tab must reuse the window's rows, never build its own.
    _ = projection.rows(mailbox: .inbox, activeCategory: CategoryMapper.priorityCategory)
    counter.reset()

    func apply(_ mutate: (inout [MailThread]) -> Void) -> Int {
        let previous = threads
        mutate(&threads)
        counter.reset()
        projection = projector.project(
            threads,
            replacing: previous,
            previous: projection,
            splitInbox: split,
            userLabels: patchLabels,
            now: patchNow,
            calendar: patchCalendar
        )
        _ = projection.rows(mailbox: .inbox, activeCategory: CategoryMapper.priorityCategory)
        return counter.count
    }

    // Star, mark-read (reading-mode j/k), archive removal, and undo insertion.
    #expect(apply { $0[40].isStarred = true } == 1)
    #expect(apply { $0[41] = withUnread($0[41], false) } == 1)
    let archived = threads[42]
    #expect(apply { $0.remove(at: 42) } == 0)
    #expect(apply { $0.insert(archived, at: 42) } == 1)
    // A page merge rebuilds only the rows it did not already have.
    let page = (0 ..< 5).map { index in
        patchThread("new\(index)", date: patchNow.addingTimeInterval(Double(index) * 10))
    }
    #expect(apply { $0 = newestFirst($0 + page) } == 5)
}

@MainActor
@Test func storeStarOnAFullWindowBuildsOneRow() async {
    let counter = RowBuildCounter()
    let store = MailStore(
        engine: PreviewZenMailEngine(),
        operations: UIRecordingExecutor(),
        visibleAccountID: "preview",
        threadListRowBuildObserver: counter.increment
    )
    store.setSplitInboxSettings(SplitInboxSettings(mode: .gmail))
    store.threads = (0 ..< MailStore.threadWindowLimit).map { index in
        patchThread("t\(index)", date: Date().addingTimeInterval(-Double(index) * 600), labels: ["INBOX"])
    }
    counter.reset()

    _ = store.toggleStarred(threadID: "t10")

    #expect(store.threadListProjection.allRows.threads[10].isStarred)
    #expect(counter.count == 1)
}

@Test func dateLabelCacheMatchesFormatterAndInvalidatesAtDayChange() {
    var cache = ThreadDateLabelCache()
    var rng = SplitMix64(state: 42)
    cache.prepare(now: patchNow, calendar: patchCalendar)
    for _ in 0 ..< 500 {
        let date = patchNow.addingTimeInterval(-Double.random(in: 0 ... 400 * 86_400, using: &rng))
        let labels = cache.labels(for: date)
        #expect(labels.bucket == ThreadDateLabel.bucket(for: date, now: patchNow, calendar: patchCalendar))
        #expect(labels.row == ThreadDateLabel.rowLabel(for: date, now: patchNow, calendar: patchCalendar))
    }

    let earlierToday = patchNow.addingTimeInterval(-3_600)
    #expect(cache.labels(for: earlierToday).bucket == "Today")
    // The next day, the same memoized minute must become "Yesterday".
    let tomorrow = patchNow.addingTimeInterval(86_400)
    cache.prepare(now: tomorrow, calendar: patchCalendar)
    #expect(cache.labels(for: earlierToday).bucket == "Yesterday")
    #expect(
        cache.labels(for: earlierToday).row
            == ThreadDateLabel.rowLabel(for: earlierToday, now: tomorrow, calendar: patchCalendar)
    )
}
