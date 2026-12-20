// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    static let pendingNoticePrefix = "pending_inbox_notice:"

    func markAccountSynced(accountID: String, historyID: String?, needsFullSync: Bool,
                           incoming: [String: Int] = [:], folderCursor: (String, String)? = nil) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
                    request.predicate = NSPredicate(format: "accountID == %@", accountID)
                    request.fetchLimit = 1
                    guard let account = try context.fetch(request).first else {
                        throw MailPersistenceError.accountNotFound(id: accountID)
                    }
                    // Every sync pass lands here, usually with the cursor it already has.
                    account.setIfChanged(historyID, forKey: "historyID")
                    account.setIfChanged(needsFullSync, forKey: "needsFullSync")
                    if let (key, link) = folderCursor {
                        let cursor = try fetchOrInsertMeta(accountID: accountID, key: key, in: context)
                        cursor.setIfChanged(accountID, forKey: "accountID")
                        cursor.setIfChanged(key, forKey: "key")
                        cursor.setIfChanged(link, forKey: "value")
                    }
                    // Commit the alert obligation with the cursor, once per thread.
                    if let historyID {
                        for id in incoming.keys {
                            let key = Self.pendingNoticePrefix + id
                            let notice = try fetchOrInsertMeta(accountID: accountID, key: key, in: context)
                            notice.setIfChanged(accountID, forKey: "accountID")
                            notice.setIfChanged(key, forKey: "key")
                            notice.setIfChanged(historyID, forKey: "value")
                        }
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    /// Starts one Gmail read for sync and returns its epoch. Call immediately before the request
    /// and stamp the epoch on the snapshots it produces. An intent Gmail accepted at an epoch below
    /// this read's is contained in the read, so committing it retires the intent.
    func beginSyncRead() throws -> Int64 {
        try advanceSyncReadClock(by: 1)
    }

    func advanceSyncReadClock(by step: Int64) throws -> Int64 {
        syncReadClockLock.lock()
        defer { syncReadClockLock.unlock() }
        let epoch = try (syncReadEpoch ?? newestAcceptedEpoch()) + step
        syncReadEpoch = epoch
        return epoch
    }

    private func newestAcceptedEpoch() throws -> Int64 {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            request.sortDescriptors = [NSSortDescriptor(key: "acceptedEpoch", ascending: false)]
            request.fetchLimit = 1
            return try context.fetch(request).first?.value(forKey: "acceptedEpoch") as? Int64 ?? 0
        }
    }

    func metaValue(accountID: String, key: String) throws -> String? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
            request.predicate = NSPredicate(format: "accountID == %@ AND key == %@", accountID, key)
            request.fetchLimit = 1
            return try context.fetch(request).first?.value(forKey: "value") as? String
        }
    }

    func metaValues(accountID: String, keyPrefix: String) throws -> [(key: String, value: String)] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND key BEGINSWITH %@",
                accountID,
                keyPrefix
            )
            request.sortDescriptors = [NSSortDescriptor(key: "key", ascending: true)]
            return try context.fetch(request).compactMap { value in
                guard let key = value.value(forKey: "key") as? String,
                      let storedValue = value.value(forKey: "value") as? String
                else { return nil }
                return (key: key, value: storedValue)
            }
        }
    }

    /// Keep the choices and completion flag in the same transaction. A failed
    /// save leaves the tutorial available for another attempt.
    func completeTutorial(choices: [String: String]) throws {
        var values = choices
        values["onboarding_completed"] = "1"
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                for (key, value) in values {
                    let row = try fetchOrInsertMeta(accountID: "", key: key, in: context)
                    row.setIfChanged("", forKey: "accountID")
                    row.setIfChanged(key, forKey: "key")
                    row.setIfChanged(value, forKey: "value")
                }
                if context.hasChanges { try context.save() }
            }
        }
    }
    func setMetaValue(accountID: String, key: String, value: String) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let saved = try fetchOrInsertMeta(accountID: accountID, key: key, in: context)
                    saved.setIfChanged(accountID, forKey: "accountID")
                    saved.setIfChanged(key, forKey: "key")
                    saved.setIfChanged(value, forKey: "value")
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }
}
