// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func upsertSyncedThread(_ snapshot: MailSyncThreadSnapshot) throws {
        try upsertSyncedThreads([snapshot])
    }

    /// Commits one bounded Gmail page in a single Core Data transaction.
    /// Metadata paging can otherwise turn fifty network results into fifty
    /// SQLite saves and checkpoints, which is expensive on both CPU and power.
    func upsertSyncedThreads(_ snapshots: [MailSyncThreadSnapshot]) throws {
        guard !snapshots.isEmpty else { return }
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                try importThreads(snapshots, in: context)
                if context.hasChanges { try context.save() }
            }
        }
    }

    func importThreads(_ snapshots: [MailSyncThreadSnapshot], in context: NSManagedObjectContext) throws {
        guard !snapshots.isEmpty else { return }
        try upsertContacts(from: snapshots, in: context)
        for (accountID, accountSnapshots) in Dictionary(grouping: snapshots, by: \.accountID) {
            var rows = try SyncedPageRows(accountID: accountID, snapshots: accountSnapshots, in: context)
            for snapshot in accountSnapshots {
                try upsertSyncedThread(snapshot, rows: &rows, in: context)
            }
        }
    }

    /// Writes one snapshot using rows prefetched for its page. Every field is set only when it
    /// differs, so an idle pass that re-reads unchanged mail writes nothing and posts no change.
    private func upsertSyncedThread(
        _ snapshot: MailSyncThreadSnapshot,
        rows: inout SyncedPageRows,
        in context: NSManagedObjectContext
    ) throws {
        let existing = rows.threads[snapshot.threadID]
        // Reads complete out of order. Gmail's thread history ID only grows, so a snapshot older
        // than the stored one would overwrite newer confirmed state: drop it whole.
        if let existing,
           let incoming = snapshot.historyID.flatMap(UInt64.init),
           let stored = (existing.value(forKey: "historyID") as? String).flatMap(UInt64.init),
           incoming < stored {
            return
        }
        let thread = existing
            ?? NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
        rows.threads[snapshot.threadID] = thread
        thread.setIfChanged(snapshot.accountID, forKey: "accountID")
        thread.setIfChanged(snapshot.threadID, forKey: "threadID")
        thread.setIfChanged(snapshot.subject, forKey: "subject")
        thread.setIfChanged(snapshot.snippet, forKey: "snippet")
        thread.setIfChanged(encodeJSON(snapshot.labels), forKey: "confirmedLabels")
        // Fresh Gmail data resolves any legacy mailbox-index ambiguity for this row.
        thread.setIfChanged(Int64(1), forKey: "mailboxIndexVersion")
        thread.setIfChanged(snapshot.lastMessageAt, forKey: "lastMessageAt")
        thread.setIfChanged(snapshot.historyID, forKey: "historyID")

        let snapshotIDs = Set(snapshot.messages.map(\.gmailMessageID))
        let staleMessages = (rows.byThread[snapshot.threadID] ?? []).filter {
            $0.value(forKey: "threadID") as? String == snapshot.threadID
                && !snapshotIDs.contains($0.value(forKey: "gmailMessageID") as? String ?? "")
        }
        for message in staleMessages {
            let staleID = message.value(forKey: "gmailMessageID") as? String ?? ""
            try deleteMessageArtifacts(accountID: snapshot.accountID, gmailMessageID: staleID, in: context)
            context.delete(message)
            rows.messages[staleID] = nil
        }
        let imported = storeMessages(snapshot, rows: &rows, in: context)
        let projectionMessages = imported.rows
        rows.byThread[snapshot.threadID] = projectionMessages
        let messagesChanged = !staleMessages.isEmpty || imported.changed

        // The page may mix newly hydrated messages with older cached bodies.
        let hydratedAttachmentNames = snapshot.messages.flatMap { message in
            (rows.attachments[message.gmailMessageID] ?? []).compactMap { $0.value(forKey: "filename") as? String }
        }
        materializeThreadProjection(
            thread,
            messages: projectionMessages,
            attachmentNames: hydratedAttachmentNames
        )
        applyPredictions(thread: thread, actions: rows.actions[snapshot.threadID] ?? [], readEpoch: snapshot.fetchEpoch)
        if thread.hasChanges || messagesChanged {
            thread.setValue(Date(), forKey: "updatedAt")
        }
    }

    private func storeMessages(_ snapshot: MailSyncThreadSnapshot, rows: inout SyncedPageRows,
                               in context: NSManagedObjectContext) -> (rows: [NSManagedObject], changed: Bool) {
        let files = Dictionary(grouping: snapshot.attachments, by: \.gmailMessageID)
        var messagesChanged = false
        var projectionMessages: [NSManagedObject] = []
        for messageSnapshot in snapshot.messages {
            let messageID = messageSnapshot.gmailMessageID
            let savedMessage = rows.messages[messageID]
                ?? NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
            rows.messages[messageID] = savedMessage
            let fields: [(Any?, String)] = [
                (snapshot.accountID, "accountID"),
                (messageID, "gmailMessageID"),
                (messageSnapshot.threadID, "threadID"),
                (messageSnapshot.rfcMessageID, "rfcMessageID"),
                (messageSnapshot.inReplyTo, "inReplyTo"),
                (encodeJSON(messageSnapshot.references), "references"),
                (messageSnapshot.senderName, "senderName"),
                (messageSnapshot.senderEmail, "senderEmail"),
                (encodeRecipients(messageSnapshot.recipients), "recipients"),
                (messageSnapshot.date, "date"),
                (encodeJSON(messageSnapshot.labels), "labels"),
            ]
            if messageSnapshot.contentHydrated || savedMessage.isInserted {
                if savedMessage.setIfChanged(encodeJSON(messageSnapshot.calendarInvite), forKey: "calendarInvite") {
                    messagesChanged = true
                }
                if savedMessage.setIfChanged(messageSnapshot.bodyPreview, forKey: "bodyPreview") { messagesChanged = true }
            }
            for (value, key) in fields where savedMessage.setIfChanged(value, forKey: key) {
                messagesChanged = true
            }
            projectionMessages.append(savedMessage)

            // A metadata page deliberately has no body. Never replace an
            // already-hydrated message or its attachment rows with empties.
            guard messageSnapshot.contentHydrated else { continue }
            let content = rows.contents[messageID]
                ?? NSEntityDescription.insertNewObject(forEntityName: "MessageContent", into: context)
            rows.contents[messageID] = content
            content.setIfChanged(snapshot.accountID, forKey: "accountID")
            content.setIfChanged(messageID, forKey: "gmailMessageID")
            content.setIfChanged(messageSnapshot.bodyHTML, forKey: "bodyHTML")
            content.setIfChanged(messageSnapshot.bodyText, forKey: "bodyText")
            content.setIfChanged(messageSnapshot.sanitizedHTML, forKey: "sanitizedHTML")
            content.setIfChanged(MailHTMLSanitizer.sourceRevision, forKey: "sourceRevision")

            storeAttachments(files[messageID] ?? [], messageID: messageID, accountID: snapshot.accountID,
                             rows: &rows, in: context)
        }
        return (projectionMessages, messagesChanged)
    }

    private func storeAttachments(_ wanted: [MailSyncAttachmentSnapshot], messageID: String, accountID: String,
                                  rows: inout SyncedPageRows, in context: NSManagedObjectContext) {
        let stored = rows.attachments[messageID] ?? []
        guard Set(stored.map(Self.attachmentFingerprint)) != Set(wanted.map(Self.attachmentFingerprint))
            || stored.count != wanted.count
        else { return }
        stored.forEach(context.delete)
        rows.attachments[messageID] = wanted.map { attachmentSnapshot in
            let attachment = NSEntityDescription.insertNewObject(forEntityName: "Attachment", into: context)
            attachment.setValue(accountID, forKey: "accountID")
            attachment.setValue(attachmentSnapshot.gmailMessageID, forKey: "gmailMessageID")
            attachment.setValue(attachmentSnapshot.attachmentID, forKey: "attachmentID")
            attachment.setValue(attachmentSnapshot.filename, forKey: "filename")
            attachment.setValue(attachmentSnapshot.mimeType, forKey: "mimeType")
            attachment.setValue(attachmentSnapshot.sizeBytes, forKey: "sizeBytes")
            attachment.setValue(attachmentSnapshot.contentID, forKey: "contentID")
            attachment.setValue(attachmentSnapshot.inline, forKey: "inline")
            return attachment
        }
    }

    /// Identity of an attachment row for deciding whether a re-read changed it.
    private static func attachmentFingerprint(_ attachment: NSManagedObject) -> String {
        [
            attachment.value(forKey: "attachmentID") as? String ?? "",
            attachment.value(forKey: "filename") as? String ?? "",
            attachment.value(forKey: "mimeType") as? String ?? "",
            String(attachment.value(forKey: "sizeBytes") as? Int64 ?? 0),
            attachment.value(forKey: "contentID") as? String ?? "",
            String(attachment.value(forKey: "inline") as? Bool ?? false),
        ].joined(separator: "\u{0}")
    }

    private static func attachmentFingerprint(_ attachment: MailSyncAttachmentSnapshot) -> String {
        [
            attachment.attachmentID,
            attachment.filename,
            attachment.mimeType,
            String(attachment.sizeBytes),
            attachment.contentID ?? "",
            String(attachment.inline),
        ].joined(separator: "\u{0}")
    }
}

/// One sync page's existing rows, fetched up front so the write loop issues a handful of `IN`
/// fetches per page instead of one per thread, message, content row, and attachment set.
struct SyncedPageRows {
    var threads: [String: NSManagedObject]
    var messages: [String: NSManagedObject]
    var byThread: [String: [NSManagedObject]]
    let actions: [String: [NSManagedObject]]
    var contents: [String: NSManagedObject]
    var attachments: [String: [NSManagedObject]]

    init(accountID: String, snapshots: [MailSyncThreadSnapshot], in context: NSManagedObjectContext) throws {
        let threadIDs = Array(Set(snapshots.map(\.threadID)))
        let messageIDs = Array(Set(snapshots.flatMap { $0.messages.map(\.gmailMessageID) }))
        threads = try Self.rows("Thread", keyedBy: "threadID", NSPredicate(
            format: "accountID == %@ AND threadID IN %@", accountID, threadIDs
        ), in: context)
        messages = try Self.rows("Message", keyedBy: "gmailMessageID", NSPredicate(
            format: "accountID == %@ AND (threadID IN %@ OR gmailMessageID IN %@)", accountID, threadIDs, messageIDs
        ), in: context)
        byThread = Dictionary(grouping: messages.values) { $0.value(forKey: "threadID") as? String ?? "" }
        actions = try MailPersistenceController.pendingByThread(accountID: accountID, threadIDs: threadIDs, in: context)
        let writes = snapshots.flatMap { $0.messages.filter(\.contentHydrated).map(\.gmailMessageID) }
        contents = writes.isEmpty ? [:] : try Self.rows("MessageContent", keyedBy: "gmailMessageID", NSPredicate(
            format: "accountID == %@ AND gmailMessageID IN %@", accountID, writes
        ), in: context)
        let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
        attachmentRequest.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID IN %@", accountID, messageIDs
        )
        attachments = Dictionary(grouping: try context.fetch(attachmentRequest)) {
            $0.value(forKey: "gmailMessageID") as? String ?? ""
        }
    }

    static func rows(
        _ entityName: String,
        keyedBy key: String,
        _ predicate: NSPredicate,
        in context: NSManagedObjectContext
    ) throws -> [String: NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = predicate
        return try context.fetch(request).reduce(into: [:]) { $0[$1.value(forKey: key) as? String ?? ""] = $1 }
    }
}
