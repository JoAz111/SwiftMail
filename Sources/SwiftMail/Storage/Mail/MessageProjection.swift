// SPDX-License-Identifier: MIT

import MailFormats
import CoreData
import Foundation

extension MailPersistenceController {
    /// Dictionary fetches avoid materializing previous HTML during a history pass.
    func hydratedMessageIDs(accountID: String, threadIDs: [String]) throws -> [String: Set<String>] {
        guard !threadIDs.isEmpty else { return [:] }
        let context = projectionContext
        return try context.performAndWait {
            let messages = NSFetchRequest<NSDictionary>(entityName: "Message")
            messages.resultType = .dictionaryResultType
            messages.propertiesToFetch = ["threadID", "gmailMessageID"]
            messages.predicate = NSPredicate(format: "accountID == %@ AND threadID IN %@", accountID, threadIDs)
            let rows = try context.fetch(messages)
            var result = [String: Set<String>]()
            let content = NSFetchRequest<NSDictionary>(entityName: "MessageContent")
            content.resultType = .dictionaryResultType
            content.propertiesToFetch = ["gmailMessageID"]
            for start in stride(from: 0, to: rows.count, by: 400) {
                let batch = rows[start...].prefix(400)
                let ids = batch.compactMap { $0["gmailMessageID"] as? String }
                content.predicate = NSPredicate(
                    format: "accountID == %@ AND gmailMessageID IN %@ AND sourceRevision >= %lld",
                    accountID, ids, MailHTMLSanitizer.sourceRevision
                )
                let hydrated = Set(try context.fetch(content).compactMap { $0["gmailMessageID"] as? String })
                for row in batch {
                    guard let thread = row["threadID"] as? String, let id = row["gmailMessageID"] as? String,
                          hydrated.contains(id) else { continue }
                    result[thread, default: []].insert(id)
                }
            }
            return result
        }
    }

    /// Metadata-only pages persist headers without creating MessageContent.
    /// This count-based probe lets the engine lazily hydrate a thread exactly
    /// once when it is about to be shown.
    func threadRequiresContentHydration(accountID: String, threadID: String) throws -> Bool {
        let context = projectionContext
        return try context.performAndWait {
            let messageRequest = NSFetchRequest<NSDictionary>(entityName: "Message")
            messageRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            messageRequest.resultType = .dictionaryResultType
            messageRequest.propertiesToFetch = ["gmailMessageID"]
            let messageIDs = try context.fetch(messageRequest).compactMap {
                $0["gmailMessageID"] as? String
            }
            guard !messageIDs.isEmpty else { return false }

            let contentRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "MessageContent")
            contentRequest.resultType = .countResultType
            contentRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "gmailMessageID IN %@", messageIDs),
                NSPredicate(
                    format: "sourceRevision >= %lld",
                    MailHTMLSanitizer.sourceRevision
                ),
            ])
            return try context.count(for: contentRequest) < messageIDs.count
        }
    }

    /// True when every message has a safe local fallback, even if that content
    /// predates the source-preserving HTML revision and should refresh later.
    func threadHasCompleteLocalContent(accountID: String, threadID: String) throws -> Bool {
        let context = projectionContext
        return try context.performAndWait {
            let messageRequest = NSFetchRequest<NSDictionary>(entityName: "Message")
            messageRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            messageRequest.resultType = .dictionaryResultType
            messageRequest.propertiesToFetch = ["gmailMessageID"]
            let messageIDs = try context.fetch(messageRequest).compactMap {
                $0["gmailMessageID"] as? String
            }
            guard !messageIDs.isEmpty else { return false }

            let contentRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "MessageContent")
            contentRequest.resultType = .countResultType
            contentRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "gmailMessageID IN %@", messageIDs),
            ])
            return try context.count(for: contentRequest) == messageIDs.count
        }
    }

    func messageProjection(accountID: String, threadID: String, limit: Int? = nil) throws -> [MailMessage] {
        let context = projectionContext
        return try context.performAndWait {
            try projectedMessages(
                accountID: accountID,
                threadID: threadID,
                limit: limit,
                in: context
            )
        }
    }

    func readingPaneProjection(accountID: String, threadID: String) throws -> ReadingPaneSnapshot {
        let context = projectionContext
        return try context.performAndWait {
            let messages = try projectedMessages(
                accountID: accountID,
                threadID: threadID,
                limit: nil,
                in: context
            )
            let messageIDs = messages.map(\.id)
            guard !messageIDs.isEmpty else {
                return ReadingPaneSnapshot(messages: [], attachmentsByMessageID: [:])
            }
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "gmailMessageID IN %@", messageIDs),
            ])
            request.sortDescriptors = [
                NSSortDescriptor(key: "gmailMessageID", ascending: true),
                NSSortDescriptor(key: "filename", ascending: true),
            ]
            var attachmentsByMessageID = Dictionary(
                uniqueKeysWithValues: messageIDs.map { ($0, [MessageAttachment]()) }
            )
            for attachment in try context.fetch(request) {
                guard let item = projectedAttachment(from: attachment) else { continue }
                attachmentsByMessageID[item.messageID, default: []].append(item)
            }
            return ReadingPaneSnapshot(
                messages: messages,
                attachmentsByMessageID: attachmentsByMessageID
            )
        }
    }

    private func projectedMessages(
        accountID: String,
        threadID: String,
        limit: Int?,
        in context: NSManagedObjectContext
    ) throws -> [MailMessage] {
        let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        threadRequest.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        threadRequest.fetchLimit = 1
        let subject = try context.fetch(threadRequest).first?.value(forKey: "subject") as? String ?? ""

        let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        if let limit { request.fetchLimit = max(1, limit) }
        let messages = try context.fetch(request)
        let messageIDs = messages.compactMap {
            $0.value(forKey: "gmailMessageID") as? String
        }
        var contentByMessageID: [String: NSManagedObject] = [:]
        if !messageIDs.isEmpty {
            let contentRequest = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
            contentRequest.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID IN %@",
                accountID,
                messageIDs
            )
            contentRequest.fetchLimit = messageIDs.count
            for content in try context.fetch(contentRequest) {
                guard let messageID = content.value(forKey: "gmailMessageID") as? String else { continue }
                contentByMessageID[messageID] = content
            }
        }
        return messages.map { message in
            let messageID = message.value(forKey: "gmailMessageID") as? String ?? ""
            return projectedMessage(
                from: message,
                threadID: threadID,
                subject: subject,
                content: contentByMessageID[messageID]
            )
        }
    }

    /// Returns only the newest message row for a thread. The Gmail ID
    /// tiebreak makes equal-timestamp imports deterministic without loading
    /// the full conversation merely to forward its final message.
    func latestMessageProjection(accountID: String, threadID: String) throws -> MailMessage? {
        let context = projectionContext
        return try context.performAndWait {
            let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            threadRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            threadRequest.fetchLimit = 1
            let subject = try context.fetch(threadRequest).first?.value(forKey: "subject") as? String ?? ""

            let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "date", ascending: false),
                NSSortDescriptor(key: "gmailMessageID", ascending: false),
            ]
            request.fetchLimit = 1
            guard let message = try context.fetch(request).first else { return nil }
            return try projectedMessage(
                from: message,
                accountID: accountID,
                threadID: threadID,
                subject: subject,
                in: context
            )
        }
    }

    private func projectedMessage(
        from message: NSManagedObject,
        accountID: String,
        threadID: String,
        subject: String,
        in context: NSManagedObjectContext
    ) throws -> MailMessage {
        let gmailMessageID = message.value(forKey: "gmailMessageID") as? String ?? ""
        let content = try fetchMessageContent(
            accountID: accountID,
            gmailMessageID: gmailMessageID,
            in: context
        )
        return projectedMessage(
            from: message,
            threadID: threadID,
            subject: subject,
            content: content
        )
    }

    private func projectedMessage(
        from message: NSManagedObject,
        threadID: String,
        subject: String,
        content: NSManagedObject?
    ) -> MailMessage {
        let gmailMessageID = message.value(forKey: "gmailMessageID") as? String ?? ""
        let date = message.value(forKey: "date") as? Date ?? .distantPast
        let labels = decodeJSON(
            [String].self,
            from: message.value(forKey: "labels") as? String
        ) ?? []
        return MailMessage(
            id: gmailMessageID,
            threadID: threadID,
            senderName: message.value(forKey: "senderName") as? String,
            senderEmail: message.value(forKey: "senderEmail") as? String,
            subject: subject,
            timestamp: Int64(date.timeIntervalSince1970),
            bodyHTML: (content?.value(forKey: "sanitizedHTML") as? String)
                ?? (content?.value(forKey: "bodyHTML") as? String)
                ?? "",
            bodyText: content?.value(forKey: "bodyText") as? String,
            rfcMessageID: message.value(forKey: "rfcMessageID") as? String,
            inReplyTo: message.value(forKey: "inReplyTo") as? String,
            references: decodeJSON(
                [String].self,
                from: message.value(forKey: "references") as? String
            ) ?? [],
            gmailMessageID: gmailMessageID,
            recipients: decodeRecipients(from: message.value(forKey: "recipients") as? String),
            calendarInvite: decodeJSON(
                ICSInvite.self,
                from: message.value(forKey: "calendarInvite") as? String
            ),
            summaryText: content?.value(forKey: "summaryText") as? String,
            isDraft: labels.contains("DRAFT")
        )
    }
}
