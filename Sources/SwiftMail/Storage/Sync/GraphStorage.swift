// SPDX-License-Identifier: MIT

import CoreData

extension MailPersistenceController {
    /// A Graph tombstone contains a message ID but may omit its conversation.
    func graphThreads(account: String, messages: Set<String>) throws -> [String: String] {
        guard !messages.isEmpty else { return [:] }
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Message")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["gmailMessageID", "threadID"]
            request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID IN %@", account, Array(messages))
            var result = [String: String]()
            for row in try context.fetch(request) {
                guard let id = row["gmailMessageID"] as? String,
                      let thread = row["threadID"] as? String else { throw ScheduleError.invalid }
                result[id] = thread
            }
            return result
        }
    }

    /// Verify remaining old conversations with Graph. A folder omission alone
    /// cannot distinguish deletion from a move, especially for archived mail.
    func graphRepairIDs(account: String, label: String, generation: String, after: String) throws -> [String] {
        try projectionContext.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            var filters = [NSPredicate(format: "accountID == %@ AND threadID > %@ AND (historyID == nil OR historyID != %@)",
                                       account, after, generation)]
            if label != "ARCHIVE" {
                filters.append(NSPredicate(format: "confirmedLabels CONTAINS %@", "\"\(label)\""))
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: filters)
            request.sortDescriptors = [NSSortDescriptor(key: "threadID", ascending: true)]
            request.fetchLimit = 21
            return try projectionContext.fetch(request).compactMap { $0["threadID"] as? String }
        }
    }

    func commitGraphPage(_ page: GraphMailPage, account: String, version: String,
                         cursor: (String, String)) throws {
        try actionMutationQueue.sync {
            try accountMutationQueue.sync {
                let context = newBackgroundContext()
                try context.performAndWait {
                    try importThreads(page.rows, in: context)
                    for thread in page.removed {
                        try deleteThread(accountID: account, threadID: thread, in: context)
                    }
                    try checkpoint(accountID: account, historyID: version, needsFullSync: false,
                                   incoming: page.incoming, folderCursor: cursor, in: context)
                    try Task.checkCancellation()
                    if context.hasChanges { try context.save() }
                }
            }
        }
    }
}
