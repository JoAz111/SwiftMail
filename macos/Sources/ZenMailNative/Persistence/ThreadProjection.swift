// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    private func threadProjectionsInBatches(
        from threads: [NSManagedObject],
        in context: NSManagedObjectContext
    ) throws -> [MailThread] {
        var rows: [MailThread] = []
        for start in stride(from: 0, to: threads.count, by: 50) {
            let end = min(start + 50, threads.count)
            rows.append(contentsOf: try threadProjections(
                from: Array(threads[start..<end]),
                in: context
            ))
        }
        return rows
    }

    func threadProjections(
        from threads: [NSManagedObject],
        in context: NSManagedObjectContext
    ) throws -> [MailThread] {
        guard let accountID = threads.first?.value(forKey: "accountID") as? String else { return [] }
        let staleThreadIDs = threads.compactMap { thread -> String? in
            guard
                (thread.value(forKey: "projectionVersion") as? Int64) != Self.threadProjectionVersion
            else { return nil }
            return thread.value(forKey: "threadID") as? String
        }
        var compatibilityByThreadID: [String: ThreadProjectionCompatibility] = [:]
        if !staleThreadIDs.isEmpty {
            projectionCompatibilityBatchObserver(staleThreadIDs.count)
            let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
            messageRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID IN %@",
                accountID,
                staleThreadIDs
            )
            messageRequest.sortDescriptors = [
                NSSortDescriptor(key: "threadID", ascending: true),
                NSSortDescriptor(key: "date", ascending: false),
                NSSortDescriptor(key: "gmailMessageID", ascending: true),
            ]
            messageRequest.fetchLimit = 250
            var messages: [NSManagedObject] = []
            var messageOffset = 0
            while true {
                messageRequest.fetchOffset = messageOffset
                let batch = try context.fetch(messageRequest)
                guard !batch.isEmpty else { break }
                projectionCompatibilityMessageBatchObserver(batch.count)
                messages.append(contentsOf: batch)
                guard batch.count == messageRequest.fetchLimit else { break }
                messageOffset += batch.count
            }
            let messagesByThreadID = Dictionary(grouping: messages) {
                $0.value(forKey: "threadID") as? String ?? ""
            }
            let attachmentNamesByThreadID = try attachmentNames(for: messages, accountID: accountID, in: context)
            for threadID in staleThreadIDs {
                let threadMessages = messagesByThreadID[threadID] ?? []
                compatibilityByThreadID[threadID] = ThreadProjectionCompatibility(
                    latestMessage: threadMessages.first, messageCount: threadMessages.count,
                    participantNames: participantNames(fromNewestFirst: threadMessages),
                    attachmentNames: attachmentNamesByThreadID[threadID] ?? []
                )
            }
        }
        return threads.compactMap { thread in
            let threadID = thread.value(forKey: "threadID") as? String
            return threadProjection(
                from: thread,
                compatibility: threadID.flatMap { compatibilityByThreadID[$0] }
            )
        }
    }

    func threadProjection(
        from thread: NSManagedObject,
        compatibility: ThreadProjectionCompatibility?
    ) -> MailThread? {
        guard
            let threadID = thread.value(forKey: "threadID") as? String,
            let subject = thread.value(forKey: "subject") as? String,
            let lastMessageAt = thread.value(forKey: "lastMessageAt") as? Date
        else {
            return nil
        }

        let isCurrentProjection = compatibility == nil
        let latestMessage = compatibility?.latestMessage
        let latestSenderName = isCurrentProjection
            ? thread.value(forKey: "latestSenderName") as? String
            : latestMessage?.value(forKey: "senderName") as? String
        let latestSenderEmail = isCurrentProjection
            ? thread.value(forKey: "latestSenderEmail") as? String
            : latestMessage?.value(forKey: "senderEmail") as? String
        let sender = latestSenderName
            ?? latestSenderEmail
            ?? "Unknown"
        let senderEmail = latestSenderEmail ?? ""
        let labels = decodeJSON([String].self, from: thread.value(forKey: "labels") as? String) ?? []
        let smartCategory = (thread.value(forKey: "aiCategory") as? String)
            .flatMap(MailIntelligenceClassification.init(storedValue:))?
            .category
        let categories = CategoryMapper.displayCategories(
            labels: labels,
            aiCategory: nil
        )
        let snippet = String((thread.value(forKey: "snippet") as? String ?? "").prefix(240))

        let attachmentNames = isCurrentProjection
            ? decodeJSON([String].self, from: thread.value(forKey: "attachmentNames") as? String) ?? []
            : compatibility?.attachmentNames ?? []
        let messageCount = isCurrentProjection
            ? Int(thread.value(forKey: "messageCount") as? Int64 ?? 0)
            : compatibility?.messageCount ?? 0
        let participantNames = isCurrentProjection
            ? decodeJSON([String].self, from: thread.value(forKey: "participantNames") as? String) ?? []
            : compatibility?.participantNames ?? []
        return MailThread(
            id: threadID,
            sender: sender,
            senderEmail: senderEmail,
            subject: subject,
            snippet: snippet,
            dateLabel: ThreadDateLabel.rowLabel(for: lastMessageAt),
            categories: categories,
            smartCategory: smartCategory?.rawValue,
            avatarText: String(sender.prefix(1)).uppercased(),
            isUnread: thread.value(forKey: "unread") as? Bool ?? false,
            isStarred: thread.value(forKey: "starred") as? Bool ?? false,
            isDraft: thread.value(forKey: "inDraft") as? Bool ?? false,
            bodyPreview: snippet,
            // Native mailbox rows stay lightweight. The indexed message
            // projection owns authoritative HTML and is prefetched separately.
            bodyHTML: "",
            date: lastMessageAt,
            messageCount: messageCount,
            participantNames: participantNames,
            attachmentNames: attachmentNames,
            labelIDs: labels,
            isFollowUp: thread.value(forKey: "followUp") as? Bool ?? false,
            followUpDueAt: thread.value(forKey: "followUpDueAt") as? Date
        )
    }

    private func attachmentNames(for messages: [NSManagedObject], accountID: String,
                                 in context: NSManagedObjectContext) throws -> [String: [String]] {
        let messageIDs = messages.compactMap {
            $0.value(forKey: "gmailMessageID") as? String
        }
        var attachmentNamesByThreadID: [String: [String]] = [:]
        if !messageIDs.isEmpty {
            let threadIDByMessageID: [String: String] = Dictionary(
                uniqueKeysWithValues: messages.compactMap { message -> (String, String)? in
                    guard
                        let messageID = message.value(forKey: "gmailMessageID") as? String,
                        let threadID = message.value(forKey: "threadID") as? String
                    else { return nil }
                    return (messageID, threadID)
                }
            )
            for start in stride(from: 0, to: messageIDs.count, by: 250) {
                let end = min(start + 250, messageIDs.count)
                let batchIDs = Array(messageIDs[start..<end])
                let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
                attachmentRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND gmailMessageID IN %@",
                    accountID,
                    batchIDs
                )
                attachmentRequest.sortDescriptors = [
                    NSSortDescriptor(key: "gmailMessageID", ascending: true),
                    NSSortDescriptor(key: "attachmentID", ascending: true),
                ]
                attachmentRequest.fetchLimit = 250
                var attachmentOffset = 0
                while true {
                    attachmentRequest.fetchOffset = attachmentOffset
                    let attachmentBatch = try context.fetch(attachmentRequest)
                    guard !attachmentBatch.isEmpty else { break }
                    projectionCompatibilityAttachmentBatchObserver(attachmentBatch.count)
                    for attachment in attachmentBatch {
                        guard
                            let messageID = attachment.value(forKey: "gmailMessageID") as? String,
                            let threadID = threadIDByMessageID[messageID],
                            let filename = attachment.value(forKey: "filename") as? String,
                            !filename.isEmpty
                        else { continue }
                        attachmentNamesByThreadID[threadID, default: []].append(filename)
                    }
                    guard attachmentBatch.count == attachmentRequest.fetchLimit else { break }
                    attachmentOffset += attachmentBatch.count
                }
            }
            for threadID in attachmentNamesByThreadID.keys {
                attachmentNamesByThreadID[threadID]?.sort()
            }
        }
        return attachmentNamesByThreadID
    }
}
