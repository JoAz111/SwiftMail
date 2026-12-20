// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    private func includeThread(_ thread: NSManagedObject, in mailbox: Mailbox) -> Bool {
        let labels = decodeJSON([String].self, from: thread.value(forKey: "labels") as? String) ?? []
        let archived = thread.value(forKey: "archived") as? Bool ?? false
        let snoozedUntil = thread.value(forKey: "snoozedUntil") as? Date
        let isSpam = labels.contains("SPAM")
        let isTrash = labels.contains("TRASH")
        switch mailbox {
        case .inbox:
            return labels.contains("INBOX") && !archived && !isSpam && !isTrash && snoozedUntil == nil
        case .sent:
            return labels.contains("SENT")
        case .starred:
            return labels.contains("STARRED")
        case .allMail:
            return !isSpam
                && !isTrash
        case .spam:
            return isSpam
        case .trash:
            return isTrash
        case .snoozed:
            return snoozedUntil != nil
        case .drafts:
            return labels.contains("DRAFT")
        }
    }

    func mailboxThreadPredicate(accountID: String, mailbox: Mailbox) -> NSPredicate {
        let account = NSPredicate(format: "accountID == %@", accountID)
        let hasLabel: (String) -> NSPredicate = { label in
            NSPredicate(format: "labels CONTAINS %@", "\"\(label)\"")
        }
        let lacksLabel: (String) -> NSPredicate = { label in
            NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "labels == nil"),
                NSCompoundPredicate(notPredicateWithSubpredicate: hasLabel(label)),
            ])
        }
        let migrated = NSPredicate(format: "mailboxIndexVersion == 1")
        let legacy = NSPredicate(format: "mailboxIndexVersion != 1")
        let indexedOrLegacy: (NSPredicate, NSPredicate) -> NSPredicate = { indexed, legacyPredicate in
            NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSCompoundPredicate(andPredicateWithSubpredicates: [migrated, indexed]),
                NSCompoundPredicate(andPredicateWithSubpredicates: [legacy, legacyPredicate]),
            ])
        }
        let mailboxPredicate: NSPredicate
        switch mailbox {
        case .inbox:
            let common = [
                NSPredicate(format: "archived == NO"),
                NSPredicate(format: "snoozedUntil == nil"),
            ]
            mailboxPredicate = indexedOrLegacy(
                NSCompoundPredicate(andPredicateWithSubpredicates: common + [
                    NSPredicate(format: "inInbox == YES"),
                    NSPredicate(format: "inSpam == NO"),
                    NSPredicate(format: "inTrash == NO"),
                ]),
                NSCompoundPredicate(andPredicateWithSubpredicates: common + [
                hasLabel("INBOX"),
                lacksLabel("SPAM"),
                lacksLabel("TRASH"),
                ])
            )
        case .sent:
            mailboxPredicate = indexedOrLegacy(NSPredicate(format: "inSent == YES"), hasLabel("SENT"))
        case .starred:
            mailboxPredicate = NSPredicate(format: "starred == YES")
        case .allMail:
            mailboxPredicate = indexedOrLegacy(
                NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "inSpam == NO"),
                    NSPredicate(format: "inTrash == NO"),
                ]),
                NSCompoundPredicate(andPredicateWithSubpredicates: [
                    lacksLabel("SPAM"), lacksLabel("TRASH"),
                ])
            )
        case .spam:
            mailboxPredicate = indexedOrLegacy(NSPredicate(format: "inSpam == YES"), hasLabel("SPAM"))
        case .trash:
            mailboxPredicate = indexedOrLegacy(NSPredicate(format: "inTrash == YES"), hasLabel("TRASH"))
        case .snoozed:
            mailboxPredicate = NSPredicate(format: "snoozedUntil != nil")
        case .drafts:
            mailboxPredicate = indexedOrLegacy(NSPredicate(format: "inDraft == YES"), hasLabel("DRAFT"))
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [account, mailboxPredicate])
    }
}
