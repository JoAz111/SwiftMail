// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func expiredSnoozedThreadIDs(accountID: String, now: Date) throws -> [String] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND snoozedUntil <= %@",
                accountID,
                now as NSDate
            )
            return try context.fetch(request).compactMap { $0.value(forKey: "threadID") as? String }
        }
    }

    /// Removes only stale expired snooze rows that have lost every local mail
    /// artifact. The bounded account-scoped pass avoids turning each heartbeat
    /// into one fetch per orphan, while the seven-day floor protects rows that
    /// may be waiting for an eventual sync to recreate their thread.
    @discardableResult
    func reapExpiredOrphanedSnoozes(
        accountID: String,
        now: Date,
        retention: TimeInterval = 7 * 24 * 60 * 60
    ) throws -> Int {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                let candidateRequest = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
                candidateRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND snoozedUntil <= %@ AND createdAt <= %@",
                    accountID,
                    now as NSDate,
                    now.addingTimeInterval(-retention) as NSDate
                )
                let candidates = try context.fetch(candidateRequest)
                let candidateIDs = Set(candidates.compactMap { $0.value(forKey: "threadID") as? String })
                guard !candidateIDs.isEmpty else { return 0 }

                let threadRequest = NSFetchRequest<NSDictionary>(entityName: "Thread")
                threadRequest.resultType = .dictionaryResultType
                threadRequest.propertiesToFetch = ["threadID"]
                threadRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@",
                    accountID,
                    Array(candidateIDs)
                )
                let threadIDs = Set(try context.fetch(threadRequest).compactMap { $0["threadID"] as? String })

                let messageRequest = NSFetchRequest<NSDictionary>(entityName: "Message")
                messageRequest.resultType = .dictionaryResultType
                messageRequest.propertiesToFetch = ["threadID"]
                messageRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@",
                    accountID,
                    Array(candidateIDs)
                )
                let messageThreadIDs = Set(try context.fetch(messageRequest).compactMap { $0["threadID"] as? String })
                let liveThreadIDs = threadIDs.union(messageThreadIDs)

                var removedCount = 0
                for candidate in candidates {
                    guard let threadID = candidate.value(forKey: "threadID") as? String,
                          !liveThreadIDs.contains(threadID)
                    else { continue }
                    context.delete(candidate)
                    removedCount += 1
                }
                if context.hasChanges {
                    try context.save()
                }
                return removedCount
            }
        }
    }
}
