// SPDX-License-Identifier: MIT
//
// Owns SwiftMail's programmatic Core Data model and all native mail-store queries, mutations, recovery, and projections.
// This file persists local/cache state but does not call Gmail, render message HTML, or decide application workflows.

import CoreData
import Foundation
import SQLite3

/// Owns the mail projection and local-only work. An open or migration failure
/// must never silently replace pending sends and drafts with an empty store.
final class MailPersistenceController: @unchecked Sendable {
    struct LegacyInboxProjectionRepairCursor: Codable {
        let accountID: String
        let threadID: String
    }

    struct LegacyInboxProjectionRepairBlockedMarker: Codable {
        let resumeMarkerValue: String
        let blockedAt: Date
    }

    static let modelName = "SwiftMail"
    static let threadProjectionFetchBatchSize = 50
    static let threadProjectionVersion: Int64 = 2
    static let legacyInboxProjectionRepairMetaKey = "legacy_inbox_projection_repair_v1"
    static let outgoingAttachmentDraftCleanupMetaKeyPrefix = "outgoing_attachment_draft_cleanup:"
    static let sentReconciliationMetaKeyPrefix = "sent_reconciliation:"
    static let sentDraftReservationMetaKeyPrefix = "sent_draft_reservation:"
    static let draftCreateNoMatchOwner = "reconciliation-no-match"
    static let definiteCreateRetryOwner = "definite-create-retry"
    static let accountScopedEntityNames = [
        "Thread", "Message", "MessageContent", "Attachment", "SenderRule",
        "SnoozedItem", "FollowUpReminder", "Draft", "UserAction", "Identity", "Meta", "MailOperationRecord",
        "ContactIndex",
    ] + calendarEntities

    let container: NSPersistentContainer
    /// Long-lived private-queue context for UI projections. Synchronous local
    /// reads no longer hop through `viewContext` and block SwiftUI/AppKit work.
    let projectionContext: NSManagedObjectContext
    /// Long-lived private-queue context for the engine, sync, and send readers. They used to read
    /// through the main-queue `viewContext`, so every sync pass and action waited for main.
    let readContext: NSManagedObjectContext
    let accountMutationQueue = DispatchQueue(label: "swiftmail.account-mutations")
    let actionMutationQueue = DispatchQueue(label: "swiftmail.user-actions")
    let syncReadClockLock = NSLock()
    /// Last issued sync-read epoch; `nil` until first use, then resumed above every stored
    /// `acceptedEpoch` so the order survives relaunch without a write per read.
    var syncReadEpoch: Int64?
    let draftMutationQueue = DispatchQueue(label: "swiftmail.drafts")
    let operationMutationQueue = DispatchQueue(label: "swiftmail.mail-operations")
    /// Protects current-launch optimistic actions from the compatibility
    /// repair. Rows updated after controller construction are current work,
    /// not legacy data.
    let legacyInboxProjectionRepairCutoff: Date
    let launchRecoveryLock = NSLock()
    var launchRecoveryCompleted = false
    let launchRecoveryAttempt: @Sendable () throws -> Void
    let projectionBatchObserver: @Sendable (Int) -> Void
    let projectionCompatibilityBatchObserver: @Sendable (Int) -> Void
    let projectionCompatibilityMessageBatchObserver: @Sendable (Int) -> Void
    let projectionCompatibilityAttachmentBatchObserver: @Sendable (Int) -> Void
    let operationWallClock: any MailOperationWallClock
    let deleteCoordinationAttempt: @Sendable () -> MailOperationDeleteCoordinationResult?
    let localSentLabelReadObserver: @Sendable () -> Void

    init(
        inMemory: Bool = false,
        storeURL: URL? = nil,
        projectionBatchObserver: @escaping @Sendable (Int) -> Void = { _ in },
        projectionCompatibilityBatchObserver: @escaping @Sendable (Int) -> Void = { _ in },
        projectionCompatibilityMessageBatchObserver: @escaping @Sendable (Int) -> Void = { _ in },
        projectionCompatibilityAttachmentBatchObserver: @escaping @Sendable (Int) -> Void = { _ in },
        operationWallClock: any MailOperationWallClock = SystemMailOperationWallClock(),
        launchRecoveryAttempt: @escaping @Sendable () throws -> Void = {},
        deleteCoordinationAttempt: @escaping @Sendable () -> MailOperationDeleteCoordinationResult? = { nil },
        localSentLabelReadObserver: @escaping @Sendable () -> Void = {}
    ) throws {
        self.projectionBatchObserver = projectionBatchObserver
        self.projectionCompatibilityBatchObserver = projectionCompatibilityBatchObserver
        self.projectionCompatibilityMessageBatchObserver = projectionCompatibilityMessageBatchObserver
        self.projectionCompatibilityAttachmentBatchObserver = projectionCompatibilityAttachmentBatchObserver
        self.operationWallClock = operationWallClock
        self.launchRecoveryAttempt = launchRecoveryAttempt
        self.deleteCoordinationAttempt = deleteCoordinationAttempt
        self.localSentLabelReadObserver = localSentLabelReadObserver
        self.legacyInboxProjectionRepairCutoff = Date()
        let model = Self.makeModel()
        try Self.validateAccountScopedModel(entityNames: Self.accountScopedEntityNames, model: model)
        let persistentContainer = NSPersistentContainer(name: Self.modelName, managedObjectModel: model)
        container = persistentContainer

        let isInMemory = inMemory
        let resolvedStoreURL = storeURL ?? Self.defaultStoreURL()
        let description: NSPersistentStoreDescription
        if isInMemory {
            description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
        } else {
            description = NSPersistentStoreDescription(url: resolvedStoreURL)
            description.type = NSSQLiteStoreType
            description.shouldMigrateStoreAutomatically = true
            description.shouldInferMappingModelAutomatically = true
        }

        persistentContainer.persistentStoreDescriptions = [description]

        if let loadError = try Self.loadStoreSynchronously(persistentContainer) {
            throw MailPersistenceError.loadFailed(loadError)
        }
        // Metadata can be newer than the physical schema after an interrupted
        // migration. Keep the original file set in place for recovery.
        if !isInMemory, Self.mailboxSQLiteSchemaIsIncomplete(at: resolvedStoreURL) {
            throw MailPersistenceError.projectionMigrationRequired
        }

        projectionContext = Self.readingContext(in: persistentContainer, name: "swiftmail.projections")
        readContext = Self.readingContext(in: persistentContainer, name: "swiftmail.reads")

        // No production code reads `viewContext`; UI projections use `projectionContext` and the
        // engine uses `readContext`. Auto-merge here only replayed every save onto the main thread.
        persistentContainer.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        persistentContainer.viewContext.automaticallyMergesChangesFromParent = false

        if !isInMemory {
            Self.hardenStoreFileSet(at: resolvedStoreURL)
        }
    }

    static func validateAccountScopedModel(
        entityNames: [String],
        model: NSManagedObjectModel
    ) throws {
        let expected = entityNames.sorted()
        let actual: [String] = model.entities.compactMap { entity in
            guard entity.name != "Account",
                  entity.attributesByName["accountID"] != nil else {
                return nil
            }
            return entity.name
        }.sorted()
        guard expected.count == Set(expected).count,
              actual.count == Set(actual).count,
              Set(expected) == Set(actual) else {
            throw MailPersistenceError.invalidAccountScopedModel(
                expected: expected,
                actual: actual
            )
        }
    }

    private static func loadStoreSynchronously(_ container: NSPersistentContainer) throws -> Error? {
        var loadError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        container.loadPersistentStores { _, error in
            loadError = error
            semaphore.signal()
        }
        semaphore.wait()
        return loadError
    }

    private static func mailboxSQLiteSchemaIsIncomplete(at storeURL: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return false }

        var database: OpaquePointer?
        guard sqlite3_open_v2(storeURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database else {
            sqlite3_close(database)
            return false
        }
        defer { sqlite3_close(database) }

        let requiredColumnsByTable: [String: Set<String>] = [
            "ZTHREAD": [
                "ZMAILBOXINDEXVERSION", "ZININBOX", "ZINSENT", "ZINDRAFT", "ZINSPAM", "ZINTRASH",
            ],
            "ZCONTACTINDEX": ["ZACCOUNTID", "ZEMAIL", "ZNORMALIZEDEMAIL"],
        ]

        for (table, requiredColumns) in requiredColumnsByTable {
            guard let actualColumns = sqliteColumns(in: table, database: database),
                  actualColumns.isSuperset(of: requiredColumns) else {
                return true
            }
        }
        return false
    }

    private static func sqliteColumns(in table: String, database: OpaquePointer) -> Set<String>? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            sqlite3_finalize(statement)
            return nil
        }
        defer { sqlite3_finalize(statement) }

        var columns = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let name = sqlite3_column_text(statement, 1) else { continue }
            columns.insert(String(cString: name).uppercased())
        }
        return columns
    }

    private static func hardenStoreFileSet(at storeURL: URL) {
        let directory = storeURL.deletingLastPathComponent()
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o700))],
            ofItemAtPath: directory.path
        )
        excludeFromBackup(directory)

        for url in storeFileSetURLs(for: storeURL) {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: url.path
            )
            excludeFromBackup(url)
        }
    }

    private static func storeFileSetURLs(for storeURL: URL) -> [URL] {
        ["", "-wal", "-shm", ".recovery", "-wal.recovery", "-shm.recovery"].map {
            URL(fileURLWithPath: storeURL.path + $0)
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var excludedURL = url
        try? excludedURL.setResourceValues(resourceValues)
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        return context
    }

    func newOperationContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSErrorMergePolicy
        return context
    }

    private static func readingContext(in container: NSPersistentContainer, name: String) -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.name = name
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context.automaticallyMergesChangesFromParent = true
        context.undoManager = nil
        return context
    }
}
