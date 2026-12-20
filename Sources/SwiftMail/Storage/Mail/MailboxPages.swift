// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func threadProjection(accountID: String, mailbox: Mailbox) throws -> [MailThread] {
        let context = projectionContext
        return try context.performAndWait {
            var offset = 0
            var rows: [MailThread] = []
            while true {
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                request.predicate = mailboxThreadPredicate(accountID: accountID, mailbox: mailbox)
                request.sortDescriptors = [
                    NSSortDescriptor(key: "lastMessageAt", ascending: false),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchBatchSize = Self.threadProjectionFetchBatchSize
                request.fetchLimit = 50
                request.fetchOffset = offset
                let threads = try context.fetch(request)
                rows.append(contentsOf: try threadProjections(from: threads, in: context))
                guard threads.count == 50 else { break }
                offset += threads.count
            }
            return rows
        }
    }

    /// The Inbox's thread IDs in list order, in one dictionary fetch. Full-sync change detection
    /// needs only identity and order; this matches `threadProjection(accountID:mailbox: .inbox)`
    /// row for row (including its drop of rows without a subject or date) without building any.
    func inboxThreadIDs(accountID: String) throws -> [String] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                mailboxThreadPredicate(accountID: accountID, mailbox: .inbox),
                NSPredicate(format: "subject != nil AND lastMessageAt != nil"),
            ])
            request.sortDescriptors = [
                NSSortDescriptor(key: "lastMessageAt", ascending: false),
                NSSortDescriptor(key: "threadID", ascending: true),
            ]
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            return try context.fetch(request).compactMap { $0["threadID"] as? String }
        }
    }

    /// Fetches one keyset page for a system mailbox on the projection queue.
    ///
    /// Unlike `threadProjection(accountID:mailbox:)`, this request never walks
    /// the complete result set. The extra fetched row determines `hasMore`
    /// without issuing a second count query.
    ///
    /// - Parameters:
    ///   - accountID: Account that owns the cached mailbox rows.
    ///   - mailbox: System mailbox predicate to apply.
    ///   - direction: Newest edge or an adjacent cursor boundary.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: At most `limit` summaries in newest-to-oldest order and a
    ///   continuation flag for the requested direction.
    /// - Throws: Core Data fetch or projection failures.
    func threadProjectionPage(
        accountID: String,
        mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) throws -> MailThreadPage {
        try threadProjectionPage(
            scopePredicate: mailboxThreadPredicate(accountID: accountID, mailbox: mailbox),
            direction: direction,
            limit: limit
        )
    }

    /// Fetches one keyset page for an account-scoped Gmail label.
    ///
    /// - Parameters:
    ///   - accountID: Account that owns the label and cached rows.
    ///   - labelID: Gmail label identifier; malformed identifiers are rejected.
    ///   - direction: Newest edge or an adjacent cursor boundary.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: At most `limit` summaries in newest-to-oldest order and a
    ///   continuation flag for the requested direction.
    /// - Throws: `MailPersistenceError.invalidLabelID` or a Core Data failure.
    func threadProjectionPage(
        accountID: String,
        labelID: String,
        direction: MailThreadPageDirection,
        limit: Int
    ) throws -> MailThreadPage {
        try validateLabelID(labelID)
        return try threadProjectionPage(
            scopePredicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "labels CONTAINS %@", "\"\(labelID)\""),
            ]),
            direction: direction,
            limit: limit
        )
    }

    /// Counts unread rows through Core Data without projecting mailbox summaries.
    ///
    /// The list cache is intentionally bounded, while the Dock badge represents
    /// the complete Inbox. A count request keeps those responsibilities separate.
    ///
    /// - Parameters:
    ///   - accountID: Account that owns the mailbox.
    ///   - mailbox: System mailbox whose unread rows should be counted.
    /// - Returns: Number of matching unread threads.
    /// - Throws: Core Data count failures.
    func unreadThreadCount(accountID: String, mailbox: Mailbox) throws -> Int {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Thread")
            request.resultType = .countResultType
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                mailboxThreadPredicate(accountID: accountID, mailbox: mailbox),
                NSPredicate(format: "unread == YES"),
            ])
            return try context.count(for: request)
        }
    }

    /// Returns the local smart view for one Gmail user-label. The Core Data
    /// predicate narrows the candidate set, while the decoded-ID check below
    /// preserves exact matching for IDs such as `Label_1` and `Label_10`.
    func threadProjection(accountID: String, labelID: String) throws -> [MailThread] {
        try validateLabelID(labelID)
        let context = projectionContext
        return try context.performAndWait {
            var offset = 0
            var rows: [MailThread] = []
            while true {
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "accountID == %@", accountID),
                    NSPredicate(format: "labels CONTAINS %@", "\"\(labelID)\""),
                ])
                request.sortDescriptors = [
                    NSSortDescriptor(key: "lastMessageAt", ascending: false),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchBatchSize = Self.threadProjectionFetchBatchSize
                request.fetchLimit = 50
                request.fetchOffset = offset
                let threads = try context.fetch(request)
                rows.append(contentsOf: try threadProjections(from: threads, in: context)
                    .filter { $0.labelIDs.contains(labelID) })
                guard threads.count == 50 else { break }
                offset += threads.count
            }
            return rows
        }
    }

    /// Executes a bounded page request shared by mailbox and label scopes.
    ///
    /// Newer pages query in inverse order so `LIMIT` selects the 50 rows closest
    /// to the cursor, then reverse those rows back to the canonical display order.
    ///
    /// - Parameters:
    ///   - scopePredicate: Fully account-scoped mailbox or label predicate.
    ///   - direction: Newest edge or adjacent cursor boundary.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: A bounded newest-to-oldest page and directional continuation flag.
    /// - Throws: Core Data fetch or projection failures.
    private func threadProjectionPage(
        scopePredicate: NSPredicate,
        direction: MailThreadPageDirection,
        limit: Int
    ) throws -> MailThreadPage {
        let context = projectionContext
        return try context.performAndWait {
            let cappedLimit = min(100, max(1, limit))
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            var predicates = [scopePredicate]
            switch direction {
            case .newest:
                request.sortDescriptors = Self.canonicalThreadSortDescriptors
            case .older(let cursor):
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "lastMessageAt < %@", cursor.date as NSDate),
                    NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "lastMessageAt == %@", cursor.date as NSDate),
                        NSPredicate(format: "threadID > %@", cursor.threadID),
                    ]),
                ]))
                request.sortDescriptors = Self.canonicalThreadSortDescriptors
            case .newer(let cursor):
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "lastMessageAt > %@", cursor.date as NSDate),
                    NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "lastMessageAt == %@", cursor.date as NSDate),
                        NSPredicate(format: "threadID < %@", cursor.threadID),
                    ]),
                ]))
                request.sortDescriptors = Self.inverseThreadSortDescriptors
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            request.fetchLimit = cappedLimit + 1
            request.fetchBatchSize = cappedLimit + 1
            var objects = try context.fetch(request)
            let hasMore = objects.count > cappedLimit
            if hasMore {
                objects.removeLast(objects.count - cappedLimit)
            }
            if case .newer = direction {
                objects.reverse()
            }
            return MailThreadPage(
                threads: try threadProjections(from: objects, in: context),
                hasMore: hasMore
            )
        }
    }

    /// Canonical newest-to-oldest ordering with a deterministic Gmail ID tie-breaker.
    private static let canonicalThreadSortDescriptors = [
        NSSortDescriptor(key: "lastMessageAt", ascending: false),
        NSSortDescriptor(key: "threadID", ascending: true),
    ]

    /// Inverse ordering used to select the closest page newer than a cursor.
    private static let inverseThreadSortDescriptors = [
        NSSortDescriptor(key: "lastMessageAt", ascending: true),
        NSSortDescriptor(key: "threadID", ascending: false),
    ]

    /// Stable keyset scan for repairing cached Gmail metadata after history
    /// expires. Neither arrival order nor label changes move the boundary.
    func cachedThreadIDs(accountID: String, after: String, limit: Int) throws -> [String] {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            request.predicate = NSPredicate(format: "accountID == %@ AND threadID > %@", accountID, after)
            request.sortDescriptors = [NSSortDescriptor(key: "threadID", ascending: true)]
            request.fetchLimit = limit
            return try context.fetch(request).compactMap { $0["threadID"] as? String }
        }
    }

    func threadProjection(accountID: String, threadID: String) throws -> MailThread? {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", accountID, threadID)
            request.fetchLimit = 1
            guard let thread = try context.fetch(request).first else { return nil }
            return try threadProjections(from: [thread], in: context).first
        }
    }

    /// Resolves one bounded engine-event delta in a single Core Data fetch.
    /// Missing IDs are deliberately omitted so callers can remove projections
    /// deleted by another Gmail client.
    func threadProjections(accountID: String, threadIDs: [String]) throws -> [MailThread] {
        let uniqueIDs = Array(Set(threadIDs))
        guard !uniqueIDs.isEmpty else { return [] }
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "threadID IN %@", uniqueIDs),
            ])
            request.sortDescriptors = Self.canonicalThreadSortDescriptors
            request.fetchBatchSize = min(uniqueIDs.count, Self.threadProjectionFetchBatchSize)
            return try threadProjections(from: context.fetch(request), in: context)
        }
    }

    func threadExists(accountID: String, threadID: String) throws -> Bool {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.resultType = .managedObjectIDResultType
            request.fetchLimit = 1
            return try !context.fetch(request).isEmpty
        }
    }

    /// Batch existence probe for bounded Gmail ID pages. Fetching only the
    /// thread ID column avoids fifty independent context hops per backfill
    /// heartbeat and prevents already-synced rows from being downloaded again.
    func existingThreadIDs(accountID: String, candidates: Set<String>) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "threadID IN %@", candidates),
            ])
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            request.returnsDistinctResults = true
            return Set(try context.fetch(request).compactMap { $0["threadID"] as? String })
        }
    }
}
