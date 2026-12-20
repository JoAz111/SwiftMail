// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func upsertAccount(
        _ account: Account,
        makeActive: Bool,
        additionalGlobalMetaValues: [String: String] = [:]
    ) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
                    let accounts = try context.fetch(request)
                    let existing = accounts.first { ($0.value(forKey: "accountID") as? String) == account.id }
                    let object = existing ?? NSEntityDescription.insertNewObject(forEntityName: "Account", into: context)

                    if existing == nil {
                        let nextPosition = (accounts.compactMap { $0.value(forKey: "position") as? Int64 }.max() ?? -1) + 1
                        object.setValue(nextPosition, forKey: "position")
                        object.setValue(nil, forKey: "historyID")
                        object.setValue(false, forKey: "needsFullSync")
                    }

                    object.setValue(account.id, forKey: "accountID")
                    object.setValue(account.email, forKey: "email")
                    object.setValue(account.displayName, forKey: "displayName")
                    object.setValue(account.avatarColor, forKey: "avatarColor")

                    let shouldMakeActive = makeActive || accounts.isEmpty
                    if shouldMakeActive {
                        for savedAccount in accounts where savedAccount != object {
                            savedAccount.setValue(false, forKey: "isActive")
                        }
                        object.setValue(true, forKey: "isActive")
                    } else if existing == nil {
                        object.setValue(false, forKey: "isActive")
                    }

                    for (key, value) in additionalGlobalMetaValues {
                        let saved = try fetchOrInsertMeta(
                            accountID: "",
                            key: key,
                            in: context
                        )
                        saved.setValue("", forKey: "accountID")
                        saved.setValue(key, forKey: "key")
                        saved.setValue(value, forKey: "value")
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

    func accounts() throws -> [Account] {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
            request.sortDescriptors = [NSSortDescriptor(key: "position", ascending: true)]
            return try context.fetch(request).compactMap(Self.account(from:))
        }
    }

    func activeAccountID() throws -> String? {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
            request.predicate = NSPredicate(format: "isActive == YES")
            request.fetchLimit = 1
            return try context.fetch(request).first?.value(forKey: "accountID") as? String
        }
    }

    func hasUnfinishedWork(accountID: String) throws -> Bool {
        if try activeActionCount(accountID: accountID) > 0 || hasScheduleEdits(accountID: accountID) { return true }
        return try readContext.performAndWait {
            let drafts = NSFetchRequest<NSManagedObjectID>(entityName: "Draft")
            drafts.predicate = NSPredicate(
                format: "accountID == %@ AND (syncState IN %@ OR (syncState == %@ AND gmailDraftID == nil))",
                accountID, ["dirty", "creating", "createUncertain", "deletePending"], "synced"
            )
            drafts.fetchLimit = 1
            drafts.resultType = .managedObjectIDResultType
            if try !readContext.fetch(drafts).isEmpty { return true }
            let failed = NSFetchRequest<NSManagedObjectID>(entityName: "UserAction")
            failed.predicate = NSPredicate(format: "accountID == %@ AND kind == %@ AND status == %@",
                                          accountID, NativeActionKind.send.rawValue, ActionStatus.failedPermanent.rawValue)
            failed.fetchLimit = 1
            failed.resultType = .managedObjectIDResultType
            if try !readContext.fetch(failed).isEmpty { return true }
            let receipts = NSFetchRequest<NSManagedObjectID>(entityName: "Meta")
            receipts.predicate = NSPredicate(format: "accountID == %@ AND key BEGINSWITH %@",
                                            accountID, Self.sentReconciliationMetaKeyPrefix)
            receipts.resultType = .managedObjectIDResultType
            receipts.fetchLimit = 1
            return try !readContext.fetch(receipts).isEmpty
        }
    }

    /// Removes one account and all data owned by it, returning the resulting
    /// active account. Child rows are deleted before the Account row so an
    /// interrupted SQLite cleanup remains discoverable and retryable.
    func removeAccount(id: String) throws -> String? {
        var storeCommittedDeletedObjectIDs: [NSManagedObjectID] = []
        var contextPendingDeletedObjectIDs: [NSManagedObjectID] = []
        var contextPendingUpdatedAccountIDs: [NSManagedObjectID] = []
        var contextSaveSucceeded = false
        var resultingActiveAccountID: String?
        var capturedError: Error?

        accountMutationQueue.sync {
            let context = newBackgroundContext()
            context.performAndWait {
                do {
                    let accounts = try orderedAccounts(in: context)
                    guard let index = accounts.firstIndex(where: { $0.value(forKey: "accountID") as? String == id }) else {
                        resultingActiveAccountID = activeAccount(in: accounts)
                        return
                    }
                    let removedAccount = accounts[index]
                    var remainingAccounts = accounts
                    remainingAccounts.remove(at: index)
                    resultingActiveAccountID = successor(in: remainingAccounts, removed: removedAccount, at: index)

                    try purgeRows(id, in: context, committed: &storeCommittedDeletedObjectIDs,
                                  pending: &contextPendingDeletedObjectIDs)

                    contextPendingDeletedObjectIDs.append(removedAccount.objectID)
                    context.delete(removedAccount)
                    for account in remainingAccounts {
                        let shouldBeActive = (account.value(forKey: "accountID") as? String) == resultingActiveAccountID
                        account.setValue(shouldBeActive, forKey: "isActive")
                        contextPendingUpdatedAccountIDs.append(account.objectID)
                    }
                    try context.save()
                    contextSaveSucceeded = true
                } catch {
                    capturedError = error
                }
            }
        }

        // Batch deletes bypass managed object contexts. Merge only after the
        // serialized mutation block has exited: a synchronous hop to the
        // main-queue view context while holding accountMutationQueue can
        // deadlock with callers already executing on the main queue.
        let deletedObjectIDs = storeCommittedDeletedObjectIDs
            + (contextSaveSucceeded ? contextPendingDeletedObjectIDs : [])
        let updatedAccountIDs = contextSaveSucceeded ? contextPendingUpdatedAccountIDs : []
        if !deletedObjectIDs.isEmpty || !updatedAccountIDs.isEmpty {
            let changes: [AnyHashable: Any] = [
                NSDeletedObjectsKey: deletedObjectIDs,
                NSUpdatedObjectsKey: updatedAccountIDs,
            ]
            container.viewContext.performAndWait {
                NSManagedObjectContext.mergeChanges(
                    fromRemoteContextSave: changes,
                    into: [container.viewContext, readContext, projectionContext]
                )
            }
        }

        if let capturedError { throw capturedError }

        return resultingActiveAccountID
    }

    func accountSyncState(accountID: String) throws -> (historyID: String?, needsFullSync: Bool) {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
            request.predicate = NSPredicate(format: "accountID == %@", accountID)
            request.fetchLimit = 1
            guard let account = try context.fetch(request).first else {
                throw MailPersistenceError.accountNotFound(id: accountID)
            }
            return (
                historyID: account.value(forKey: "historyID") as? String,
                needsFullSync: account.value(forKey: "needsFullSync") as? Bool ?? false
            )
        }
    }

    func setActiveAccount(id: String) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Account")
                    let accounts = try context.fetch(request)
                    guard accounts.contains(where: { ($0.value(forKey: "accountID") as? String) == id }) else {
                        throw MailPersistenceError.accountNotFound(id: id)
                    }
                    for account in accounts {
                        let isActive = (account.value(forKey: "accountID") as? String) == id
                        account.setValue(isActive, forKey: "isActive")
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

    private func orderedAccounts(in context: NSManagedObjectContext) throws -> [NSManagedObject] {
        let accountRequest = NSFetchRequest<NSManagedObject>(entityName: "Account")
        accountRequest.sortDescriptors = [
            NSSortDescriptor(key: "position", ascending: true),
            NSSortDescriptor(key: "accountID", ascending: true),
        ]
        return try context.fetch(accountRequest)
    }

    private func activeAccount(in accounts: [NSManagedObject]) -> String? {
        accounts.first { $0.value(forKey: "isActive") as? Bool == true }?.value(forKey: "accountID") as? String
    }

    private func successor(in accounts: [NSManagedObject], removed: NSManagedObject, at index: Int) -> String? {
        guard let first = accounts.first else { return nil }
        if removed.value(forKey: "isActive") as? Bool == true {
            let next = accounts.indices.contains(index) ? accounts[index] : first
            return next.value(forKey: "accountID") as? String
        }
        return activeAccount(in: accounts) ?? first.value(forKey: "accountID") as? String
    }

    // SQLite batch deletes commit immediately. Retain those IDs even if a later delete fails.
    private func purgeRows(_ id: String, in context: NSManagedObjectContext,
                           committed: inout [NSManagedObjectID], pending: inout [NSManagedObjectID]) throws {
        let isSQLite = container.persistentStoreCoordinator.persistentStores.first?.type == NSSQLiteStoreType
        for entityName in Self.accountScopedEntityNames {
            let predicate = NSPredicate(format: "accountID == %@", id)
            if isSQLite {
                let fetchRequest = NSFetchRequest<NSFetchRequestResult>(entityName: entityName)
                fetchRequest.predicate = predicate
                let deleteRequest = NSBatchDeleteRequest(fetchRequest: fetchRequest)
                deleteRequest.resultType = .resultTypeObjectIDs
                let result = try context.execute(deleteRequest) as? NSBatchDeleteResult
                guard let objectIDs = result?.result as? [NSManagedObjectID] else {
                    throw NSError(
                        domain: NSCocoaErrorDomain,
                        code: NSPersistentStoreOperationError,
                        userInfo: [NSLocalizedDescriptionKey: "Batch delete did not return object IDs"]
                    )
                }
                committed.append(contentsOf: objectIDs)
            } else {
                let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: entityName)
                fetchRequest.predicate = predicate
                for object in try context.fetch(fetchRequest) {
                    pending.append(object.objectID)
                    context.delete(object)
                }
            }
        }
    }
}
