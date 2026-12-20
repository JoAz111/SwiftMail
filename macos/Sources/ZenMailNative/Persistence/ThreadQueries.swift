// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func messageIDsForThread(accountID: String, threadID: String, limit: Int? = nil) throws -> [String] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            if let limit {
                request.fetchLimit = max(1, limit)
            }
            return try context.fetch(request).compactMap { $0.value(forKey: "gmailMessageID") as? String }
        }
    }

    func inboxArrivals(accountID: String, ids: Set<String>) throws -> [String: Int] {
        guard !ids.isEmpty else { return [:] }
        return try readContext.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Message")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID", "labels"]
            let keys = Array(ids)
            var counts = [String: Int]()
            for start in stride(from: 0, to: keys.count, by: 400) {
                let chunk = Array(keys[start...].prefix(400))
                request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID IN %@", accountID, chunk)
                for row in try readContext.fetch(request) {
                    guard let id = row["threadID"] as? String,
                          let labels = decodeJSON([String].self, from: row["labels"] as? String),
                          labels.contains("INBOX"), !labels.contains("TRASH"), !labels.contains("SPAM"),
                          !labels.contains("DRAFT") else { continue }
                    counts[id, default: 0] += 1
                }
            }
            return counts
        }
    }

    func threadLabels(accountID: String, threadID: String) throws -> [String]? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.fetchLimit = 1
            guard let value = try context.fetch(request).first?.value(forKey: "labels") as? String else {
                return nil
            }
            return (decodeJSON([String].self, from: value) ?? []).sorted()
        }
    }

    func threadMailboxMutationRevision(accountID: String, threadID: String) throws -> Int64? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@", accountID, threadID
            )
            request.fetchLimit = 1
            return try context.fetch(request).first?
                .value(forKey: "mailboxMutationRevision") as? Int64
        }
    }

    func setThreadLabels(accountID: String, threadID: String, labels: [String]) throws -> Bool {
        try mutateThread(accountID: accountID, threadID: threadID) { thread in
            updateThreadLabels(labels, on: thread)
        }
    }

    func setThreadSnoozedUntil(accountID: String, threadID: String, until: Date?) throws -> Bool {
        try mutateThread(accountID: accountID, threadID: threadID) { thread in
            if (thread.value(forKey: "snoozedUntil") as? Date) != until {
                thread.setValue(until, forKey: "snoozedUntil")
            }
        }
    }

    /// Deletes cached Inbox threads that a complete Gmail Inbox listing no longer contains.
    ///
    /// A thread whose Inbox membership comes from an intent Gmail has not confirmed (for example a
    /// queued un-trash) is absent from that listing by design and is kept, as are snoozed and
    /// follow-up threads. Runs on the action mutation lane so no intent can be staged between the
    /// check and the delete.
    func pruneInboxThreads(accountID: String, keepingThreadIDs: Set<String>) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                // Legacy rows without a materialized mailbox index still match on their labels,
                // as in `mailboxThreadPredicate`.
                let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                threadRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "accountID == %@", accountID),
                    NSPredicate(format: "NOT (threadID IN %@)", keepingThreadIDs),
                    NSPredicate(format: "snoozedUntil == nil"),
                    NSPredicate(format: "followUp == nil OR followUp == NO"),
                    NSCompoundPredicate(orPredicateWithSubpredicates: [
                        NSPredicate(format: "mailboxIndexVersion == 1 AND inInbox == YES"),
                        NSPredicate(format: "mailboxIndexVersion != 1 AND labels CONTAINS %@", "\"INBOX\""),
                    ]),
                ])
                let candidates = try context.fetch(threadRequest)
                let candidateIDs = candidates.compactMap { $0.value(forKey: "threadID") as? String }
                guard !candidateIDs.isEmpty else { return }

                // Threads with a durable SnoozedItem row are mid-snooze (or
                // mid-unsnooze with the optimistic `snoozedUntil` clear already
                // applied) and must never be pruned.
                let snoozedItemRequest = NSFetchRequest<NSDictionary>(entityName: "SnoozedItem")
                snoozedItemRequest.resultType = .dictionaryResultType
                snoozedItemRequest.propertiesToFetch = ["threadID"]
                snoozedItemRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@",
                    accountID,
                    candidateIDs
                )
                let snoozedThreadIDs = Set(
                    try context.fetch(snoozedItemRequest).compactMap { $0["threadID"] as? String }
                )

                var prunedThreadIDs: [String] = []
                for thread in candidates {
                    guard let threadID = thread.value(forKey: "threadID") as? String,
                          !snoozedThreadIDs.contains(threadID),
                          try unconfirmedActions(accountID: accountID, threadID: threadID, in: context).isEmpty
                    else { continue }
                    prunedThreadIDs.append(threadID)
                    context.delete(thread)
                }
                guard !prunedThreadIDs.isEmpty else { return }

                try deletePrunedMessages(prunedThreadIDs, accountID: accountID, in: context)
                if context.hasChanges { try context.save() }
            }
        }
    }

    private func deletePrunedMessages(_ prunedThreadIDs: [String], accountID: String,
                                      in context: NSManagedObjectContext) throws {
        let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
        messageRequest.predicate = NSPredicate(
            format: "accountID == %@ AND threadID IN %@",
            accountID,
            prunedThreadIDs
        )
        let messages = try context.fetch(messageRequest)
        let messageIDs = messages.compactMap { $0.value(forKey: "gmailMessageID") as? String }
        messages.forEach(context.delete)
        if !messageIDs.isEmpty {
            for entityName in ["MessageContent", "Attachment"] {
                let artifactRequest = NSFetchRequest<NSManagedObject>(entityName: entityName)
                artifactRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND gmailMessageID IN %@",
                    accountID,
                    messageIDs
                )
                artifactRequest.includesPropertyValues = false
                try context.fetch(artifactRequest).forEach(context.delete)
            }
        }
    }
}
