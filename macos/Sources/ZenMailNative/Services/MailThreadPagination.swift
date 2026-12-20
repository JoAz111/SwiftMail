// SPDX-License-Identifier: MIT

import Foundation

/// Deterministic array-backed keyset pagination used outside the native engine.
///
/// This helper mirrors the production sort contract exactly, which makes test
/// engines realistic while keeping Core Data concerns out of previews and unit
/// fixtures.
enum MailThreadPagination {
    /// Slices the page adjacent to `direction` while preserving canonical order.
    ///
    /// - Parameters:
    ///   - threads: Unordered or newest-to-oldest thread summaries.
    ///   - direction: The requested edge or cursor-relative page.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: At most `limit` rows in newest-to-oldest order. `hasMore` is
    ///   true only when another row exists beyond this page in the requested
    ///   direction.
    static func page(
        _ threads: [MailThread],
        direction: MailThreadPageDirection,
        limit: Int
    ) -> MailThreadPage {
        let cappedLimit = min(100, max(1, limit))
        let sorted = threads.sorted(by: isBefore)
        let candidates: [MailThread]
        let selected: ArraySlice<MailThread>
        switch direction {
        case .newest:
            candidates = sorted
            selected = candidates.prefix(cappedLimit)
        case .older(let cursor):
            candidates = sorted.filter { isBefore(cursor, $0) }
            selected = candidates.prefix(cappedLimit)
        case .newer(let cursor):
            candidates = sorted.filter { isBefore($0, cursor) }
            selected = candidates.suffix(cappedLimit)
        }
        return MailThreadPage(
            threads: Array(selected),
            hasMore: candidates.count > cappedLimit
        )
    }

    /// Orders two thread summaries by descending date and ascending ID.
    ///
    /// - Parameters:
    ///   - lhs: Candidate that may appear earlier in the mailbox.
    ///   - rhs: Candidate that may appear later in the mailbox.
    /// - Returns: `true` when `lhs` belongs before `rhs`.
    private static func isBefore(_ lhs: MailThread, _ rhs: MailThread) -> Bool {
        isBefore(lhs, MailThreadCursor(thread: rhs))
    }

    /// Compares a thread with an immutable cursor using canonical mailbox order.
    ///
    /// - Parameters:
    ///   - thread: The projected thread being classified around the cursor.
    ///   - cursor: The stable date-and-ID boundary.
    /// - Returns: `true` when the thread is newer than, or tie-sorts before, the cursor.
    private static func isBefore(_ thread: MailThread, _ cursor: MailThreadCursor) -> Bool {
        let date = thread.date ?? .distantPast
        return date == cursor.date ? thread.id < cursor.threadID : date > cursor.date
    }

    /// Compares an immutable cursor with a thread using canonical mailbox order.
    ///
    /// - Parameters:
    ///   - cursor: The stable date-and-ID boundary.
    ///   - thread: The projected thread being classified around the cursor.
    /// - Returns: `true` when the cursor belongs before the thread.
    private static func isBefore(_ cursor: MailThreadCursor, _ thread: MailThread) -> Bool {
        let date = thread.date ?? .distantPast
        return cursor.date == date ? cursor.threadID < thread.id : cursor.date > date
    }
}
