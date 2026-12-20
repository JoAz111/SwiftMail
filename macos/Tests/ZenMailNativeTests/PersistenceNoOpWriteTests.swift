// SPDX-License-Identifier: MIT
//
// Executable tests for writers the sync loop calls on every pass. Core Data marks an object
// updated when a property is set to the value it already holds, so an unguarded writer commits a
// transaction and posts a save notification every 15 s even when nothing changed. Every such save
// is merged into each auto-merging context and, once persistent history is on, lands in the change
// feed. These tests require an identical call to commit nothing and a real change to still save.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct PersistenceNoOpWriteTests {
    private static let account = Account(id: "noop-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
    private static let otherAccount = Account(id: "noop-b", email: "b@example.com", displayName: nil, avatarColor: "gray")

    private func controller() throws -> MailPersistenceController {
        let controller = try MailPersistenceController(inMemory: true)
        try controller.upsertAccount(Self.account, makeActive: true)
        try controller.upsertAccount(Self.otherAccount, makeActive: false)
        return controller
    }

    @Test func repeatedIdenticalMarkAccountSyncedCommitsNothing() throws {
        let controller = try controller()
        try controller.markAccountSynced(accountID: Self.account.id, historyID: "100", needsFullSync: false)

        let saves = try countSaves(of: controller) {
            try controller.markAccountSynced(accountID: Self.account.id, historyID: "100", needsFullSync: false)
        }

        #expect(saves == 0)
    }

    @Test func markAccountSyncedStillSavesARealChange() throws {
        let controller = try controller()
        try controller.markAccountSynced(accountID: Self.account.id, historyID: "100", needsFullSync: false)

        let saves = try countSaves(of: controller) {
            try controller.markAccountSynced(accountID: Self.account.id, historyID: "101", needsFullSync: false)
        }

        #expect(saves == 1)
        #expect(try controller.accountSyncState(accountID: Self.account.id).historyID == "101")
        // A flag change alone is a real change too.
        try controller.markAccountSynced(accountID: Self.account.id, historyID: "101", needsFullSync: true)
        #expect(try controller.accountSyncState(accountID: Self.account.id).needsFullSync)
        // The other account's cursor is untouched.
        #expect(try controller.accountSyncState(accountID: Self.otherAccount.id).historyID == nil)
    }

    @Test func markAccountSyncedCanClearTheCursor() throws {
        let controller = try controller()
        try controller.markAccountSynced(accountID: Self.account.id, historyID: "100", needsFullSync: false)

        let saves = try countSaves(of: controller) {
            try controller.markAccountSynced(accountID: Self.account.id, historyID: nil, needsFullSync: true)
        }

        #expect(saves == 1)
        let state = try controller.accountSyncState(accountID: Self.account.id)
        #expect(state.historyID == nil)
        #expect(state.needsFullSync)
    }

    /// Paging checkpoints are rewritten after each remote page; an unchanged checkpoint must not
    /// commit.
    @Test func repeatedIdenticalMetaValueCommitsNothing() throws {
        let controller = try controller()
        try controller.setMetaValue(accountID: Self.account.id, key: "checkpoint", value: "page-1")

        let identical = try countSaves(of: controller) {
            try controller.setMetaValue(accountID: Self.account.id, key: "checkpoint", value: "page-1")
        }
        let changed = try countSaves(of: controller) {
            try controller.setMetaValue(accountID: Self.account.id, key: "checkpoint", value: "page-2")
        }
        let otherAccount = try countSaves(of: controller) {
            try controller.setMetaValue(accountID: Self.otherAccount.id, key: "checkpoint", value: "page-1")
        }

        #expect(identical == 0)
        #expect(changed == 1)
        #expect(otherAccount == 1)
        #expect(try controller.metaValue(accountID: Self.account.id, key: "checkpoint") == "page-2")
        #expect(try controller.metaValue(accountID: Self.otherAccount.id, key: "checkpoint") == "page-1")
    }

    @Test func setIfChangedLeavesAnIdenticalValueUntouched() throws {
        let container = NSPersistentContainer(name: "NoOp", managedObjectModel: MailPersistenceController.makeModel())
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, _ in }
        let context = container.newBackgroundContext()
        try context.performAndWait {
            let meta = NSEntityDescription.insertNewObject(forEntityName: "Meta", into: context)
            meta.setValue("a", forKey: "accountID")
            meta.setValue("k", forKey: "key")
            meta.setValue("v", forKey: "value")
            try context.save()

            #expect(meta.setIfChanged("v", forKey: "value") == false)
            #expect(context.hasChanges == false)
            #expect(meta.setIfChanged("w", forKey: "value"))
            #expect(context.hasChanges)
            #expect(meta.changedValues()["value"] as? String == "w")
            try context.save()
            #expect(meta.setIfChanged(nil, forKey: "value"))
            #expect(meta.value(forKey: "value") == nil)
            #expect(meta.setIfChanged(nil, forKey: "value") == false)
        }
    }
}

/// Counts `NSManagedObjectContextDidSave` notifications from any context on the controller's
/// coordinator while `body` runs.
private func countSaves(of controller: MailPersistenceController, during body: () throws -> Void) throws -> Int {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var value = 0
    }
    let counter = Counter()
    let coordinator = controller.container.persistentStoreCoordinator
    let token = NotificationCenter.default.addObserver(
        forName: .NSManagedObjectContextDidSave,
        object: nil,
        queue: nil
    ) { notification in
        guard (notification.object as? NSManagedObjectContext)?.persistentStoreCoordinator === coordinator else { return }
        counter.lock.withLock { counter.value += 1 }
    }
    defer { NotificationCenter.default.removeObserver(token) }
    try body()
    return counter.lock.withLock { counter.value }
}
