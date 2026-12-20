// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func searchThreadProjection(accountID: String, query: String, limit: Int) throws -> [MailThread] {
        guard !query.isEmpty, limit > 0 else { return [] }
        // Keep mailbox paging off the queue used for cache scans.
        let context = newBackgroundContext()
        return try context.performAndWait {
            try Task.checkCancellation()
            let cappedLimit = min(limit, 50)
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND projectionVersion == %lld AND (subject CONTAINS[cd] %@ OR snippet CONTAINS[cd] %@ OR latestSenderName CONTAINS[cd] %@ OR latestSenderEmail CONTAINS[cd] %@)",
                accountID,
                Self.threadProjectionVersion,
                query,
                query,
                query,
                query
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "lastMessageAt", ascending: false),
                NSSortDescriptor(key: "threadID", ascending: true),
            ]
            request.fetchLimit = cappedLimit
            var rows = try context.fetch(request)
            guard rows.count < cappedLimit else { return try threadProjections(from: rows, in: context) }

            // Pull only identifiers from SQLite. Never materialize message bodies
            // or an unbounded conversation graph in a search result.
            func identifiers(_ entity: String, _ key: String, _ predicate: NSPredicate) throws -> [String] {
                try Task.checkCancellation()
                let ids = NSFetchRequest<NSDictionary>(entityName: entity)
                ids.resultType = .dictionaryResultType
                ids.propertiesToFetch = [key]
                ids.returnsDistinctResults = true
                ids.fetchLimit = 4 * cappedLimit
                ids.predicate = predicate
                return try context.fetch(ids).compactMap { $0[key] as? String }
            }
            let bodies = query.count < 3 ? [] : try identifiers("MessageContent", "gmailMessageID",
                NSPredicate(format: "accountID == %@ AND bodyText CONTAINS[cd] %@", accountID, query))
            let matches = try identifiers("Message", "threadID", NSPredicate(
                format: "accountID == %@ AND (gmailMessageID IN %@ OR senderName CONTAINS[cd] %@ OR senderEmail CONTAINS[cd] %@ OR recipients CONTAINS[cd] %@)",
                accountID, bodies, query, query, query))
            let unseen = Set(matches).subtracting(rows.compactMap { $0.value(forKey: "threadID") as? String })
            if !unseen.isEmpty {
                request.predicate = NSPredicate(format: "accountID == %@ AND threadID IN %@", accountID, Array(unseen))
                request.fetchLimit = cappedLimit - rows.count
                rows += try context.fetch(request)
            }
            return try threadProjections(from: rows, in: context)
        }
    }

    func latestActionStatus(accountID: String, kind: NativeActionKind, targetID: String) throws -> ActionStatus? {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND kind == %@ AND targetID == %@",
                accountID,
                kind.rawValue,
                targetID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            request.fetchLimit = 1
            guard let raw = try context.fetch(request).first?.value(forKey: "status") as? String else {
                return nil
            }
            return ActionStatus(rawValue: raw)
        }
    }

    /// Deletes an account's finished `UserAction` rows last updated before `cutoff`: completed,
    /// permanently failed, or cancelled, and no longer awaiting a sync echo. A row awaiting its echo
    /// is still in the prediction fold and is never deleted, whatever its age.
    ///
    /// Runs on the action mutation lane, where the queue and the fold change these rows.
    /// - Returns: The number of rows deleted.
    @discardableResult
    func pruneFinishedUserActions(accountID: String, olderThan cutoff: Date) throws -> Int {
        let predicate = NSPredicate(
            format: "accountID == %@ AND status IN %@ AND awaitingSyncEcho == NO AND updatedAt < %@ AND NOT (kind == 'send' AND status == 'failedPermanent')",
            accountID,
            [ActionStatus.completed, .failedPermanent, .cancelled].map(\.rawValue),
            cutoff as NSDate
        )
        let deletedObjectIDs: [NSManagedObjectID] = try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                if container.persistentStoreCoordinator.persistentStores.first?.type == NSSQLiteStoreType {
                    let fetchRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "UserAction")
                    fetchRequest.predicate = predicate
                    let deleteRequest = NSBatchDeleteRequest(fetchRequest: fetchRequest)
                    deleteRequest.resultType = .resultTypeObjectIDs
                    let result = try context.execute(deleteRequest) as? NSBatchDeleteResult
                    return result?.result as? [NSManagedObjectID] ?? []
                }
                // Batch deletes need a SQLite store; the in-memory store deletes through the context.
                let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                request.predicate = predicate
                request.includesPropertyValues = false
                let rows = try context.fetch(request)
                rows.forEach(context.delete)
                if context.hasChanges { try context.save() }
                return rows.map(\.objectID)
            }
        }
        // A batch delete bypasses every context; tell the long-lived readers. `viewContext` is not
        // read by production code, so it is left out rather than hopping to the main queue.
        if !deletedObjectIDs.isEmpty {
            NSManagedObjectContext.mergeChanges(
                fromRemoteContextSave: [NSDeletedObjectsKey: deletedObjectIDs],
                into: [projectionContext, readContext]
            )
        }
        return deletedObjectIDs.count
    }

    func attachments(accountID: String, messageID: String) throws -> [MessageAttachment] {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID == %@",
                accountID,
                messageID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "filename", ascending: true)]
            let fetched: [NSManagedObject] = try context.fetch(request)
            return fetched.compactMap(projectedAttachment(from:))
        }
    }

    func projectedAttachment(from attachment: NSManagedObject) -> MessageAttachment? {
        guard
            let messageID = attachment.value(forKey: "gmailMessageID") as? String,
            let attachmentID = attachment.value(forKey: "attachmentID") as? String,
            let filename = attachment.value(forKey: "filename") as? String,
            let mimeType = attachment.value(forKey: "mimeType") as? String
        else { return nil }
        return MessageAttachment(
            id: attachmentID,
            messageID: messageID,
            filename: filename,
            mimeType: mimeType,
            sizeBytes: attachment.value(forKey: "sizeBytes") as? Int64 ?? 0,
            contentID: attachment.value(forKey: "contentID") as? String,
            inline: attachment.value(forKey: "inline") as? Bool ?? false
        )
    }
}
