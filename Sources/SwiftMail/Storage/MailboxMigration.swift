// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Advances the resumable projection migration by at most ten threads.
    /// Controller construction is deliberately passive so opening a store can
    /// never scan an entire mailbox on the launch-critical path.
    @discardableResult
    func advanceThreadProjectionMigration(batchLimit: Int = 10) throws -> Bool {
        let context = newBackgroundContext()
        var capturedError: Error?
        var completed = false
        context.performAndWait {
            do {
                let effectiveLimit = min(10, max(1, batchLimit))
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                request.predicate = NSPredicate(
                    format: "projectionVersion != %lld",
                    Self.threadProjectionVersion
                )
                request.sortDescriptors = [
                    NSSortDescriptor(key: "accountID", ascending: true),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchLimit = effectiveLimit
                let threads = try context.fetch(request)
                for thread in threads {
                    guard
                        let accountID = thread.value(forKey: "accountID") as? String,
                        let threadID = thread.value(forKey: "threadID") as? String
                    else {
                        throw MailPersistenceError.projectionBackfillFailed(
                            NSError(domain: "swiftmail.thread-projection", code: 1)
                        )
                    }
                    try recomputeThreadProjection(
                        thread,
                        accountID: accountID,
                        threadID: threadID,
                        in: context
                    )
                }
                if context.hasChanges {
                    try context.save()
                }
                let remaining = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
                remaining.predicate = NSPredicate(
                    format: "projectionVersion != %lld",
                    Self.threadProjectionVersion
                )
                remaining.resultType = .managedObjectIDResultType
                remaining.fetchLimit = 1
                completed = try context.fetch(remaining).isEmpty
            } catch {
                context.rollback()
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return completed
    }

    /// Materializes system-label membership in bounded batches. Until each row
    /// reaches version 1, mailbox predicates retain their exact JSON-label
    /// fallback so an upgrade can never temporarily hide cached mail. Rows
    /// whose local archive state conflicts with an INBOX label stay untouched:
    /// only Gmail reconciliation can decide whether they were a retired local
    /// policy result or a current optimistic action.
    @discardableResult
    func advanceMailboxIndexMigration(batchLimit: Int = 500) throws -> Bool {
        try advanceMailboxIndexMigrationProgress(batchLimit: batchLimit).isComplete
    }

    func advanceMailboxIndexMigrationProgress(
        batchLimit: Int = 500
    ) throws -> MailboxIndexMigrationProgress {
        let context = newBackgroundContext()
        var capturedError: Error?
        var progress = MailboxIndexMigrationProgress(isComplete: false, hasProtectedRows: false)
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                let unresolvedInboxProjection = NSCompoundPredicate(
                    andPredicateWithSubpredicates: [
                        NSPredicate(format: "archived == YES"),
                        NSPredicate(format: "labels CONTAINS %@", "\"INBOX\""),
                    ]
                )
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "mailboxIndexVersion != 1"),
                    NSCompoundPredicate(notPredicateWithSubpredicate: unresolvedInboxProjection),
                ])
                request.sortDescriptors = [
                    NSSortDescriptor(key: "accountID", ascending: true),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchLimit = min(500, max(1, batchLimit))
                for thread in try context.fetch(request) {
                    let labels = decodeJSON(
                        [String].self,
                        from: thread.value(forKey: "labels") as? String
                    ) ?? []
                    materializeMailboxIndex(labels: labels, on: thread)
                }
                if context.hasChanges { try context.save() }
                let remaining = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
                remaining.predicate = NSPredicate(format: "mailboxIndexVersion != 1")
                remaining.resultType = .managedObjectIDResultType
                remaining.fetchLimit = 1
                let protectedRows = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
                protectedRows.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "mailboxIndexVersion != 1"),
                    unresolvedInboxProjection,
                ])
                protectedRows.resultType = .managedObjectIDResultType
                protectedRows.fetchLimit = 1
                progress = MailboxIndexMigrationProgress(
                    isComplete: try context.fetch(remaining).isEmpty,
                    hasProtectedRows: !(try context.fetch(protectedRows)).isEmpty
                )
            } catch {
                context.rollback()
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return progress
    }
}
