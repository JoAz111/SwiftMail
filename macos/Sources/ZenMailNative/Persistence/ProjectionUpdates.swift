// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    struct ThreadProjectionCompatibility {
        let latestMessage: NSManagedObject?
        let messageCount: Int
        let participantNames: [String]
        let attachmentNames: [String]
    }

    func recomputeThreadProjection(
        _ thread: NSManagedObject,
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        var offset = 0
        var messageCount = 0
        var latestMessage: NSManagedObject?
        var participantAuthorsNewestFirst: [ThreadParticipantAuthor] = []
        var attachmentNames: [String] = []

        while true {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "date", ascending: false),
                NSSortDescriptor(key: "gmailMessageID", ascending: true),
            ]
            request.fetchLimit = 250
            request.fetchOffset = offset
            let messages = try context.fetch(request)
            guard !messages.isEmpty else { break }
            if latestMessage == nil { latestMessage = messages.first }
            for message in messages {
                message.setValue(thread, forKey: "thread")
            }
            participantAuthorsNewestFirst.append(contentsOf: messages.map(participantAuthor))
            messageCount += messages.count

            let messageIDs = messages.compactMap { $0.value(forKey: "gmailMessageID") as? String }
            var attachmentOffset = 0
            while true {
                let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
                attachmentRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND gmailMessageID IN %@",
                    accountID,
                    messageIDs
                )
                attachmentRequest.sortDescriptors = [NSSortDescriptor(key: "filename", ascending: true)]
                attachmentRequest.fetchLimit = 250
                attachmentRequest.fetchOffset = attachmentOffset
                let attachments = try context.fetch(attachmentRequest)
                attachmentNames.append(contentsOf: attachments.compactMap {
                    $0.value(forKey: "filename") as? String
                }.filter { !$0.isEmpty })
                guard attachments.count == 250 else { break }
                attachmentOffset += attachments.count
            }
            guard messages.count == 250 else { break }
            offset += messages.count
        }

        thread.setValue(Self.threadProjectionVersion, forKey: "projectionVersion")
        thread.setValue(latestMessage?.value(forKey: "senderName"), forKey: "latestSenderName")
        thread.setValue(latestMessage?.value(forKey: "senderEmail"), forKey: "latestSenderEmail")
        thread.setValue(latestMessage?.value(forKey: "gmailMessageID"), forKey: "latestGmailMessageID")
        thread.setValue(Int64(messageCount), forKey: "messageCount")
        thread.setValue(
            encodeJSON(ThreadParticipantSummary.names(from: participantAuthorsNewestFirst.reversed())),
            forKey: "participantNames"
        )
        thread.setValue(encodeJSON(attachmentNames.sorted()), forKey: "attachmentNames")
        projectionBatchObserver(messageCount)
    }

    func materializeThreadProjection(
        _ thread: NSManagedObject,
        messages: [NSManagedObject],
        attachmentNames: [String]
    ) {
        let sorted = messages.sorted {
            let leftDate = $0.value(forKey: "date") as? Date ?? .distantPast
            let rightDate = $1.value(forKey: "date") as? Date ?? .distantPast
            if leftDate == rightDate {
                return ($0.value(forKey: "gmailMessageID") as? String ?? "")
                    < ($1.value(forKey: "gmailMessageID") as? String ?? "")
            }
            return leftDate > rightDate
        }
        if (thread.value(forKey: "messages") as? Set<NSManagedObject> ?? []) != Set(messages) {
            thread.setValue(NSSet(array: messages), forKey: "messages")
        }
        projectionBatchObserver(messages.count)
        let latest = sorted.first
        thread.setIfChanged(Self.threadProjectionVersion, forKey: "projectionVersion")
        thread.setIfChanged(latest?.value(forKey: "senderName"), forKey: "latestSenderName")
        thread.setIfChanged(latest?.value(forKey: "senderEmail"), forKey: "latestSenderEmail")
        thread.setIfChanged(latest?.value(forKey: "gmailMessageID"), forKey: "latestGmailMessageID")
        thread.setIfChanged(Int64(messages.count), forKey: "messageCount")
        thread.setIfChanged(encodeJSON(participantNames(fromNewestFirst: sorted)), forKey: "participantNames")
        thread.setIfChanged(encodeJSON(attachmentNames.filter { !$0.isEmpty }.sorted()), forKey: "attachmentNames")
    }

    func participantNames(fromNewestFirst messages: [NSManagedObject]) -> [String] {
        ThreadParticipantSummary.names(from: messages.reversed().map(participantAuthor))
    }

    private func participantAuthor(from message: NSManagedObject) -> ThreadParticipantAuthor {
        let labels = decodeJSON(
            [String].self,
            from: message.value(forKey: "labels") as? String
        ) ?? []
        return ThreadParticipantAuthor(
            name: message.value(forKey: "senderName") as? String,
            email: message.value(forKey: "senderEmail") as? String,
            isSelf: labels.contains("SENT") || labels.contains("DRAFT")
        )
    }

    func fetchMessageContent(accountID: String, gmailMessageID: String, in context: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    func mergedLabels(_ labels: [String], adding label: String) -> [String] {
        if labels.contains(label) {
            return labels
        }
        return labels + [label]
    }

    func validateLabelID(_ labelID: String) throws {
        guard !labelID.isEmpty, labelID.utf8.count <= 1_024 else {
            throw MailPersistenceError.invalidLabelID
        }
    }

    func htmlPreview(_ html: String) -> String {
        html
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func encodeJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func encodeRecipients(_ recipients: [MessageRecipient]) -> String? {
        let rows: [[String: Any]] = recipients.map { recipient in
            var row: [String: Any] = [
                "email": recipient.email,
                "kind": recipient.kind,
            ]
            if let name = recipient.name {
                row["name"] = name
            }
            return row
        }
        guard JSONSerialization.isValidJSONObject(rows),
              let data = try? JSONSerialization.data(withJSONObject: rows)
        else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func decodeJSON<T: Decodable>(_ type: T.Type, from string: String?) -> T? {
        guard let string, let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func decodeRecipients(from string: String?) -> [MessageRecipient] {
        guard
            let string,
            let data = string.data(using: .utf8),
            let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return []
        }
        return rows.compactMap { row in
            guard let email = row["email"] as? String, let kind = row["kind"] as? String else { return nil }
            return MessageRecipient(name: row["name"] as? String, email: email, kind: kind)
        }
    }
}
