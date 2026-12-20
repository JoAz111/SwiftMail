// SPDX-License-Identifier: MIT

import CoreData

extension MailPersistenceController {
    /// A Graph tombstone contains a message ID but may omit its conversation.
    func graphThreads(account: String, messages: Set<String>) throws -> [String: String] {
        guard !messages.isEmpty else { return [:] }
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Message")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["gmailMessageID", "threadID"]
            request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID IN %@", account, Array(messages))
            var result = [String: String]()
            for row in try context.fetch(request) {
                guard let id = row["gmailMessageID"] as? String,
                      let thread = row["threadID"] as? String else { throw ScheduleError.invalid }
                result[id] = thread
            }
            return result
        }
    }
}
