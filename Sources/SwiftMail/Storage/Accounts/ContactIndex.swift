// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Builds the account contact index once after the lightweight model adds
    /// it. This work runs on a utility task and never occurs in autocomplete.
    func backfillContactIndexIfNeeded(accountID: String) throws {
        let context = newBackgroundContext()
        var capturedError: Error?
        context.performAndWait {
            do {
                let markerKey = "contact_index_backfill_v1"
                let markerRequest = NSFetchRequest<NSManagedObject>(entityName: "Meta")
                markerRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND key == %@",
                    accountID,
                    markerKey
                )
                markerRequest.fetchLimit = 1
                if try context.fetch(markerRequest).first?.value(forKey: "value") as? String == "complete" {
                    return
                }

                let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
                request.predicate = NSPredicate(format: "accountID == %@", accountID)
                request.sortDescriptors = [
                    NSSortDescriptor(key: "date", ascending: true),
                    NSSortDescriptor(key: "gmailMessageID", ascending: true),
                ]
                request.fetchBatchSize = 500
                var candidates: [String: IndexedContactCandidate] = [:]
                for message in try context.fetch(request) {
                    let date = message.value(forKey: "date") as? Date ?? .distantPast
                    for candidate in contactCandidates(
                        accountID: accountID,
                        senderName: message.value(forKey: "senderName") as? String,
                        senderEmail: message.value(forKey: "senderEmail") as? String,
                        recipients: decodeRecipients(from: message.value(forKey: "recipients") as? String),
                        date: date
                    ) {
                        mergeContactCandidate(candidate, into: &candidates)
                    }
                }
                try upsertContacts(candidates: Array(candidates.values), in: context)
                let marker = try context.fetch(markerRequest).first
                    ?? NSEntityDescription.insertNewObject(forEntityName: "Meta", into: context)
                marker.setValue(accountID, forKey: "accountID")
                marker.setValue(markerKey, forKey: "key")
                marker.setValue("complete", forKey: "value")
                if context.hasChanges { try context.save() }
            } catch {
                context.rollback()
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
    }

    func upsertContacts(
        from snapshots: [MailSyncThreadSnapshot],
        in context: NSManagedObjectContext
    ) throws {
        var candidates: [String: IndexedContactCandidate] = [:]
        for snapshot in snapshots {
            for message in snapshot.messages {
                for candidate in contactCandidates(
                    accountID: snapshot.accountID,
                    senderName: message.senderName,
                    senderEmail: message.senderEmail,
                    recipients: message.recipients,
                    date: message.date
                ) {
                    mergeContactCandidate(candidate, into: &candidates)
                }
            }
        }
        try upsertContacts(candidates: Array(candidates.values), in: context)
    }

    func contactCandidates(
        accountID: String,
        senderName: String?,
        senderEmail: String?,
        recipients: [MessageRecipient],
        date: Date
    ) -> [IndexedContactCandidate] {
        var candidates: [IndexedContactCandidate] = []
        func append(email rawEmail: String?, name rawName: String?) {
            guard let rawEmail else { return }
            let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !email.isEmpty else { return }
            let trimmedName = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName?.isEmpty == false ? trimmedName : nil
            candidates.append(IndexedContactCandidate(
                accountID: accountID,
                email: email,
                displayName: name,
                firstSeenAt: date,
                nameSeenAt: name == nil ? nil : date,
                lastSeenAt: date
            ))
        }
        append(email: senderEmail, name: senderName)
        for recipient in recipients {
            append(email: recipient.email, name: recipient.name)
        }
        return candidates
    }

    private func mergeContactCandidate(
        _ candidate: IndexedContactCandidate,
        into candidates: inout [String: IndexedContactCandidate]
    ) {
        let key = candidate.accountID + "\u{0}" + candidate.email
        guard var existing = candidates[key] else {
            candidates[key] = candidate
            return
        }
        existing.firstSeenAt = min(existing.firstSeenAt, candidate.firstSeenAt)
        existing.lastSeenAt = max(existing.lastSeenAt, candidate.lastSeenAt)
        if let candidateName = candidate.displayName,
           existing.nameSeenAt == nil || candidate.firstSeenAt < existing.nameSeenAt! {
            existing.displayName = candidateName
            existing.nameSeenAt = candidate.firstSeenAt
        }
        candidates[key] = existing
    }

    func upsertContacts(
        candidates: [IndexedContactCandidate],
        in context: NSManagedObjectContext
    ) throws {
        for group in Dictionary(grouping: candidates, by: \.accountID) {
            let emails = group.value.map(\.email)
            guard !emails.isEmpty else { continue }
            let request = NSFetchRequest<NSManagedObject>(entityName: "ContactIndex")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", group.key),
                NSPredicate(format: "email IN %@", emails),
            ])
            var existingByEmail = Dictionary(uniqueKeysWithValues: try context.fetch(request).compactMap {
                row -> (String, NSManagedObject)? in
                guard let email = row.value(forKey: "email") as? String else { return nil }
                return (email, row)
            })
            for candidate in group.value {
                let row = existingByEmail[candidate.email]
                    ?? NSEntityDescription.insertNewObject(forEntityName: "ContactIndex", into: context)
                existingByEmail[candidate.email] = row
                let storedFirstSeen = row.isInserted
                    ? candidate.firstSeenAt
                    : row.value(forKey: "firstSeenAt") as? Date ?? candidate.firstSeenAt
                let storedLastSeen = row.isInserted
                    ? candidate.lastSeenAt
                    : row.value(forKey: "lastSeenAt") as? Date ?? candidate.lastSeenAt
                let storedNameSeen = row.value(forKey: "nameSeenAt") as? Date
                let shouldReplaceName = candidate.displayName != nil
                    && (storedNameSeen == nil || candidate.nameSeenAt! < storedNameSeen!)
                row.setValue(candidate.accountID, forKey: "accountID")
                row.setValue(candidate.email, forKey: "email")
                row.setValue(candidate.email, forKey: "normalizedEmail")
                if shouldReplaceName || row.isInserted {
                    row.setValue(candidate.displayName, forKey: "displayName")
                    row.setValue(candidate.displayName?.lowercased() ?? "", forKey: "normalizedName")
                    row.setValue(candidate.nameSeenAt, forKey: "nameSeenAt")
                }
                row.setValue(min(storedFirstSeen, candidate.firstSeenAt), forKey: "firstSeenAt")
                row.setValue(max(storedLastSeen, candidate.lastSeenAt), forKey: "lastSeenAt")
            }
        }
    }
}
