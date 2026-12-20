// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// The active action a repeat press duplicates, if any. It is a duplicate only while the active
    /// action is still the newest intent for the thread and already covers every message the repeat
    /// targets. After an inverse (star, unstar, star), or once a reply arrived since the first
    /// archive, the repeat is a new intent; dropping it would let Gmail end in a state other than
    /// the one the row shows.
    func activeDuplicate(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND targetID == %@ AND status IN %@",
            accountID,
            targetID,
            Self.activeActionStatuses
        )
        request.sortDescriptors = Self.intentOrder.map { NSSortDescriptor(key: $0.key, ascending: false) }
        request.fetchLimit = 1
        guard let newest = try context.fetch(request).first,
              newest.value(forKey: "dedupeKey") as? String == dedupeKey
        else { return nil }
        if kind.mutatesWholeThread { return newest }
        let covered = decodeJSON(NativeUserActionPayload.self, from: newest.value(forKey: "payload") as? String)?
            .messageIDs ?? []
        return Set(payload.messageIDs).isSubset(of: covered) ? newest : nil
    }

    func existingAction(
        accountID: String,
        operationRequestID: UUID,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND operationRequestID == %@",
            accountID,
            operationRequestID.uuidString.uppercased()
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    func insertAction(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        operationRequestID: UUID?,
        executeAfter: Date?,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        let sequenceRequest = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        sequenceRequest.predicate = NSPredicate(format: "accountID == %@", accountID)
        sequenceRequest.sortDescriptors = [NSSortDescriptor(key: "sequence", ascending: false)]
        sequenceRequest.fetchLimit = 1
        let sequence = (try context.fetch(sequenceRequest).first?.value(forKey: "sequence") as? Int64 ?? 0) + 1

        let now = Date()
        let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
        action.setValue(UUID().uuidString, forKey: "actionID")
        action.setValue(accountID, forKey: "accountID")
        action.setValue(kind.rawValue, forKey: "kind")
        action.setValue("thread", forKey: "targetKind")
        action.setValue(targetID, forKey: "targetID")
        action.setValue(ActionStatus.pending.rawValue, forKey: "status")
        action.setValue(Int64(0), forKey: "tryCount")
        action.setValue(nil, forKey: "lastError")
        action.setValue(executeAfter, forKey: "executeAfter")
        action.setValue(dedupeKey, forKey: "dedupeKey")
        action.setValue(operationRequestID?.uuidString.uppercased(), forKey: "operationRequestID")
        action.setValue(encodeJSON(payload), forKey: "payload")
        action.setValue(sequence, forKey: "sequence")
        action.setValue(now, forKey: "createdAt")
        action.setValue(now, forKey: "updatedAt")
        return action
    }

    @discardableResult
    func updateThreadLabels(
        _ labels: [String],
        on thread: NSManagedObject,
        materializingIndex: Bool = true
    ) -> Bool {
        let normalized = Array(Set(labels)).sorted()
        let current = (decodeJSON(
            [String].self, from: thread.value(forKey: "labels") as? String
        ) ?? []).sorted()
        let changed = current != normalized
        if changed {
            thread.setValue(encodeJSON(normalized), forKey: "labels")
            let revision = thread.value(forKey: "mailboxMutationRevision") as? Int64 ?? 0
            thread.setValue(revision == Int64.max ? Int64.max : revision + 1, forKey: "mailboxMutationRevision")
        }
        if materializingIndex {
            materializeMailboxIndex(labels: normalized, on: thread)
        }
        return changed
    }

    /// A thread is archived when it is in none of the mailboxes that hide or own it. Sent-only
    /// threads are archived; the Sent mailbox reads `inSent`, not this flag.
    static func isArchived(_ labels: Set<String>) -> Bool {
        !labels.contains("INBOX") && !labels.contains("TRASH") && !labels.contains("SPAM")
    }

    func materializeMailboxIndex(labels: [String], on thread: NSManagedObject) {
        let labels = Set(labels)
        thread.setIfChanged(Self.isArchived(labels), forKey: "archived")
        thread.setIfChanged(labels.contains("STARRED"), forKey: "starred")
        thread.setIfChanged(labels.contains("INBOX"), forKey: "inInbox")
        thread.setIfChanged(labels.contains("SENT"), forKey: "inSent")
        thread.setIfChanged(labels.contains("DRAFT"), forKey: "inDraft")
        thread.setIfChanged(labels.contains("SPAM"), forKey: "inSpam")
        thread.setIfChanged(labels.contains("TRASH"), forKey: "inTrash")
        thread.setIfChanged(Int64(1), forKey: "mailboxIndexVersion")
    }

    func setThreadSnoozedUntil(
        _ snoozedUntil: Date?,
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        request.fetchLimit = 1
        if let thread = try context.fetch(request).first {
            thread.setValue(snoozedUntil, forKey: "snoozedUntil")
            thread.setValue(Date(), forKey: "updatedAt")
        }
    }

    func deleteSnoozedItems(
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        for item in try context.fetch(request) {
            context.delete(item)
        }
    }
}
