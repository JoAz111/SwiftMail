// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func upsertSnoozedItem(accountID: String, threadID: String, until: Date) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    let item = try context.fetch(request).first
                        ?? NSEntityDescription.insertNewObject(forEntityName: "SnoozedItem", into: context)
                    item.setValue(accountID, forKey: "accountID")
                    item.setValue(threadID, forKey: "threadID")
                    item.setValue(until, forKey: "snoozedUntil")
                    item.setValue(item.value(forKey: "createdAt") as? Date ?? Date(), forKey: "createdAt")
                    try setThreadSnoozedUntil(until, accountID: accountID, threadID: threadID, in: context)
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func removeSnoozedItem(accountID: String, threadID: String) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    for item in try context.fetch(request) {
                        context.delete(item)
                    }
                    try setThreadSnoozedUntil(nil, accountID: accountID, threadID: threadID, in: context)
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func upsertFollowUpReminder(_ reminder: FollowUpReminder) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        reminder.accountID,
                        reminder.threadID
                    )
                    request.fetchLimit = 1
                    let row = try context.fetch(request).first
                        ?? NSEntityDescription.insertNewObject(
                            forEntityName: "FollowUpReminder",
                            into: context
                        )
                    row.setValue(reminder.accountID, forKey: "accountID")
                    row.setValue(reminder.threadID, forKey: "threadID")
                    row.setValue(reminder.createdAt, forKey: "createdAt")
                    row.setValue(reminder.dueAt, forKey: "dueAt")
                    row.setValue(reminder.senderIdentity.lowercased(), forKey: "senderIdentity")
                    let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    threadRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        reminder.accountID,
                        reminder.threadID
                    )
                    threadRequest.fetchLimit = 1
                    if let thread = try context.fetch(threadRequest).first {
                        thread.setValue(reminder.dueAt, forKey: "followUpDueAt")
                        thread.setValue(false, forKey: "followUp")
                    }
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    func followUpReminder(accountID: String, threadID: String) throws -> FollowUpReminder? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.fetchLimit = 1
            return try context.fetch(request).first.flatMap(followUpReminder(from:))
        }
    }

    func dueFollowUpReminders(accountID: String, now: Date, limit: Int) throws -> [FollowUpReminder] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND dueAt <= %@",
                accountID,
                now as NSDate
            )
            request.sortDescriptors = [NSSortDescriptor(key: "dueAt", ascending: true)]
            request.fetchLimit = max(1, min(limit, 100))
            return try context.fetch(request).compactMap(followUpReminder(from:))
        }
    }

    func removeFollowUpReminder(
        accountID: String,
        threadID: String,
        clearResurfacedFlag: Bool = true
    ) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    for row in try context.fetch(request) { context.delete(row) }
                    if clearResurfacedFlag {
                        let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                        threadRequest.predicate = NSPredicate(
                            format: "accountID == %@ AND threadID == %@",
                            accountID,
                            threadID
                        )
                        threadRequest.fetchLimit = 1
                        try context.fetch(threadRequest).first?.setValue(false, forKey: "followUp")
                    }
                    let dueThreadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    dueThreadRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    dueThreadRequest.fetchLimit = 1
                    try context.fetch(dueThreadRequest).first?.setValue(nil, forKey: "followUpDueAt")
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    /// Resurfaces a due follow-up and stages its unsnooze intent in the same transaction.
    func prepareFollowUpResurface(
        _ reminder: FollowUpReminder,
        messageIDs: [String],
        requestID: UUID
    ) throws -> FollowUpResurfaceRollback? {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var rollback: FollowUpResurfaceRollback?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        reminder.accountID,
                        reminder.threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else { return }
                    try adoptVisibleLabelsAsConfirmedIfUnknown(thread: thread, in: context)
                    let payload = NativeUserActionPayload(threadID: reminder.threadID, messageIDs: messageIDs, until: nil)
                    let intent = try activeDuplicate(
                        accountID: reminder.accountID,
                        kind: .unsnooze,
                        targetID: reminder.threadID,
                        dedupeKey: "unsnooze:\(reminder.threadID)",
                        payload: payload,
                        in: context
                    ) ?? insertAction(
                        accountID: reminder.accountID,
                        kind: .unsnooze,
                        targetID: reminder.threadID,
                        dedupeKey: "unsnooze:\(reminder.threadID)",
                        payload: payload,
                        operationRequestID: requestID,
                        executeAfter: nil,
                        in: context
                    )
                    rollback = FollowUpResurfaceRollback(
                        accountID: reminder.accountID,
                        threadID: reminder.threadID,
                        stagedActionID: intent.isInserted ? intent.value(forKey: "actionID") as? String : nil,
                        snoozedUntil: thread.value(forKey: "snoozedUntil") as? Date,
                        wasFollowUp: thread.value(forKey: "followUp") as? Bool ?? false,
                        scheduledDueAt: thread.value(forKey: "followUpDueAt") as? Date
                    )
                    try recomputePredictedLabels(thread: thread, in: context)
                    thread.setValue(nil, forKey: "snoozedUntil")
                    thread.setValue(true, forKey: "followUp")
                    thread.setValue(nil, forKey: "followUpDueAt")
                    thread.setValue(Date(), forKey: "updatedAt")
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return rollback
        }
    }

    func rollbackFollowUpResurface(_ rollback: FollowUpResurfaceRollback) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        rollback.accountID,
                        rollback.threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else { return }
                    if let stagedActionID = rollback.stagedActionID,
                       let staged = try? fetchAction(actionID: stagedActionID, in: context),
                       staged.value(forKey: "status") as? String == ActionStatus.pending.rawValue {
                        context.delete(staged)
                    }
                    try recomputePredictedLabels(thread: thread, in: context)
                    thread.setValue(rollback.snoozedUntil, forKey: "snoozedUntil")
                    thread.setValue(rollback.wasFollowUp, forKey: "followUp")
                    thread.setValue(rollback.scheduledDueAt, forKey: "followUpDueAt")
                    thread.setValue(Date(), forKey: "updatedAt")
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    private func followUpReminder(from row: NSManagedObject) -> FollowUpReminder? {
        guard let accountID = row.value(forKey: "accountID") as? String,
              let threadID = row.value(forKey: "threadID") as? String,
              let createdAt = row.value(forKey: "createdAt") as? Date,
              let dueAt = row.value(forKey: "dueAt") as? Date,
              let senderIdentity = row.value(forKey: "senderIdentity") as? String
        else { return nil }
        return FollowUpReminder(
            accountID: accountID,
            threadID: threadID,
            createdAt: createdAt,
            dueAt: dueAt,
            senderIdentity: senderIdentity
        )
    }
}
