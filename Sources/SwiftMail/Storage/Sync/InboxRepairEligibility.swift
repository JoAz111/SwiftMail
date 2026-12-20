// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// True when an equivalent action is already pending/running/retrying for
    /// this account. Dedupe applies only to ACTIVE actions — a completed archive
    /// of a thread must never block archiving it again later.
    func hasActiveAction(accountID: String, dedupeKey: String, in context: NSManagedObjectContext) throws -> Bool {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND dedupeKey == %@ AND status IN %@",
            accountID, dedupeKey,
            [ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue]
        )
        request.fetchLimit = 1
        return try context.count(for: request) > 0
    }

    func isStillLegacyInboxProjectionCandidate(
        _ thread: NSManagedObject,
        candidate: LegacyInboxProjectionRepairCandidate,
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let currentLabels = (decodeJSON(
            [String].self,
            from: thread.value(forKey: "labels") as? String
        ) ?? []).sorted()
        guard currentLabels == candidate.expectedLabelIDs,
              currentLabels.contains("INBOX"),
              thread.value(forKey: "archived") as? Bool == true,
              thread.value(forKey: "mailboxMutationRevision") as? Int64 ?? 0
                == candidate.expectedMailboxMutationRevision,
              thread.value(forKey: "updatedAt") as? Date == candidate.expectedUpdatedAt,
              candidate.expectedUpdatedAt <= legacyInboxProjectionRepairCutoff
        else {
            return false
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "accountID == %@ AND targetID == %@",
                candidate.accountID,
                candidate.threadID
            ),
            NSPredicate(
                format: "kind IN %@ AND status IN %@",
                [
                    NativeActionKind.archive.rawValue,
                    NativeActionKind.markRead.rawValue,
                    NativeActionKind.markUnread.rawValue,
                ],
                [ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue]
            ),
        ])
        request.fetchLimit = 1
        return try context.count(for: request) == 0
    }

    /// A confirmed Gmail 404 is authoritative only after the same stale-row
    /// and active-action guard above has passed. Remove dependent cache
    /// artifacts with the thread so a later index migration cannot revive it.
    func deleteLegacyInboxProjectionThread(
        _ thread: NSManagedObject,
        accountID: String,
        in context: NSManagedObjectContext
    ) throws {
        guard let threadID = thread.value(forKey: "threadID") as? String else {
            throw MailPersistenceError.projectionBackfillFailed(
                NSError(domain: "swiftmail.legacy-inbox-repair", code: 4)
            )
        }
        let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
        messageRequest.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        for message in try context.fetch(messageRequest) {
            if let gmailMessageID = message.value(forKey: "gmailMessageID") as? String {
                try deleteMessageArtifacts(
                    accountID: accountID,
                    gmailMessageID: gmailMessageID,
                    in: context
                )
            }
            context.delete(message)
        }
        context.delete(thread)
    }
}
