// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func persistIntelligenceCategory(
        _ category: MailIntelligenceCategory,
        sourceMessageID: String,
        accountID: String,
        threadID: String
    ) throws {
        let storedValue = try MailIntelligenceClassification(
            sourceMessageID: sourceMessageID,
            category: category
        ).storedValue()
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else {
                        throw MailPersistenceError.accountNotFound(id: accountID)
                    }
                    thread.setValue(storedValue, forKey: "aiCategory")
                    thread.setValue(Date(), forKey: "updatedAt")
                    try context.save()
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    func intelligenceCategory(
        accountID: String,
        threadID: String
    ) throws -> MailIntelligenceCategory? {
        try intelligenceClassification(
            accountID: accountID,
            threadID: threadID
        )?.category
    }

    func intelligenceClassification(
        accountID: String,
        threadID: String
    ) throws -> MailIntelligenceClassification? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.propertiesToFetch = ["aiCategory"]
            request.resultType = .dictionaryResultType
            request.fetchLimit = 1
            guard let rawValue = try context.fetch(request).first?["aiCategory"] as? String else {
                return nil
            }
            return MailIntelligenceClassification(storedValue: rawValue)
        }
    }

    func persistIntelligenceSummary(
        _ summary: String,
        accountID: String,
        gmailMessageID: String
    ) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND gmailMessageID == %@",
                        accountID,
                        gmailMessageID
                    )
                    request.fetchLimit = 1
                    guard let content = try context.fetch(request).first else {
                        throw MailPersistenceError.accountNotFound(id: accountID)
                    }
                    content.setValue(summary, forKey: "summaryText")
                    try context.save()
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }
}
