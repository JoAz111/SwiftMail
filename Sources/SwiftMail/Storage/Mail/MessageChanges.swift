// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Applies Gmail history label changes to cached messages without refetching their threads.
    /// A record at or below a thread's stored history ID is already contained in it and skipped.
    /// Threads whose thread or message is not cached are returned for the caller to fetch.
    ///
    /// - Parameter fetchEpoch: The `beginSyncRead` epoch taken before the history page was read;
    ///   intents Gmail accepted before it retire, exactly as for a fetched snapshot.
    func applyHistoryLabelDeltas(
        accountID: String,
        _ deltas: [MailHistoryLabelDelta],
        fetchEpoch: Int64, partial: Bool = false
    ) throws -> MailHistoryApplication {
        guard !deltas.isEmpty else {
            return MailHistoryApplication(changedThreadIDs: [], threadsNeedingFetch: [])
        }
        return try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                let threadIDs = Array(Set(deltas.map(\.threadID)))
                let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                threadRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@", accountID, threadIDs
                )
                let threads = try context.fetch(threadRequest).reduce(into: [String: NSManagedObject]()) {
                    $0[$1.value(forKey: "threadID") as? String ?? ""] = $1
                }
                let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
                messageRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@", accountID, threadIDs
                )
                let messages = try context.fetch(messageRequest).reduce(into: [String: NSManagedObject]()) {
                    $0[$1.value(forKey: "gmailMessageID") as? String ?? ""] = $1
                }
                // A thread with any unappliable delta is refetched whole; applying the rest first
                // would leave it half-updated if that fetch then fails.
                var needsFetch = Set(deltas.filter { delta in
                    threads[delta.threadID] == nil
                        || decodeJSON([String].self, from: messages[delta.messageID]?.value(forKey: "labels") as? String) == nil
                }.map(\.threadID))

                // A page is a prefix of history, not confirmation of an action
                // accepted before the HTTP request. Verify those threads directly.
                if partial {
                    let actions = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    actions.predicate = NSPredicate(
                        format: "accountID == %@ AND targetID IN %@ AND awaitingSyncEcho == YES",
                        accountID, threadIDs
                    )
                    needsFetch.formUnion(try context.fetch(actions).compactMap { $0.value(forKey: "targetID") as? String })
                }

                var newestApplied: [String: UInt64] = [:]
                for delta in deltas where !needsFetch.contains(delta.threadID) {
                    guard let thread = threads[delta.threadID], let message = messages[delta.messageID] else { continue }
                    let stored = (thread.value(forKey: "historyID") as? String).flatMap(UInt64.init) ?? 0
                    guard delta.historyID > stored else { continue }
                    var labels = Set(decodeJSON([String].self, from: message.value(forKey: "labels") as? String) ?? [])
                    labels.formUnion(delta.added)
                    labels.subtract(delta.removed)
                    message.setIfChanged(encodeJSON(labels.sorted()), forKey: "labels")
                    newestApplied[delta.threadID] = max(newestApplied[delta.threadID] ?? 0, delta.historyID)
                }

                for (threadID, historyID) in newestApplied {
                    guard let thread = threads[threadID] else { continue }
                    let union = messages.values
                        .filter { $0.value(forKey: "threadID") as? String == threadID }
                        .flatMap { decodeJSON([String].self, from: $0.value(forKey: "labels") as? String) ?? [] }
                    thread.setIfChanged(encodeJSON(Array(Set(union)).sorted()), forKey: "confirmedLabels")
                    thread.setIfChanged(String(historyID), forKey: "historyID")
                    try retireEchoedIntents(accountID: accountID, threadID: threadID, readEpoch: fetchEpoch, in: context)
                    try recomputePredictedLabels(thread: thread, in: context)
                    thread.setValue(Date(), forKey: "updatedAt")
                }
                if context.hasChanges { try context.save() }
                return MailHistoryApplication(
                    changedThreadIDs: Set(newestApplied.keys),
                    threadsNeedingFetch: needsFetch
                )
            }
        }
    }

    /// Removes a thread Gmail no longer has (a permanent 404) with its messages and their content.
    func deleteThread(accountID: String, threadID: String) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                try deleteThread(accountID: accountID, threadID: threadID, in: context)
                if context.hasChanges { try context.save() }
            }
        }
    }

    func deleteThread(accountID: String, threadID: String, in context: NSManagedObjectContext) throws {
        let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
        messageRequest.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@", accountID, threadID
        )
        for message in try context.fetch(messageRequest) {
            if let gmailMessageID = message.value(forKey: "gmailMessageID") as? String {
                try deleteMessageArtifacts(accountID: accountID, gmailMessageID: gmailMessageID, in: context)
            }
            context.delete(message)
        }
        let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        threadRequest.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@", accountID, threadID
        )
        for thread in try context.fetch(threadRequest) {
            context.delete(thread)
        }
    }

    func insertLocalSentMessage(
        accountID: String,
        result: SentMessageResult,
        recipients: [MessageRecipient],
        references: [String]
    ) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                threadRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID == %@",
                    accountID,
                    result.threadID
                )
                let thread = try context.fetch(threadRequest).first
                    ?? NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
                let existingLabels = decodeJSON(
                    [String].self, from: thread.value(forKey: "labels") as? String
                ) ?? []
                localSentLabelReadObserver()
                let labels = mergedLabels(existingLabels, adding: "SENT")
                let preview = htmlPreview(result.bodyHTML)
                let sanitizedHTML = MailHTMLSanitizer.sanitize(result.bodyHTML)

                thread.setValue(accountID, forKey: "accountID")
                thread.setValue(result.threadID, forKey: "threadID")
                thread.setValue(result.subject, forKey: "subject")
                thread.setValue(preview, forKey: "snippet")
                updateThreadLabels(labels, on: thread)
                thread.setValue(thread.value(forKey: "unread") as? Bool ?? false, forKey: "unread")
                thread.setValue(thread.value(forKey: "starred") as? Bool ?? false, forKey: "starred")
                thread.setValue(thread.value(forKey: "archived") as? Bool ?? false, forKey: "archived")
                thread.setValue(result.date, forKey: "lastMessageAt")
                thread.setValue(thread.value(forKey: "historyID") as? String, forKey: "historyID")
                thread.setValue(Date(), forKey: "updatedAt")
                try storeSentContent(result, accountID: accountID, references: references, recipients: recipients,
                                     preview: preview, sanitizedHTML: sanitizedHTML, in: context)
                try recomputeThreadProjection(thread, accountID: accountID, threadID: result.threadID, in: context)
                if context.hasChanges { try context.save() }
            }
        }
    }

    private func storeSentContent(_ result: SentMessageResult, accountID: String, references: [String],
                                  recipients: [MessageRecipient], preview: String, sanitizedHTML: String,
                                  in context: NSManagedObjectContext) throws {
        let message = try fetchOrInsertMessage(
            accountID: accountID, gmailMessageID: result.gmailMessageID,
            entityName: "Message", in: context
        )
        message.setValue(accountID, forKey: "accountID")
        message.setValue(result.gmailMessageID, forKey: "gmailMessageID")
        message.setValue(result.threadID, forKey: "threadID")
        message.setValue(result.rfcMessageID, forKey: "rfcMessageID")
        message.setValue(references.last, forKey: "inReplyTo")
        message.setValue(encodeJSON(references), forKey: "references")
        message.setValue(nil, forKey: "senderName")
        message.setValue(result.senderEmail, forKey: "senderEmail")
        message.setValue(encodeRecipients(recipients), forKey: "recipients")
        message.setValue(result.date, forKey: "date")
        message.setValue(encodeJSON(["SENT"]), forKey: "labels")
        message.setValue(preview, forKey: "bodyPreview")

        try upsertContacts(
            candidates: contactCandidates(
                accountID: accountID, senderName: nil, senderEmail: result.senderEmail,
                recipients: recipients, date: result.date
            ),
            in: context
        )

        let content = try fetchOrInsertMessage(
            accountID: accountID, gmailMessageID: result.gmailMessageID,
            entityName: "MessageContent", in: context
        )
        content.setValue(accountID, forKey: "accountID")
        content.setValue(result.gmailMessageID, forKey: "gmailMessageID")
        content.setValue(result.bodyHTML, forKey: "bodyHTML")
        content.setValue(preview.isEmpty ? nil : preview, forKey: "bodyText")
        content.setValue(sanitizedHTML, forKey: "sanitizedHTML")
        content.setValue(MailHTMLSanitizer.sourceRevision, forKey: "sourceRevision")

    }
}
