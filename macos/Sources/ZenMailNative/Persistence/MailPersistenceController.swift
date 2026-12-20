// SPDX-License-Identifier: MIT
//
// Owns ZenMail's programmatic Core Data model and all native mail-store queries, mutations, recovery, and projections.
// This file persists local/cache state but does not call Gmail, render message HTML, or decide application workflows.

import CoreData
import Foundation
import SQLite3

/// One Gmail history record's label change on one message.
struct MailHistoryLabelDelta: Equatable, Sendable {
    /// The history record's ID; records at or below a thread's stored history ID are already in it.
    let historyID: UInt64
    let threadID: String
    let messageID: String
    let added: [String]
    let removed: [String]
}

/// What applying history label deltas did.
struct MailHistoryApplication: Equatable, Sendable {
    /// Threads whose confirmed labels changed locally.
    let changedThreadIDs: Set<String>
    /// Threads the deltas could not be applied to (thread or message not cached); fetch them.
    let threadsNeedingFetch: Set<String>
}

/// Result of staging a mailbox action: the local change and its durable intent, committed together.
struct MailboxIntentStage: Equatable, Sendable {
    /// False when the thread already looked the way the action asks; nothing is sent to Gmail.
    let didChangeThread: Bool
    /// The intent carrying the change: newly staged, or the active duplicate this press repeats.
    let action: NativeUserAction?
}

struct MailboxIndexMigrationProgress: Sendable {
    /// True only when every row has reached the current index version.
    let isComplete: Bool
    /// True when the remaining rows deliberately retain their old index while
    /// Gmail reconciles an ambiguous archived+INBOX state.
    let hasProtectedRows: Bool
}

/// A bounded, resumable compatibility candidate whose cached mailbox fields
/// disagree with its cached Gmail labels. The expected state lets a later
/// remote-label reconciliation avoid overwriting a current local action.
struct LegacyInboxProjectionRepairCandidate: Sendable, Equatable {
    let accountID: String
    let threadID: String
    let expectedLabelIDs: [String]
    let expectedMailboxMutationRevision: Int64
    let expectedUpdatedAt: Date
}

/// One opaque-cursor page of legacy mailbox candidates. The cursor is only
/// advanced after every remote response in this batch is known.
struct LegacyInboxProjectionRepairBatch: Sendable {
    /// The actual durable marker value observed when this page was read.
    let markerValue: String
    /// The logical cursor to resume after a same-launch blocked page. This is
    /// normally identical to `markerValue`; a blocked marker wraps it.
    let resumeMarkerValue: String
    let candidates: [LegacyInboxProjectionRepairCandidate]
    let isComplete: Bool
}

enum LegacyInboxProjectionRemoteState: Sendable {
    case labels([String])
    /// Gmail confirmed the thread no longer exists. The conditional apply
    /// removes the stale cache row before allowing the cursor to progress.
    case missing
}

struct LegacyInboxProjectionRepairApplyResult: Sendable {
    struct UpdatedThread: Sendable {
        let accountID: String
        let threadID: String
    }

    let didAdvanceCursor: Bool
    let updatedThreads: [UpdatedThread]
}

enum NativeDraftDeletePreparation: Equatable, Sendable {
    case localTombstoned
    case remote(gmailDraftID: String)
}

struct DraftRemoteCreateReservation: Equatable, Sendable {
    let draft: DraftRecord
    let requiresDuplicateCleanup: Bool
}

enum DraftCreateNoMatchResult: Equatable, Sendable {
    case waiting(DraftRecord)
    case createEligible(DraftRecord)
}

enum DraftTerminalNoMatchResult: Equatable, Sendable {
    case waiting
    case cleanupEligible
}

enum MailPersistenceError: Error {
    case loadFailed(Error)
    case invalidAccountScopedModel(expected: [String], actual: [String])
    case projectionBackfillFailed(Error)
    case projectionMigrationRequired
    case operationRecoveryFailed(Error)
    case accountNotFound(id: String)
    case invalidLabelID
}

enum DomainAvatarCacheEntry: Equatable, Sendable {
    case missing
    case fallback
    case image(Data)
}

struct AttachmentRepairRecord: Equatable, Sendable {
    let rowURI: URL
    let accountID: String
    let messageID: String
    let attachmentID: String
    let filename: String
    let mimeType: String
    let sizeBytes: Int64
    let contentID: String?
    let inline: Bool
    /// Legacy schema field; remove at the next Core Data model-version bump.
    /// Cache reuse is deterministic and does not consult this path.
    let downloadedPath: String?
}

private struct IndexedContactCandidate {
    let accountID: String
    let email: String
    var displayName: String?
    var firstSeenAt: Date
    var nameSeenAt: Date?
    var lastSeenAt: Date
}

enum AttachmentRepairPersistenceError: Error, Equatable, Sendable {
    case ambiguousOrCorruptRecord
    case invalidRowURI
    case rowNotFound
    case collision
    case staleState
}

/// Owns the mail projection and local-only work. An open or migration failure
/// must never silently replace pending sends and drafts with an empty store.
final class MailPersistenceController: @unchecked Sendable {
    private struct LegacyInboxProjectionRepairCursor: Codable {
        let accountID: String
        let threadID: String
    }

    private struct LegacyInboxProjectionRepairBlockedMarker: Codable {
        let resumeMarkerValue: String
        let blockedAt: Date
    }

    static let modelName = "ZenMail"
    static let threadProjectionFetchBatchSize = 50
    static let threadProjectionVersion: Int64 = 2
    static let legacyInboxProjectionRepairMetaKey = "legacy_inbox_projection_repair_v1"
    static let outgoingAttachmentDraftCleanupMetaKeyPrefix = "outgoing_attachment_draft_cleanup:"
    static let sentReconciliationMetaKeyPrefix = "sent_reconciliation:"
    static let sentDraftReservationMetaKeyPrefix = "sent_draft_reservation:"
    static let draftCreateNoMatchOwner = "reconciliation-no-match"
    private static let definiteCreateRetryOwner = "definite-create-retry"
    static let accountScopedEntityNames = [
        "Thread", "Message", "MessageContent", "Attachment", "SenderRule",
        "SnoozedItem", "FollowUpReminder", "Draft", "UserAction", "Identity", "Meta", "MailOperationRecord",
        "ContactIndex",
    ]

    let container: NSPersistentContainer
    /// Long-lived private-queue context for UI projections. Synchronous local
    /// reads no longer hop through `viewContext` and block SwiftUI/AppKit work.
    private let projectionContext: NSManagedObjectContext
    /// Long-lived private-queue context for the engine, sync, and send readers. They used to read
    /// through the main-queue `viewContext`, so every sync pass and action waited for main.
    private let readContext: NSManagedObjectContext
    private let accountMutationQueue = DispatchQueue(label: "zenmail.account-mutations")
    private let actionMutationQueue = DispatchQueue(label: "zenmail.user-actions")
    private let syncReadClockLock = NSLock()
    /// Last issued sync-read epoch; `nil` until first use, then resumed above every stored
    /// `acceptedEpoch` so the order survives relaunch without a write per read.
    private var syncReadEpoch: Int64?
    private let draftMutationQueue = DispatchQueue(label: "zenmail.drafts")
    private let operationMutationQueue = DispatchQueue(label: "zenmail.mail-operations")
    /// Protects current-launch optimistic actions from the compatibility
    /// repair. Rows updated after controller construction are current work,
    /// not legacy data.
    private let legacyInboxProjectionRepairCutoff: Date
    private let launchRecoveryLock = NSLock()
    private var launchRecoveryCompleted = false
    private let launchRecoveryAttempt: @Sendable () throws -> Void
    private let projectionBatchObserver: @Sendable (Int) -> Void
    private let projectionCompatibilityBatchObserver: @Sendable (Int) -> Void
    private let projectionCompatibilityMessageBatchObserver: @Sendable (Int) -> Void
    private let projectionCompatibilityAttachmentBatchObserver: @Sendable (Int) -> Void
    private let operationWallClock: any MailOperationWallClock
    private let deleteCoordinationAttempt: @Sendable () -> MailOperationDeleteCoordinationResult?
    private let localSentLabelReadObserver: @Sendable () -> Void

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
        try Self.validateAccountScopedModel(
            entityNames: Self.accountScopedEntityNames,
            model: model
        )
        let persistentContainer = NSPersistentContainer(
            name: Self.modelName,
            managedObjectModel: model
        )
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

        projectionContext = persistentContainer.newBackgroundContext()
        projectionContext.name = "zenmail.projections"
        projectionContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        projectionContext.automaticallyMergesChangesFromParent = true
        projectionContext.undoManager = nil

        readContext = persistentContainer.newBackgroundContext()
        readContext.name = "zenmail.reads"
        readContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        readContext.automaticallyMergesChangesFromParent = true
        readContext.undoManager = nil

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

    private func newOperationContext() -> NSManagedObjectContext {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSErrorMergePolicy
        return context
    }

    func hasAnyMailOperationRecord() throws -> Bool {
        let context = newOperationContext()
        var result = false
        var capturedError: Error?
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
                request.fetchLimit = 1
                result = try context.count(for: request) > 0
            } catch {
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return result
    }

    func mailOperationRecordCount(accountID: String? = nil) throws -> Int {
        let context = newOperationContext()
        var result = 0
        var capturedError: Error?
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
                if let accountID {
                    request.predicate = NSPredicate(format: "accountID == %@", accountID)
                }
                result = try context.count(for: request)
            } catch {
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return result
    }

    func claimMailOperation(_ claim: MailOperationClaimRequest) -> MailOperationClaimResult {
        operationMutationQueue.sync {
            let context = newOperationContext()
            var result = MailOperationClaimResult.persistenceFailure
            var saveFailed = false
            context.performAndWait {
                do {
                    if let existing = try fetchMailOperationRecord(
                        accountID: claim.accountID,
                        requestID: claim.requestID,
                        in: context
                    ) {
                        result = try inspectMailOperationRecord(existing, for: claim, in: context)
                        return
                    }

                    let accountRequest = NSFetchRequest<NSManagedObject>(entityName: "Account")
                    accountRequest.predicate = NSPredicate(format: "accountID == %@", claim.accountID)
                    accountRequest.fetchLimit = 1
                    guard let account = try context.fetch(accountRequest).first else {
                        result = .accountNotFound
                        return
                    }

                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    let resourceHashesData = try encoder.encode(claim.audit.resourceHashes)
                    let record = NSEntityDescription.insertNewObject(
                        forEntityName: "MailOperationRecord",
                        into: context
                    )
                    record.setValue(claim.accountID, forKey: "accountID")
                    record.setValue(claim.requestID.uuidString, forKey: "requestID")
                    record.setValue(claim.operationID, forKey: "operationID")
                    record.setValue(claim.inputFingerprint, forKey: "inputFingerprint")
                    record.setValue(MailOperationRecordState.inProgress.rawValue, forKey: "state")
                    record.setValue(operationWallClock.now(), forKey: "createdAt")
                    record.setValue(nil, forKey: "completedAt")
                    record.setValue(nil, forKey: "envelopeData")
                    record.setValue(claim.audit.accountHash, forKey: "accountHash")
                    record.setValue(resourceHashesData, forKey: "resourceHashesData")
                    record.setValue(claim.audit.actorKind, forKey: "actorKind")
                    record.setValue(claim.audit.actorSessionHash, forKey: "actorSessionHash")
                    record.setValue(claim.audit.risk.rawValue, forKey: "risk")
                    record.setValue(MailOperationApprovalOutcome.notEvaluated.rawValue, forKey: "approvalOutcome")
                    record.setValue("", forKey: "resultCode")
                    record.setValue(Int64(0), forKey: "durationMilliseconds")
                    record.setValue(account, forKey: "account")
                    try context.save()
                    result = .won
                } catch {
                    context.rollback()
                    saveFailed = true
                }
            }
            guard saveFailed else { return result }
            return inspectMailOperationAfterClaimConflict(claim)
        }
    }

    func finalizeMailOperation(
        _ finalize: MailOperationFinalizeRequest
    ) -> MailOperationFinalizeResult {
        operationMutationQueue.sync {
            guard finalize.state == .completed || finalize.state == .failed else {
                return .persistenceFailure
            }
            let context = newOperationContext()
            var result = MailOperationFinalizeResult.persistenceFailure
            context.performAndWait {
                do {
                    guard let record = try fetchMailOperationRecord(
                        accountID: finalize.accountID,
                        requestID: finalize.requestID,
                        in: context
                    ) else {
                        result = .mismatch
                        return
                    }
                    guard
                        record.value(forKey: "operationID") as? String == finalize.operationID,
                        record.value(forKey: "inputFingerprint") as? String
                            == finalize.inputFingerprint
                    else {
                        result = .mismatch
                        return
                    }
                    guard
                        let rawState = record.value(forKey: "state") as? String,
                        let state = MailOperationRecordState(rawValue: rawState)
                    else {
                        return
                    }
                    guard state == .inProgress else {
                        result = state == .completed || state == .failed
                            ? .alreadyTerminal : .mismatch
                        return
                    }
                    applyTerminalFinalize(finalize, to: record)
                    try context.save()
                    result = .finalized
                } catch {
                    context.rollback()
                }
            }
            return result
        }
    }

    func persistMailOperationApproval(
        for claim: MailOperationClaimRequest,
        draftID: String,
        outcome: MailOperationApprovalOutcome
    ) -> MailOperationApprovalPersistenceResult {
        guard outcome == .approved || outcome == .notRequired else { return .mismatch }
        return draftMutationQueue.sync {
            operationMutationQueue.sync {
                let context = newOperationContext()
                var result = MailOperationApprovalPersistenceResult.persistenceFailure
                context.performAndWait {
                    do {
                        var requiresNativeCoordination = false
                        guard
                            let record = try fetchMailOperationRecord(
                                accountID: claim.accountID,
                                requestID: claim.requestID,
                                in: context
                            ),
                            record.value(forKey: "operationID") as? String == claim.operationID,
                            record.value(forKey: "inputFingerprint") as? String == claim.inputFingerprint,
                            record.value(forKey: "state") as? String == MailOperationRecordState.inProgress.rawValue,
                            let rawApproval = record.value(forKey: "approvalOutcome") as? String,
                            let storedApproval = MailOperationApprovalOutcome(rawValue: rawApproval)
                        else {
                            result = .mismatch
                            return
                        }
                        guard storedApproval == .notEvaluated || storedApproval == outcome else {
                            result = .mismatch
                            return
                        }
                        if let draft = try fetchDraft(
                            accountID: claim.accountID,
                            draftID: draftID,
                            includeTombstoned: true,
                            in: context
                        ), (draft.value(forKey: "tombstoned") as? Bool) != true {
                            let state = draft.value(forKey: "syncState") as? String ?? "dirty"
                            if state == "deletePending" {
                                guard
                                    draft.value(forKey: "pendingOperationRequestID") as? String
                                        == claim.requestID.uuidString,
                                    draft.value(forKey: "gmailDraftID") as? String != nil
                                else {
                                    result = .invalidDraftState
                                    return
                                }
                            } else if let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String {
                                guard !gmailDraftID.isEmpty,
                                    !["creating", "createUncertain"].contains(state)
                                else {
                                    result = .invalidDraftState
                                    return
                                }
                                draft.setValue("deletePending", forKey: "syncState")
                                draft.setValue(claim.requestID.uuidString, forKey: "pendingOperationRequestID")
                                draft.setValue(state, forKey: "preDeleteSyncState")
                            } else if state != "dirty" {
                                result = .invalidDraftState
                                return
                            }
                            requiresNativeCoordination = true
                        }
                        if storedApproval == .notEvaluated {
                            record.setValue(outcome.rawValue, forKey: "approvalOutcome")
                        }
                        if context.hasChanges {
                            try context.save()
                            result = requiresNativeCoordination ? .preparedNativeDraft : .recorded
                        } else {
                            result = requiresNativeCoordination
                                ? .alreadyPreparedNativeDraft : .alreadyRecorded
                        }
                    } catch {
                        context.rollback()
                    }
                }
                return result
            }
        }
    }

    func recoverInterruptedMailOperations() throws {
        var capturedError: Error?
        operationMutationQueue.sync {
            let context = newOperationContext()
            context.performAndWait {
                do {
                    let creatingDrafts = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    creatingDrafts.predicate = NSPredicate(format: "syncState == %@", "creating")
                    for draft in try context.fetch(creatingDrafts) {
                        draft.setValue("createUncertain", forKey: "syncState")
                    }

                    let operationRequest = NSFetchRequest<NSManagedObject>(
                        entityName: "MailOperationRecord"
                    )
                    operationRequest.predicate = NSPredicate(
                        format: "state == %@ AND operationID IN %@",
                        MailOperationRecordState.inProgress.rawValue,
                        ["createDraft", "deleteDraft"]
                    )
                    for record in try context.fetch(operationRequest) {
                        if record.value(forKey: "operationID") as? String == "createDraft" {
                            // The raw draft identifier intentionally is not in
                            // the audit receipt. Offer a resume after restart;
                            // the next claim validates the caller-supplied ID
                            // against the durable lifecycle row.
                            record.setValue(
                                MailOperationRecordState.resumable.rawValue,
                                forKey: "state"
                            )
                            continue
                        }
                        guard
                            let accountID = record.value(forKey: "accountID") as? String,
                            let requestID = record.value(forKey: "requestID") as? String
                        else {
                            continue
                        }
                        let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                        draftRequest.predicate = NSPredicate(
                            format: "accountID == %@ AND syncState == %@ AND pendingOperationRequestID == %@",
                            accountID,
                            "deletePending",
                            requestID
                        )
                        draftRequest.fetchLimit = 1
                        if let draft = try context.fetch(draftRequest).first {
                            draft.setValue(true, forKey: "tombstoned")
                            record.setValue(MailOperationRecordState.resumable.rawValue, forKey: "state")
                        }
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
        }
        if let capturedError { throw capturedError }
    }

    /// Performs process-start recovery exactly when the production engine is
    /// ready to own operation execution. Additional controllers remain passive.
    func performLaunchRecovery() throws {
        launchRecoveryLock.lock()
        defer { launchRecoveryLock.unlock() }
        guard !launchRecoveryCompleted else { return }
        do {
            try launchRecoveryAttempt()
            try recoverInterruptedMailOperations()
            launchRecoveryCompleted = true
        } catch {
            throw MailPersistenceError.operationRecoveryFailed(error)
        }
    }

    func coordinateDeleteDraftOperation(
        draftID: String,
        finalize: MailOperationFinalizeRequest,
        outcome: MailOperationDeleteCoordinationOutcome
    ) -> MailOperationDeleteCoordinationResult {
        if let forcedResult = deleteCoordinationAttempt() {
            return forcedResult
        }
        return operationMutationQueue.sync {
            let context = newOperationContext()
            var result = MailOperationDeleteCoordinationResult.persistenceFailure
            context.performAndWait {
                do {
                    guard let record = try fetchMailOperationRecord(
                        accountID: finalize.accountID,
                        requestID: finalize.requestID,
                        in: context
                    ) else {
                        result = .mismatch
                        return
                    }
                    guard
                        record.value(forKey: "operationID") as? String == "deleteDraft",
                        finalize.operationID == "deleteDraft",
                        record.value(forKey: "inputFingerprint") as? String
                            == finalize.inputFingerprint,
                        record.value(forKey: "state") as? String
                            == MailOperationRecordState.inProgress.rawValue
                    else {
                        result = .mismatch
                        return
                    }
                    let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    draftRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND draftID == %@ AND syncState == %@ AND pendingOperationRequestID == %@ AND tombstoned == YES",
                        finalize.accountID,
                        draftID,
                        "deletePending",
                        finalize.requestID.uuidString
                    )
                    draftRequest.fetchLimit = 1
                    guard let draft = try context.fetch(draftRequest).first else {
                        result = .mismatch
                        return
                    }

                    switch outcome {
                    case .transient:
                        record.setValue(MailOperationRecordState.resumable.rawValue, forKey: "state")
                        record.setValue(finalize.approvalOutcome.rawValue, forKey: "approvalOutcome")
                        record.setValue(nil, forKey: "completedAt")
                        record.setValue(nil, forKey: "envelopeData")
                        try context.save()
                        result = .resumable
                    case .succeeded:
                        guard finalize.state == .completed else {
                            result = .mismatch
                            return
                        }
                        applyTerminalFinalize(finalize, to: record)
                        try markOutgoingAttachmentDraftCleanup(
                            accountID: finalize.accountID,
                            draftID: draftID,
                            in: context
                        )
                        context.delete(draft)
                        try context.save()
                        result = .finalized
                    case .localSucceeded:
                        guard finalize.state == .completed else {
                            result = .mismatch
                            return
                        }
                        applyTerminalFinalize(finalize, to: record)
                        try markOutgoingAttachmentDraftCleanup(
                            accountID: finalize.accountID,
                            draftID: draftID,
                            in: context
                        )
                        context.delete(draft)
                        try context.save()
                        result = .finalized
                    case .permanentFailure:
                        guard finalize.state == .failed else {
                            result = .mismatch
                            return
                        }
                        applyTerminalFinalize(finalize, to: record)
                        try context.save()
                        result = .finalized
                    }
                } catch {
                    context.rollback()
                }
            }
            return result
        }
    }

    func hasInProgressMailOperation(
        accountID: String,
        requestID: UUID,
        operationID: String
    ) -> Bool {
        operationMutationQueue.sync {
            let context = newOperationContext()
            var result = false
            context.performAndWait {
                guard let record = try? fetchMailOperationRecord(
                    accountID: accountID,
                    requestID: requestID,
                    in: context
                ) else { return }
                result = record.value(forKey: "operationID") as? String == operationID
                    && record.value(forKey: "state") as? String
                        == MailOperationRecordState.inProgress.rawValue
            }
            return result
        }
    }

    func coordinateCreateDraftOperation(
        draftID: String,
        gmailDraftID: String?,
        threadID: String? = nil,
        sentSnapshot: DraftSaveRequest?,
        finalize: MailOperationFinalizeRequest
    ) -> MailOperationDeleteCoordinationResult {
        draftMutationQueue.sync {
            operationMutationQueue.sync {
                let context = newOperationContext()
                var result = MailOperationDeleteCoordinationResult.persistenceFailure
                context.performAndWait {
                    do {
                        guard
                            let record = try fetchMailOperationRecord(
                                accountID: finalize.accountID,
                                requestID: finalize.requestID,
                                in: context
                            ),
                            record.value(forKey: "operationID") as? String == "createDraft",
                            finalize.operationID == "createDraft",
                            record.value(forKey: "inputFingerprint") as? String
                                == finalize.inputFingerprint,
                            record.value(forKey: "state") as? String
                                == MailOperationRecordState.inProgress.rawValue
                        else {
                            result = .mismatch
                            return
                        }
                        let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                        request.predicate = NSPredicate(
                            format: "accountID == %@ AND draftID == %@ AND tombstoned == NO",
                            finalize.accountID,
                            draftID
                        )
                        request.fetchLimit = 1
                        guard let draft = try context.fetch(request).first else {
                            result = .mismatch
                            return
                        }
                        let state = draft.value(forKey: "syncState") as? String
                        let owner = draft.value(forKey: "pendingOperationRequestID") as? String
                        if finalize.state == .completed, let gmailDraftID {
                            if state == "creating", owner == finalize.requestID.uuidString {
                                guard let sentSnapshot, sentSnapshot.draftID == draftID else {
                                    result = .mismatch
                                    return
                                }
                                let contentMatches = draftContentMatches(
                                    draft,
                                    request: sentSnapshot
                                )
                                let durableUpdatedAt = draft.value(forKey: "updatedAt") as? Date
                                    ?? Date()
                                draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                                if let threadID, !threadID.isEmpty,
                                   draft.value(forKey: "threadID") as? String
                                    == sentSnapshot.threadID {
                                    draft.setValue(threadID, forKey: "threadID")
                                }
                                draft.setValue(
                                    contentMatches ? "synced" : "dirty",
                                    forKey: "syncState"
                                )
                                draft.setValue(false, forKey: "requiresRemoteCreate")
                                draft.setValue(nil, forKey: "pendingOperationRequestID")
                                draft.setValue(
                                    max(durableUpdatedAt, Date()),
                                    forKey: "updatedAt"
                                )
                            } else {
                                guard ["synced", "dirty"].contains(state),
                                      draft.value(forKey: "gmailDraftID") as? String
                                        == gmailDraftID
                                else {
                                    result = .mismatch
                                    return
                                }
                            }
                            applyTerminalFinalize(finalize, to: record)
                            try context.save()
                            result = .finalized
                        } else if finalize.state == .resumable, gmailDraftID == nil {
                            let ownsUncertain = state == "createUncertain"
                            let ownsCreating = state == "creating"
                                && owner == finalize.requestID.uuidString
                            let eligibleNoMatch = state == "dirty"
                                && draft.value(forKey: "gmailDraftID") == nil
                                && (draft.value(forKey: "requiresRemoteCreate") as? Bool) == true
                                && owner == nil
                            guard ownsCreating || ownsUncertain || eligibleNoMatch else {
                                result = .mismatch
                                return
                            }
                            if ownsCreating {
                                draft.setValue("createUncertain", forKey: "syncState")
                            }
                            record.setValue(
                                MailOperationRecordState.resumable.rawValue,
                                forKey: "state"
                            )
                            record.setValue(
                                finalize.approvalOutcome.rawValue,
                                forKey: "approvalOutcome"
                            )
                            record.setValue(nil, forKey: "completedAt")
                            record.setValue(nil, forKey: "envelopeData")
                            try context.save()
                            result = .resumable
                        } else {
                            result = .mismatch
                        }
                    } catch {
                        context.rollback()
                    }
                }
                return result
            }
        }
    }

    func failCreateUncertainOperation(
        draftID: String,
        finalize: MailOperationFinalizeRequest,
        transitionFromCreating: Bool
    ) -> MailOperationDeleteCoordinationResult {
        operationMutationQueue.sync {
            let context = newOperationContext()
            var result = MailOperationDeleteCoordinationResult.persistenceFailure
            context.performAndWait {
                do {
                    guard
                        finalize.state == .failed,
                        let record = try fetchMailOperationRecord(
                            accountID: finalize.accountID,
                            requestID: finalize.requestID,
                            in: context
                        ),
                        record.value(forKey: "operationID") as? String == finalize.operationID,
                        record.value(forKey: "inputFingerprint") as? String
                            == finalize.inputFingerprint,
                        let recordState = record.value(forKey: "state") as? String,
                        recordState == MailOperationRecordState.inProgress.rawValue
                            || recordState == MailOperationRecordState.resumable.rawValue
                    else {
                        result = .mismatch
                        return
                    }
                    let expectedState = transitionFromCreating ? "creating" : "createUncertain"
                    let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    draftRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND draftID == %@ AND syncState == %@ AND pendingOperationRequestID == %@",
                        finalize.accountID,
                        draftID,
                        expectedState,
                        finalize.requestID.uuidString
                    )
                    draftRequest.fetchLimit = 1
                    guard let draft = try context.fetch(draftRequest).first else {
                        result = .mismatch
                        return
                    }
                    draft.setValue("createUncertain", forKey: "syncState")
                    applyTerminalFinalize(finalize, to: record)
                    try context.save()
                    result = .finalized
                } catch {
                    context.rollback()
                }
            }
            return result
        }
    }

    private func applyTerminalFinalize(
        _ finalize: MailOperationFinalizeRequest,
        to record: NSManagedObject
    ) {
        record.setValue(finalize.state.rawValue, forKey: "state")
        record.setValue(finalize.envelopeData, forKey: "envelopeData")
        record.setValue(finalize.resultCode.persistedValue, forKey: "resultCode")
        record.setValue(finalize.approvalOutcome.rawValue, forKey: "approvalOutcome")
        record.setValue(operationWallClock.now(), forKey: "completedAt")
        record.setValue(max(Int64(0), finalize.durationMilliseconds), forKey: "durationMilliseconds")
    }

    private func inspectMailOperationAfterClaimConflict(
        _ claim: MailOperationClaimRequest
    ) -> MailOperationClaimResult {
        let context = newOperationContext()
        var result = MailOperationClaimResult.persistenceFailure
        context.performAndWait {
            do {
                guard let existing = try fetchMailOperationRecord(
                    accountID: claim.accountID,
                    requestID: claim.requestID,
                    in: context
                ) else {
                    return
                }
                result = try inspectMailOperationRecord(existing, for: claim, in: context)
            } catch {
                result = .persistenceFailure
            }
        }
        return result
    }

    private func inspectMailOperationRecord(
        _ record: NSManagedObject,
        for claim: MailOperationClaimRequest,
        in context: NSManagedObjectContext
    ) throws -> MailOperationClaimResult {
        guard
            record.value(forKey: "operationID") as? String == claim.operationID,
            record.value(forKey: "inputFingerprint") as? String == claim.inputFingerprint
        else {
            return .conflict
        }
        guard
            let rawState = record.value(forKey: "state") as? String,
            let state = MailOperationRecordState(rawValue: rawState)
        else {
            return .persistenceFailure
        }
        switch state {
        case .inProgress:
            return .inProgress
        case .resumable:
            guard claim.resourceKind == "draft", let draftID = claim.recoveryDraftID else {
                return .persistenceFailure
            }
            let draftRequest = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            if claim.operationID == "deleteDraft" {
                draftRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND draftID == %@ AND syncState == %@ AND pendingOperationRequestID == %@ AND tombstoned == YES",
                    claim.accountID,
                    draftID,
                    "deletePending",
                    claim.requestID.uuidString
                )
            } else if claim.operationID == "createDraft" {
                draftRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND draftID == %@ AND tombstoned == NO",
                    claim.accountID,
                    draftID
                )
            } else {
                return .persistenceFailure
            }
            draftRequest.fetchLimit = 1
            let draft = try context.fetch(draftRequest).first
            if claim.operationID == "deleteDraft", draft == nil {
                return .persistenceFailure
            }
            if claim.operationID == "createDraft" {
                guard let draft else { return .persistenceFailure }
                let state = draft.value(forKey: "syncState") as? String
                let owner = draft.value(forKey: "pendingOperationRequestID") as? String
                let uncertain = state == "createUncertain"
                let eligibleNoMatch = state == "dirty"
                    && draft.value(forKey: "gmailDraftID") == nil
                    && (draft.value(forKey: "requiresRemoteCreate") as? Bool) == true
                    && owner == nil
                let remoteKnown = ["synced", "dirty"].contains(state)
                    && draft.value(forKey: "gmailDraftID") != nil
                guard uncertain || eligibleNoMatch || remoteKnown else {
                    return .persistenceFailure
                }
            }
            guard
                let rawApproval = record.value(forKey: "approvalOutcome") as? String,
                var approval = MailOperationApprovalOutcome(rawValue: rawApproval)
            else {
                return .persistenceFailure
            }
            if claim.operationID == "createDraft", approval == .notEvaluated {
                // Draft writes never require approval. A crash can occur after
                // the claim save but before the executor persists its ordinary
                // `notRequired` outcome, so normalize it only after validating
                // the exact durable create lifecycle row above.
                approval = .notRequired
                record.setValue(approval.rawValue, forKey: "approvalOutcome")
            }
            guard approval == .approved || approval == .notRequired else {
                return .persistenceFailure
            }
            record.setValue(MailOperationRecordState.inProgress.rawValue, forKey: "state")
            try context.save()
            if claim.operationID == "createDraft" {
                return .won
            }
            return .resumedDelete(approvalOutcome: approval)
        case .completed, .failed:
            if let envelope = record.value(forKey: "envelopeData") as? Data {
                return .terminalReplay(envelope)
            }
            guard
                state == .completed,
                record.value(forKey: "resultCode") as? String == "success",
                record.value(forKey: "risk") as? String == MailOperationRisk.read.rawValue
            else {
                return .persistenceFailure
            }
            return .terminalReadWithoutReplay
        }
    }

    private func fetchMailOperationRecord(
        accountID: String,
        requestID: UUID,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MailOperationRecord")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND requestID == %@",
            accountID,
            requestID.uuidString
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }


    /// Advances the resumable projection migration by at most ten threads.
    /// Controller construction is deliberately passive so opening a store can
    /// never scan an entire mailbox on the launch-critical path.
    @discardableResult
    func advanceThreadProjectionMigration(batchLimit: Int = 10) throws -> Bool {
        let context = newBackgroundContext()
        var capturedError: Error?
        var completed = false
        context.performAndWait {
            do {
                let effectiveLimit = min(10, max(1, batchLimit))
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                request.predicate = NSPredicate(
                    format: "projectionVersion != %lld",
                    Self.threadProjectionVersion
                )
                request.sortDescriptors = [
                    NSSortDescriptor(key: "accountID", ascending: true),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchLimit = effectiveLimit
                let threads = try context.fetch(request)
                for thread in threads {
                    guard
                        let accountID = thread.value(forKey: "accountID") as? String,
                        let threadID = thread.value(forKey: "threadID") as? String
                    else {
                        throw MailPersistenceError.projectionBackfillFailed(
                            NSError(domain: "zenmail.thread-projection", code: 1)
                        )
                    }
                    try recomputeThreadProjection(
                        thread,
                        accountID: accountID,
                        threadID: threadID,
                        in: context
                    )
                }
                if context.hasChanges {
                    try context.save()
                }
                let remaining = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
                remaining.predicate = NSPredicate(
                    format: "projectionVersion != %lld",
                    Self.threadProjectionVersion
                )
                remaining.resultType = .managedObjectIDResultType
                remaining.fetchLimit = 1
                completed = try context.fetch(remaining).isEmpty
            } catch {
                context.rollback()
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return completed
    }

    /// Materializes system-label membership in bounded batches. Until each row
    /// reaches version 1, mailbox predicates retain their exact JSON-label
    /// fallback so an upgrade can never temporarily hide cached mail. Rows
    /// whose local archive state conflicts with an INBOX label stay untouched:
    /// only Gmail reconciliation can decide whether they were a retired local
    /// policy result or a current optimistic action.
    @discardableResult
    func advanceMailboxIndexMigration(batchLimit: Int = 500) throws -> Bool {
        try advanceMailboxIndexMigrationProgress(batchLimit: batchLimit).isComplete
    }

    func advanceMailboxIndexMigrationProgress(
        batchLimit: Int = 500
    ) throws -> MailboxIndexMigrationProgress {
        let context = newBackgroundContext()
        var capturedError: Error?
        var progress = MailboxIndexMigrationProgress(isComplete: false, hasProtectedRows: false)
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                let unresolvedInboxProjection = NSCompoundPredicate(
                    andPredicateWithSubpredicates: [
                        NSPredicate(format: "archived == YES"),
                        NSPredicate(format: "labels CONTAINS %@", "\"INBOX\""),
                    ]
                )
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "mailboxIndexVersion != 1"),
                    NSCompoundPredicate(notPredicateWithSubpredicate: unresolvedInboxProjection),
                ])
                request.sortDescriptors = [
                    NSSortDescriptor(key: "accountID", ascending: true),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchLimit = min(500, max(1, batchLimit))
                for thread in try context.fetch(request) {
                    let labels = decodeJSON(
                        [String].self,
                        from: thread.value(forKey: "labels") as? String
                    ) ?? []
                    materializeMailboxIndex(labels: labels, on: thread)
                }
                if context.hasChanges { try context.save() }
                let remaining = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
                remaining.predicate = NSPredicate(format: "mailboxIndexVersion != 1")
                remaining.resultType = .managedObjectIDResultType
                remaining.fetchLimit = 1
                let protectedRows = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
                protectedRows.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "mailboxIndexVersion != 1"),
                    unresolvedInboxProjection,
                ])
                protectedRows.resultType = .managedObjectIDResultType
                protectedRows.fetchLimit = 1
                progress = MailboxIndexMigrationProgress(
                    isComplete: try context.fetch(remaining).isEmpty,
                    hasProtectedRows: !(try context.fetch(protectedRows)).isEmpty
                )
            } catch {
                context.rollback()
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
        return progress
    }

    /// Returns a bounded, unmodified page of historical rows whose cached
    /// mailbox projection says archived despite an INBOX label. Gmail remains
    /// the source of truth: callers must fetch current metadata before asking
    /// `applyLegacyInboxProjectionRepairBatch` to change any local row.
    func legacyInboxProjectionRepairBatch(
        batchLimit: Int = 20
    ) throws -> LegacyInboxProjectionRepairBatch {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var batch = LegacyInboxProjectionRepairBatch(
                markerValue: "complete",
                resumeMarkerValue: "complete",
                candidates: [],
                isComplete: true
            )
            context.performAndWait {
                do {
                    let marker = try fetchOrInsertMeta(
                        accountID: "",
                        key: Self.legacyInboxProjectionRepairMetaKey,
                        in: context
                    )
                    marker.setValue("", forKey: "accountID")
                    marker.setValue(Self.legacyInboxProjectionRepairMetaKey, forKey: "key")
                    let markerValue = marker.value(forKey: "value") as? String ?? ""
                    if markerValue == "complete" {
                        return
                    }

                    let blockedMarker = decodeJSON(
                        LegacyInboxProjectionRepairBlockedMarker.self,
                        from: markerValue
                    )
                    if let blockedMarker,
                       blockedMarker.blockedAt >= legacyInboxProjectionRepairCutoff {
                        // A local mailbox action changed this page after the
                        // fetch began. Keep the cursor durable but defer it
                        // until a future controller lifetime can re-check
                        // Gmail without racing the same action.
                        batch = LegacyInboxProjectionRepairBatch(
                            markerValue: markerValue,
                            resumeMarkerValue: blockedMarker.resumeMarkerValue,
                            candidates: [],
                            isComplete: false
                        )
                        return
                    }
                    let resumeMarkerValue = blockedMarker?.resumeMarkerValue ?? markerValue

                    let cursor = decodeJSON(
                        LegacyInboxProjectionRepairCursor.self,
                        from: resumeMarkerValue
                    )
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    var predicates: [NSPredicate] = [
                        NSPredicate(format: "archived == YES"),
                        NSPredicate(format: "labels CONTAINS %@", "\"INBOX\""),
                        NSPredicate(
                            format: "updatedAt <= %@",
                            legacyInboxProjectionRepairCutoff as NSDate
                        ),
                    ]
                    if let cursor {
                        predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                            NSPredicate(format: "accountID > %@", cursor.accountID),
                            NSCompoundPredicate(andPredicateWithSubpredicates: [
                                NSPredicate(format: "accountID == %@", cursor.accountID),
                                NSPredicate(format: "threadID > %@", cursor.threadID),
                            ]),
                        ]))
                    }
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
                    request.sortDescriptors = [
                        NSSortDescriptor(key: "accountID", ascending: true),
                        NSSortDescriptor(key: "threadID", ascending: true),
                    ]
                    let effectiveLimit = min(20, max(1, batchLimit))
                    request.fetchLimit = effectiveLimit
                    let threads = try context.fetch(request)
                    let candidates = try threads.map { thread -> LegacyInboxProjectionRepairCandidate in
                        guard let accountID = thread.value(forKey: "accountID") as? String,
                              let threadID = thread.value(forKey: "threadID") as? String,
                              let updatedAt = thread.value(forKey: "updatedAt") as? Date
                        else {
                            throw MailPersistenceError.projectionBackfillFailed(
                                NSError(domain: "zenmail.legacy-inbox-repair", code: 1)
                            )
                        }
                        let labels = (decodeJSON(
                            [String].self,
                            from: thread.value(forKey: "labels") as? String
                        ) ?? []).sorted()
                        return LegacyInboxProjectionRepairCandidate(
                            accountID: accountID,
                            threadID: threadID,
                            expectedLabelIDs: labels,
                            expectedMailboxMutationRevision: thread.value(
                                forKey: "mailboxMutationRevision"
                            ) as? Int64 ?? 0,
                            expectedUpdatedAt: updatedAt
                        )
                    }

                    if candidates.isEmpty {
                        marker.setValue("complete", forKey: "value")
                        if context.hasChanges { try context.save() }
                        batch = LegacyInboxProjectionRepairBatch(
                            markerValue: "complete",
                            resumeMarkerValue: "complete",
                            candidates: [],
                            isComplete: true
                        )
                        return
                    }
                    batch = LegacyInboxProjectionRepairBatch(
                        markerValue: markerValue,
                        resumeMarkerValue: resumeMarkerValue,
                        candidates: candidates,
                        isComplete: false
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return batch
        }
    }

    /// Atomically records a fully resolved remote-label batch. A row is
    /// changed only if it is still the pre-launch stale projection selected by
    /// `legacyInboxProjectionRepairBatch` and no active mailbox action now
    /// owns it. A concurrent local action therefore wins over this historical
    /// compatibility work.
    func applyLegacyInboxProjectionRepairBatch(
        _ batch: LegacyInboxProjectionRepairBatch,
        remoteStates: [LegacyInboxProjectionRemoteState]
    ) throws -> LegacyInboxProjectionRepairApplyResult {
        guard !batch.isComplete else {
            return LegacyInboxProjectionRepairApplyResult(
                didAdvanceCursor: false,
                updatedThreads: []
            )
        }
        guard !batch.candidates.isEmpty else {
            return LegacyInboxProjectionRepairApplyResult(
                didAdvanceCursor: false,
                updatedThreads: []
            )
        }
        guard batch.candidates.count == remoteStates.count else {
            throw MailPersistenceError.projectionBackfillFailed(
                NSError(domain: "zenmail.legacy-inbox-repair", code: 2)
            )
        }
        return try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result = LegacyInboxProjectionRepairApplyResult(
                didAdvanceCursor: false,
                updatedThreads: []
            )
            context.performAndWait {
                do {
                    let marker = try fetchOrInsertMeta(
                        accountID: "",
                        key: Self.legacyInboxProjectionRepairMetaKey,
                        in: context
                    )
                    marker.setValue("", forKey: "accountID")
                    marker.setValue(Self.legacyInboxProjectionRepairMetaKey, forKey: "key")
                    guard marker.value(forKey: "value") as? String == batch.markerValue else {
                        return
                    }

                    // Validate every candidate before mutating any row or the
                    // cursor. If a user action began while metadata was in
                    // flight, retain this entire page for a later retry.
                    var resolved = [(
                        candidate: LegacyInboxProjectionRepairCandidate,
                        remoteState: LegacyInboxProjectionRemoteState,
                        thread: NSManagedObject
                    )]()
                    for (candidate, remoteState) in zip(batch.candidates, remoteStates) {
                        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                        request.predicate = NSPredicate(
                            format: "accountID == %@ AND threadID == %@",
                            candidate.accountID,
                            candidate.threadID
                        )
                        request.fetchLimit = 1
                        guard let thread = try context.fetch(request).first else {
                            // The account/thread was removed while the
                            // request was in flight, so no local state remains
                            // to protect or repair.
                            continue
                        }
                        guard try isStillLegacyInboxProjectionCandidate(
                            thread,
                            candidate: candidate,
                            in: context
                        ) else {
                            guard let blockedMarker = encodeJSON(
                                LegacyInboxProjectionRepairBlockedMarker(
                                    resumeMarkerValue: batch.resumeMarkerValue,
                                    blockedAt: Date()
                                )
                            ) else {
                                throw MailPersistenceError.projectionBackfillFailed(
                                    NSError(domain: "zenmail.legacy-inbox-repair", code: 5)
                                )
                            }
                            marker.setValue(blockedMarker, forKey: "value")
                            if context.hasChanges { try context.save() }
                            return
                        }
                        resolved.append((candidate, remoteState, thread))
                    }

                    var updatedThreads = [LegacyInboxProjectionRepairApplyResult.UpdatedThread]()
                    for (candidate, remoteState, thread) in resolved {
                        guard case let .labels(remoteLabels) = remoteState else {
                            try deleteLegacyInboxProjectionThread(
                                thread,
                                accountID: candidate.accountID,
                                in: context
                            )
                            updatedThreads.append(.init(
                                accountID: candidate.accountID,
                                threadID: candidate.threadID
                            ))
                            continue
                        }
                        let originalLabels = (decodeJSON(
                            [String].self,
                            from: thread.value(forKey: "labels") as? String
                        ) ?? []).sorted()
                        let originalUnread = thread.value(forKey: "unread") as? Bool ?? false
                        let originalArchived = thread.value(forKey: "archived") as? Bool ?? false
                        updateThreadLabels(remoteLabels, on: thread)
                        thread.setValue(Set(remoteLabels).contains("UNREAD"), forKey: "unread")
                        let currentLabels = Array(Set(remoteLabels)).sorted()
                        let currentUnread = Set(remoteLabels).contains("UNREAD")
                        let currentArchived = !Set(remoteLabels).contains("INBOX")
                        if originalLabels != currentLabels
                            || originalUnread != currentUnread
                            || originalArchived != currentArchived {
                            thread.setValue(Date(), forKey: "updatedAt")
                            updatedThreads.append(.init(
                                accountID: candidate.accountID,
                                threadID: candidate.threadID
                            ))
                        }
                    }

                    guard let last = batch.candidates.last,
                          let encodedCursor = encodeJSON(
                              LegacyInboxProjectionRepairCursor(
                                  accountID: last.accountID,
                                  threadID: last.threadID
                              )
                          )
                    else {
                        throw MailPersistenceError.projectionBackfillFailed(
                            NSError(domain: "zenmail.legacy-inbox-repair", code: 3)
                        )
                    }
                    marker.setValue(encodedCursor, forKey: "value")
                    if context.hasChanges { try context.save() }
                    result = LegacyInboxProjectionRepairApplyResult(
                        didAdvanceCursor: true,
                        updatedThreads: updatedThreads
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }

    /// True when an equivalent action is already pending/running/retrying for
    /// this account. Dedupe applies only to ACTIVE actions — a completed archive
    /// of a thread must never block archiving it again later.
    func hasActiveAction(accountID: String, dedupeKey: String, in context: NSManagedObjectContext) throws -> Bool {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND dedupeKey == %@ AND status IN %@",
            accountID, dedupeKey,
            [ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue]
        )
        request.fetchLimit = 1
        return try context.count(for: request) > 0
    }

    private func isStillLegacyInboxProjectionCandidate(
        _ thread: NSManagedObject,
        candidate: LegacyInboxProjectionRepairCandidate,
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let currentLabels = (decodeJSON(
            [String].self,
            from: thread.value(forKey: "labels") as? String
        ) ?? []).sorted()
        guard currentLabels == candidate.expectedLabelIDs,
              currentLabels.contains("INBOX"),
              thread.value(forKey: "archived") as? Bool == true,
              thread.value(forKey: "mailboxMutationRevision") as? Int64 ?? 0
                == candidate.expectedMailboxMutationRevision,
              thread.value(forKey: "updatedAt") as? Date == candidate.expectedUpdatedAt,
              candidate.expectedUpdatedAt <= legacyInboxProjectionRepairCutoff
        else {
            return false
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "accountID == %@ AND targetID == %@",
                candidate.accountID,
                candidate.threadID
            ),
            NSPredicate(
                format: "kind IN %@ AND status IN %@",
                [
                    NativeActionKind.archive.rawValue,
                    NativeActionKind.markRead.rawValue,
                    NativeActionKind.markUnread.rawValue,
                ],
                [ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue]
            ),
        ])
        request.fetchLimit = 1
        return try context.count(for: request) == 0
    }

    /// A confirmed Gmail 404 is authoritative only after the same stale-row
    /// and active-action guard above has passed. Remove dependent cache
    /// artifacts with the thread so a later index migration cannot revive it.
    private func deleteLegacyInboxProjectionThread(
        _ thread: NSManagedObject,
        accountID: String,
        in context: NSManagedObjectContext
    ) throws {
        guard let threadID = thread.value(forKey: "threadID") as? String else {
            throw MailPersistenceError.projectionBackfillFailed(
                NSError(domain: "zenmail.legacy-inbox-repair", code: 4)
            )
        }
        let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
        messageRequest.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        for message in try context.fetch(messageRequest) {
            if let gmailMessageID = message.value(forKey: "gmailMessageID") as? String {
                try deleteMessageArtifacts(
                    accountID: accountID,
                    gmailMessageID: gmailMessageID,
                    in: context
                )
            }
            context.delete(message)
        }
        context.delete(thread)
    }

    /// Number of unfinished mailbox actions for one account. The offline UI
    /// projects this durable queue state; it must not count completed history
    /// or another account's work.
    func activeActionCount(accountID: String) throws -> Int {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var count = 0
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND status IN %@",
                        accountID,
                        [ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue]
                    )
                    count = try context.count(for: request)
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return count
        }
    }

    /// Resets any `running` actions back to `pending` so they are retried.
    /// Must be called at launch, before any UI reads the UserAction table —
    /// callers on other contexts are not guaranteed to see the reset until
    /// their next fetch/refresh after this returns.
    @discardableResult
    func resetRunningActionsToPending() throws -> Set<String> {
        let context = newBackgroundContext()
        var capturedError: Error?
        var uncertainAccounts = Set<String>()
        context.performAndWait {
            do {
                let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                request.predicate = NSPredicate(format: "status == %@", ActionStatus.running.rawValue)
                let actions = try context.fetch(request)
                for action in actions {
                    if action.value(forKey: "kind") as? String == NativeActionKind.send.rawValue {
                        // The previous process could have died after Gmail accepted
                        // the write. Preserve the payload and dispatch marker.
                        action.setValue(ActionStatus.failedPermanent.rawValue, forKey: "status")
                        action.setValue("Delivery unconfirmed after interruption", forKey: "lastError")
                        if let id = action.value(forKey: "accountID") as? String { uncertainAccounts.insert(id) }
                    } else {
                        action.setValue(ActionStatus.pending.rawValue, forKey: "status")
                    }
                    action.setValue(Date(), forKey: "updatedAt")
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
        return uncertainAccounts
    }

    func enqueueAction(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        executeAfter: Date? = nil
    ) throws -> Bool {
        try enqueueOrReturnActiveAction(
            accountID: accountID,
            kind: kind,
            targetID: targetID,
            dedupeKey: dedupeKey,
            payload: payload,
            operationRequestID: nil,
            executeAfter: executeAfter
        ).inserted
    }

    func enqueueOrReturnActiveAction(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        operationRequestID: UUID?,
        executeAfter: Date? = nil
    ) throws -> NativeActionEnqueueResult {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: NativeActionEnqueueResult?
            context.performAndWait {
                do {
                    // A retried or raced request returns the row it already created.
                    if let operationRequestID,
                       let own = try existingAction(accountID: accountID, operationRequestID: operationRequestID, in: context) {
                        result = NativeActionEnqueueResult(action: try nativeUserAction(from: own), inserted: false)
                        return
                    }
                    if let duplicate = try activeDuplicate(
                        accountID: accountID,
                        kind: kind,
                        targetID: targetID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        in: context
                    ) {
                        result = NativeActionEnqueueResult(action: try nativeUserAction(from: duplicate), inserted: false)
                        return
                    }
                    let action = try insertAction(
                        accountID: accountID,
                        kind: kind,
                        targetID: targetID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        operationRequestID: operationRequestID,
                        executeAfter: executeAfter,
                        in: context
                    )
                    if kind.changesMailboxLabels {
                        try recomputePredictedLabels(accountID: accountID, threadID: targetID, in: context)
                    }
                    try context.save()
                    result = NativeActionEnqueueResult(
                        action: try nativeUserAction(from: action),
                        inserted: true
                    )
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            guard let result else {
                throw NSError(domain: "MailPersistenceController", code: 500)
            }
            return result
        }
    }

    /// Applies a mailbox action locally and records its intent in one transaction, so no sync write
    /// can land between what the user sees and the intent that explains it. The visible labels come
    /// from the prediction fold; only local-only state (snooze) is written directly.
    ///
    /// - Returns: `nil` when the thread is not cached.
    func stageMailboxIntent(
        accountID: String,
        kind: NativeActionKind,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        operationRequestID: UUID
    ) throws -> MailboxIntentStage? {
        if kind == .applyLabel || kind == .removeLabel {
            try validateLabelID(payload.labelID ?? "")
        }
        return try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var stage: MailboxIntentStage?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@", accountID, payload.threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else { return }
                    try adoptVisibleLabelsAsConfirmedIfUnknown(thread: thread, in: context)
                    let before = visibleMailboxState(of: thread)
                    switch kind {
                    case .archive:
                        try deleteSnoozedItems(accountID: accountID, threadID: payload.threadID, in: context)
                        thread.setValue(nil, forKey: "snoozedUntil")
                    case .snooze:
                        thread.setValue(
                            payload.until.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                            forKey: "snoozedUntil"
                        )
                    case .unsnooze:
                        thread.setValue(nil, forKey: "snoozedUntil")
                    default:
                        break
                    }
                    let action = try activeDuplicate(
                        accountID: accountID,
                        kind: kind,
                        targetID: payload.threadID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        in: context
                    ) ?? insertAction(
                        accountID: accountID,
                        kind: kind,
                        targetID: payload.threadID,
                        dedupeKey: dedupeKey,
                        payload: payload,
                        operationRequestID: operationRequestID,
                        executeAfter: nil,
                        in: context
                    )
                    try recomputePredictedLabels(thread: thread, in: context)
                    let removedSnoozes = context.deletedObjects.contains { $0.entity.name == "SnoozedItem" }
                    guard visibleMailboxState(of: thread) != before || removedSnoozes else {
                        context.rollback()
                        stage = MailboxIntentStage(didChangeThread: false, action: nil)
                        return
                    }
                    thread.setValue(Date(), forKey: "updatedAt")
                    try context.save()
                    stage = MailboxIntentStage(didChangeThread: true, action: try nativeUserAction(from: action))
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return stage
        }
    }

    func outbox(accountID: String) throws -> [OutboxEntry] {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
            request.fetchBatchSize = 16
            func entries(_ statuses: [ActionStatus], limit: Int) throws -> [OutboxEntry] {
                request.predicate = NSPredicate(format: "accountID == %@ AND kind == %@ AND status IN %@",
                    accountID, NativeActionKind.send.rawValue, statuses.map(\.rawValue))
                request.fetchLimit = limit
                return try context.fetch(request).compactMap { row in
                    let action = try nativeUserAction(from: row)
                    guard let email = action.payload.sendEmail else { return nil }
                    return OutboxEntry(id: action.actionID, subject: String(email.subject.prefix(200)),
                        recipient: email.to.first ?? "Undisclosed recipients", date: action.createdAt, status: action.status)
                }
            }
            return try entries([.pending, .running, .retrying, .failedPermanent], limit: 0)
                + entries([.completed], limit: 20)
        }
    }

    // Only a deliberate user decision can release an uncertain send for
    // editing. The receipt, reservation and failed row change in one save.
    func releaseUnconfirmedSend(accountID: String, actionID: String) throws -> OutgoingEmail {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                let row = try fetchAction(actionID: actionID, in: context)
                let action = try nativeUserAction(from: row)
                guard action.accountID == accountID, action.kind == .send,
                      action.status == .failedPermanent, let email = action.payload.sendEmail else {
                    throw ZenMailExplicitOperationError.resourceNotFound
                }
                let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
                request.predicate = NSPredicate(format: "accountID == %@ AND key BEGINSWITH %@",
                                                accountID, Self.sentReconciliationMetaKeyPrefix)
                for receipt in try context.fetch(request) {
                    guard let marker = decodeJSON(NativeSendService.ReconciliationMarker.self,
                                                  from: receipt.value(forKey: "value") as? String),
                          marker.actionID == actionID else { continue }
                    guard marker.status == "dispatching", marker.sentProjectionComplete != "true",
                          marker.draftID == email.draftID else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    if let draft = email.draftID, let key = receipt.value(forKey: "key") as? String,
                       let reservation = try fetchFirst(entityName: "Meta", predicate: NSPredicate(
                           format: "accountID == %@ AND key == %@ AND value == %@", accountID,
                           Self.sentDraftReservationMetaKeyPrefix + draft, key), in: context) {
                        context.delete(reservation)
                    }
                    context.delete(receipt)
                }
                row.setValue(ActionStatus.cancelled.rawValue, forKey: "status")
                try context.save()
                return email
            }
        }
    }

    func userAction(accountID: String, actionID: String) throws -> NativeUserAction? {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: NativeUserAction?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND actionID == %@",
                        accountID,
                        actionID
                    )
                    request.fetchLimit = 1
                    result = try context.fetch(request).first.map(nativeUserAction(from:))
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }

    /// Atomically removes an undoable send only while it is still pending.
    /// Once the queue claims the row (`running`), cancellation must fail so
    /// the UI never promises an undo after Gmail dispatch may have started.
    func cancelPendingSend(accountID: String, actionID: String) throws -> NativeUserAction? {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var cancelled: NativeUserAction?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "accountID == %@", accountID),
                        NSPredicate(format: "actionID == %@", actionID),
                        NSPredicate(format: "kind == %@", NativeActionKind.send.rawValue),
                        NSPredicate(format: "status == %@", ActionStatus.pending.rawValue),
                    ])
                    request.fetchLimit = 1
                    guard let action = try context.fetch(request).first else { return }
                    cancelled = try nativeUserAction(from: action)
                    context.delete(action)
                    try context.save()
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return cancelled
        }
    }

    /// Use the same per-resource ordering as claimReadyActions without
    /// materializing send payloads or claiming work before the deadline.
    func nextActionDeadline(accountID: String) throws -> Date? {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "UserAction")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["targetID", "status", "executeAfter"]
            request.predicate = NSPredicate(format: "accountID == %@ AND status IN %@", accountID, [
                ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue
            ])
            request.sortDescriptors = Self.actionOrdering
            var seen = Set<String>()
            var deadline: Date?
            for row in try context.fetch(request) {
                guard let key = row["targetID"] as? String, seen.insert(key).inserted,
                      row["status"] as? String != ActionStatus.running.rawValue else { continue }
                let date = row["executeAfter"] as? Date ?? .distantPast
                deadline = min(deadline ?? date, date)
            }
            return deadline
        }
    }

    private static var actionOrdering: [NSSortDescriptor] {
        ["sequence", "createdAt", "updatedAt", "actionID"].map { NSSortDescriptor(key: $0, ascending: true) }
    }

    func claimReadyActions(now: Date, limit: Int, accountID: String? = nil) throws -> [NativeUserAction] {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var claimed: [NativeUserAction] = []
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                    let active = NSPredicate(
                        format: "status IN %@",
                        [
                            ActionStatus.pending.rawValue,
                            ActionStatus.running.rawValue,
                            ActionStatus.retrying.rawValue,
                        ]
                    )
                    request.predicate = accountID.map {
                        NSCompoundPredicate(andPredicateWithSubpredicates: [
                            active, NSPredicate(format: "accountID == %@", $0),
                        ])
                    } ?? active
                    request.sortDescriptors = Self.actionOrdering
                    request.fetchBatchSize = max(limit * 4, 32)

                    // Only the oldest active action for one account/resource
                    // may run. If it is waiting for a retry window (or is
                    // already running), later inverse actions stay pending.
                    // This preserves remote intent across star/unstar,
                    // label/unlabel, and similar rapid offline transitions.
                    var occupiedResources = Set<String>()
                    for action in try context.fetch(request) {
                        guard claimed.count < limit else { break }
                        let resourceKey = [
                            action.value(forKey: "accountID") as? String ?? "",
                            action.value(forKey: "targetID") as? String ?? "",
                        ].joined(separator: "\u{0}")
                        guard occupiedResources.insert(resourceKey).inserted else { continue }
                        let status = ActionStatus(
                            rawValue: action.value(forKey: "status") as? String ?? ""
                        )
                        guard status == .pending || status == .retrying else { continue }
                        if let executeAfter = action.value(forKey: "executeAfter") as? Date,
                           executeAfter > now
                        {
                            continue
                        }
                        // Never mark a future send as running behind another
                        // request. Recovery treats a running send as uncertain.
                        let send = action.value(forKey: "kind") as? String == NativeActionKind.send.rawValue
                        if send && !claimed.isEmpty { break }
                        action.setValue(ActionStatus.running.rawValue, forKey: "status")
                        action.setValue(now, forKey: "updatedAt")
                        claimed.append(try nativeUserAction(from: action))
                        if send { break }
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
            return claimed
        }
    }

    func completeAction(_ action: NativeUserAction) throws {
        try updateAction(actionID: action.actionID) { savedAction in
            savedAction.setValue(ActionStatus.completed.rawValue, forKey: "status")
            savedAction.setValue(nil, forKey: "lastError")
            savedAction.setValue(nil, forKey: "executeAfter")
            guard action.kind.changesMailboxLabels else { return }
            // Reads that began at or before this epoch may predate Gmail applying the change.
            savedAction.setValue(true, forKey: "awaitingSyncEcho")
            savedAction.setValue(try advanceSyncReadClock(by: 0), forKey: "acceptedEpoch")
        }
    }

    /// - Parameter isTransportFailure: `true` only for a transport failure while online; those alone
    ///   count toward `NativeActionQueue.maxTransportAttempts`.
    func retryAction(_ action: NativeUserAction, after: Date, error: String?, isTransportFailure: Bool = false) throws {
        try updateAction(actionID: action.actionID) { savedAction in
            let nextTryCount = (savedAction.value(forKey: "tryCount") as? Int64 ?? 0) + 1
            if isTransportFailure {
                let failures = savedAction.value(forKey: "transportFailures") as? Int64 ?? 0
                savedAction.setValue(failures + 1, forKey: "transportFailures")
            }
            savedAction.setValue(ActionStatus.retrying.rawValue, forKey: "status")
            savedAction.setValue(nextTryCount, forKey: "tryCount")
            savedAction.setValue(error, forKey: "lastError")
            savedAction.setValue(after, forKey: "executeAfter")
        }
    }

    func failAction(_ action: NativeUserAction, error: String) throws {
        try updateAction(actionID: action.actionID) { savedAction in
            let nextTryCount = (savedAction.value(forKey: "tryCount") as? Int64 ?? 0) + 1
            savedAction.setValue(ActionStatus.failedPermanent.rawValue, forKey: "status")
            savedAction.setValue(nextTryCount, forKey: "tryCount")
            savedAction.setValue(error, forKey: "lastError")
            savedAction.setValue(nil, forKey: "executeAfter")
            guard action.kind.changesMailboxLabels,
                  let context = savedAction.managedObjectContext else { return }
            try rollBackLocalEffects(of: action, in: context)
        }
    }

    func upsertSnoozedItem(accountID: String, threadID: String, until: Date) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    let item = try context.fetch(request).first
                        ?? NSEntityDescription.insertNewObject(forEntityName: "SnoozedItem", into: context)
                    item.setValue(accountID, forKey: "accountID")
                    item.setValue(threadID, forKey: "threadID")
                    item.setValue(until, forKey: "snoozedUntil")
                    item.setValue(item.value(forKey: "createdAt") as? Date ?? Date(), forKey: "createdAt")
                    try setThreadSnoozedUntil(until, accountID: accountID, threadID: threadID, in: context)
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

    func removeSnoozedItem(accountID: String, threadID: String) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    for item in try context.fetch(request) {
                        context.delete(item)
                    }
                    try setThreadSnoozedUntil(nil, accountID: accountID, threadID: threadID, in: context)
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

    func upsertFollowUpReminder(_ reminder: FollowUpReminder) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        reminder.accountID,
                        reminder.threadID
                    )
                    request.fetchLimit = 1
                    let row = try context.fetch(request).first
                        ?? NSEntityDescription.insertNewObject(
                            forEntityName: "FollowUpReminder",
                            into: context
                        )
                    row.setValue(reminder.accountID, forKey: "accountID")
                    row.setValue(reminder.threadID, forKey: "threadID")
                    row.setValue(reminder.createdAt, forKey: "createdAt")
                    row.setValue(reminder.dueAt, forKey: "dueAt")
                    row.setValue(reminder.senderIdentity.lowercased(), forKey: "senderIdentity")
                    let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    threadRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        reminder.accountID,
                        reminder.threadID
                    )
                    threadRequest.fetchLimit = 1
                    if let thread = try context.fetch(threadRequest).first {
                        thread.setValue(reminder.dueAt, forKey: "followUpDueAt")
                        thread.setValue(false, forKey: "followUp")
                    }
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    func followUpReminder(accountID: String, threadID: String) throws -> FollowUpReminder? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.fetchLimit = 1
            return try context.fetch(request).first.flatMap(followUpReminder(from:))
        }
    }

    func dueFollowUpReminders(accountID: String, now: Date, limit: Int) throws -> [FollowUpReminder] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND dueAt <= %@",
                accountID,
                now as NSDate
            )
            request.sortDescriptors = [NSSortDescriptor(key: "dueAt", ascending: true)]
            request.fetchLimit = max(1, min(limit, 100))
            return try context.fetch(request).compactMap(followUpReminder(from:))
        }
    }

    func removeFollowUpReminder(
        accountID: String,
        threadID: String,
        clearResurfacedFlag: Bool = true
    ) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "FollowUpReminder")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    for row in try context.fetch(request) { context.delete(row) }
                    if clearResurfacedFlag {
                        let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                        threadRequest.predicate = NSPredicate(
                            format: "accountID == %@ AND threadID == %@",
                            accountID,
                            threadID
                        )
                        threadRequest.fetchLimit = 1
                        try context.fetch(threadRequest).first?.setValue(false, forKey: "followUp")
                    }
                    let dueThreadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    dueThreadRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    dueThreadRequest.fetchLimit = 1
                    try context.fetch(dueThreadRequest).first?.setValue(nil, forKey: "followUpDueAt")
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    /// Resurfaces a due follow-up and stages its unsnooze intent in the same transaction.
    func prepareFollowUpResurface(
        _ reminder: FollowUpReminder,
        messageIDs: [String],
        requestID: UUID
    ) throws -> FollowUpResurfaceRollback? {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var rollback: FollowUpResurfaceRollback?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        reminder.accountID,
                        reminder.threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else { return }
                    try adoptVisibleLabelsAsConfirmedIfUnknown(thread: thread, in: context)
                    let payload = NativeUserActionPayload(threadID: reminder.threadID, messageIDs: messageIDs, until: nil)
                    let intent = try activeDuplicate(
                        accountID: reminder.accountID,
                        kind: .unsnooze,
                        targetID: reminder.threadID,
                        dedupeKey: "unsnooze:\(reminder.threadID)",
                        payload: payload,
                        in: context
                    ) ?? insertAction(
                        accountID: reminder.accountID,
                        kind: .unsnooze,
                        targetID: reminder.threadID,
                        dedupeKey: "unsnooze:\(reminder.threadID)",
                        payload: payload,
                        operationRequestID: requestID,
                        executeAfter: nil,
                        in: context
                    )
                    rollback = FollowUpResurfaceRollback(
                        accountID: reminder.accountID,
                        threadID: reminder.threadID,
                        stagedActionID: intent.isInserted ? intent.value(forKey: "actionID") as? String : nil,
                        snoozedUntil: thread.value(forKey: "snoozedUntil") as? Date,
                        wasFollowUp: thread.value(forKey: "followUp") as? Bool ?? false,
                        scheduledDueAt: thread.value(forKey: "followUpDueAt") as? Date
                    )
                    try recomputePredictedLabels(thread: thread, in: context)
                    thread.setValue(nil, forKey: "snoozedUntil")
                    thread.setValue(true, forKey: "followUp")
                    thread.setValue(nil, forKey: "followUpDueAt")
                    thread.setValue(Date(), forKey: "updatedAt")
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return rollback
        }
    }

    func rollbackFollowUpResurface(_ rollback: FollowUpResurfaceRollback) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        rollback.accountID,
                        rollback.threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else { return }
                    if let stagedActionID = rollback.stagedActionID,
                       let staged = try? fetchAction(actionID: stagedActionID, in: context),
                       staged.value(forKey: "status") as? String == ActionStatus.pending.rawValue {
                        context.delete(staged)
                    }
                    try recomputePredictedLabels(thread: thread, in: context)
                    thread.setValue(rollback.snoozedUntil, forKey: "snoozedUntil")
                    thread.setValue(rollback.wasFollowUp, forKey: "followUp")
                    thread.setValue(rollback.scheduledDueAt, forKey: "followUpDueAt")
                    thread.setValue(Date(), forKey: "updatedAt")
                    if context.hasChanges { try context.save() }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
        }
    }

    private func followUpReminder(from row: NSManagedObject) -> FollowUpReminder? {
        guard let accountID = row.value(forKey: "accountID") as? String,
              let threadID = row.value(forKey: "threadID") as? String,
              let createdAt = row.value(forKey: "createdAt") as? Date,
              let dueAt = row.value(forKey: "dueAt") as? Date,
              let senderIdentity = row.value(forKey: "senderIdentity") as? String
        else { return nil }
        return FollowUpReminder(
            accountID: accountID,
            threadID: threadID,
            createdAt: createdAt,
            dueAt: dueAt,
            senderIdentity: senderIdentity
        )
    }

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
        if try activeActionCount(accountID: accountID) > 0 { return true }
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
                    let accountRequest = NSFetchRequest<NSManagedObject>(entityName: "Account")
                    accountRequest.sortDescriptors = [
                        NSSortDescriptor(key: "position", ascending: true),
                        NSSortDescriptor(key: "accountID", ascending: true),
                    ]
                    let accounts = try context.fetch(accountRequest)
                    guard let removedIndex = accounts.firstIndex(where: {
                        ($0.value(forKey: "accountID") as? String) == id
                    }) else {
                        resultingActiveAccountID = accounts.first(where: {
                            ($0.value(forKey: "isActive") as? Bool) == true
                        })?.value(forKey: "accountID") as? String
                        return
                    }

                    let removedAccount = accounts[removedIndex]
                    let remainingAccounts = accounts.enumerated().compactMap { index, account in
                        index == removedIndex ? nil : account
                    }
                    let removedWasActive = (removedAccount.value(forKey: "isActive") as? Bool) == true

                    if remainingAccounts.isEmpty {
                        resultingActiveAccountID = nil
                    } else if removedWasActive {
                        let successor = accounts.dropFirst(removedIndex + 1).first ?? remainingAccounts[0]
                        resultingActiveAccountID = successor.value(forKey: "accountID") as? String
                    } else {
                        resultingActiveAccountID = remainingAccounts.first(where: {
                            ($0.value(forKey: "isActive") as? Bool) == true
                        })?.value(forKey: "accountID") as? String
                            ?? remainingAccounts[0].value(forKey: "accountID") as? String
                    }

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
                            storeCommittedDeletedObjectIDs.append(contentsOf: objectIDs)
                        } else {
                            let fetchRequest = NSFetchRequest<NSManagedObject>(entityName: entityName)
                            fetchRequest.predicate = predicate
                            for object in try context.fetch(fetchRequest) {
                                contextPendingDeletedObjectIDs.append(object.objectID)
                                context.delete(object)
                            }
                        }
                    }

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

        if let capturedError {
            throw capturedError
        }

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

    static let pendingNoticePrefix = "pending_inbox_notice:"

    func markAccountSynced(accountID: String, historyID: String?, needsFullSync: Bool,
                           incoming: [String: Int] = [:]) throws {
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

    private func advanceSyncReadClock(by step: Int64) throws -> Int64 {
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

    /// Atomically records the pre-dispatch reconciliation intent and, when a
    /// local draft exists, reserves that account-scoped draft for this send.
    ///
    /// The reservation and intent share one Core Data context/save on the
    /// account mutation lane. That closes the read-before-write race where two
    /// callers could both observe no pending send and dispatch the same draft.
    /// Legacy intents created before reservations existed are checked inside
    /// the same critical section and continue to block their draft.
    func reserveSendDispatch(
        accountID: String,
        draftID: String?,
        intentKey: String,
        intentValue: String
    ) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    if try fetchFirst(
                        entityName: "Meta",
                        predicate: NSPredicate(
                            format: "accountID == %@ AND key == %@",
                            accountID,
                            intentKey
                        ),
                        in: context
                    ) != nil {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }

                    if let draftID {
                        let reservationKey = Self.sentDraftReservationMetaKeyPrefix + draftID
                        let existingReservation = try fetchFirst(
                            entityName: "Meta",
                            predicate: NSPredicate(
                                format: "accountID == %@ AND key == %@",
                                accountID,
                                reservationKey
                            ),
                            in: context
                        )
                        let hasUnresolvedIntent = try hasUnresolvedSendIntent(
                            accountID: accountID,
                            draftID: draftID,
                            in: context
                        )
                        if existingReservation != nil || hasUnresolvedIntent {
                            throw ZenMailExplicitOperationError.reconciliationRequired
                        }

                        let reservation = try fetchOrInsertMeta(
                            accountID: accountID,
                            key: reservationKey,
                            in: context
                        )
                        reservation.setValue(accountID, forKey: "accountID")
                        reservation.setValue(reservationKey, forKey: "key")
                        // The value links the reservation to its intent without
                        // persisting message content, recipients, or subject.
                        reservation.setValue(intentKey, forKey: "value")
                    }

                    let intent = try fetchOrInsertMeta(
                        accountID: accountID,
                        key: intentKey,
                        in: context
                    )
                    intent.setValue(accountID, forKey: "accountID")
                    intent.setValue(intentKey, forKey: "key")
                    intent.setValue(intentValue, forKey: "value")
                    try context.save()
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    // Serialize confirmation with manual Outbox recovery. Never recreate a
    // receipt after the user has released it, even if a lookup was in flight.
    func checkpointSend(accountID: String, key: String, value: String) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            try context.performAndWait {
                guard let marker = decodeJSON(NativeSendService.ReconciliationMarker.self, from: value),
                      let receipt = try fetchFirst(entityName: "Meta", predicate: NSPredicate(
                        format: "accountID == %@ AND key == %@", accountID, key), in: context)
                else { throw ZenMailExplicitOperationError.reconciliationRequired }
                if let id = marker.actionID, marker.status == "confirmed" || marker.sentProjectionComplete == "true",
                   let row = try fetchFirst(entityName: "UserAction", predicate: NSPredicate(
                       format: "accountID == %@ AND actionID == %@ AND kind == %@ AND status IN %@",
                       accountID, id, NativeActionKind.send.rawValue,
                       [ActionStatus.running.rawValue, ActionStatus.failedPermanent.rawValue]), in: context) {
                    row.setValue(ActionStatus.completed.rawValue, forKey: "status")
                    row.setValue(nil, forKey: "executeAfter")
                    row.setValue(nil, forKey: "lastError")
                    row.setValue(Date(), forKey: "updatedAt")
                }
                receipt.setIfChanged(value, forKey: "value")
                if context.hasChanges { try context.save() }
            }
        }
    }

    /// Clears a send intent and its matching draft reservation in one save.
    /// A mismatched or orphaned reservation is retained and surfaced for
    /// reconciliation rather than risking a second dispatch.
    func clearSendDispatch(
        accountID: String,
        draftID: String?,
        intentKey: String
    ) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let intent = try fetchFirst(
                        entityName: "Meta",
                        predicate: NSPredicate(
                            format: "accountID == %@ AND key == %@",
                            accountID,
                            intentKey
                        ),
                        in: context
                    )
                    var reservation: NSManagedObject?
                    if let draftID {
                        let reservationKey = Self.sentDraftReservationMetaKeyPrefix + draftID
                        reservation = try fetchFirst(
                            entityName: "Meta",
                            predicate: NSPredicate(
                                format: "accountID == %@ AND key == %@",
                                accountID,
                                reservationKey
                            ),
                            in: context
                        )
                        if let reservation {
                            guard intent != nil,
                                  reservation.value(forKey: "value") as? String == intentKey
                            else {
                                throw ZenMailExplicitOperationError.reconciliationRequired
                            }
                        }
                    }

                    if let intent { context.delete(intent) }
                    if let reservation { context.delete(reservation) }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func domainAvatar(domain: String) throws -> DomainAvatarCacheEntry {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "DomainAvatar")
            request.predicate = NSPredicate(format: "domain == %@", domain)
            request.fetchLimit = 1
            guard let saved = try context.fetch(request).first else {
                return .missing
            }
            guard let data = saved.value(forKey: "imageData") as? Data else {
                return .fallback
            }
            return .image(data)
        }
    }

    func upsertDomainAvatar(domain: String, imageData: Data?, fetchedAt: Date = Date()) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let saved = try fetchOrInsertDomainAvatar(domain: domain, in: context)
                    saved.setValue(domain, forKey: "domain")
                    saved.setValue(imageData, forKey: "imageData")
                    saved.setValue(fetchedAt, forKey: "fetchedAt")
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

    func deleteMetaValue(accountID: String, key: String, matching version: String? = nil) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
                    request.predicate = NSPredicate(format: "accountID == %@ AND key == %@", accountID, key)
                    for value in try context.fetch(request) {
                        if let version, value.value(forKey: "value") as? String != version { continue }
                        context.delete(value)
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

    func identities(accountID: String) throws -> [SendAsIdentity] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Identity")
            request.predicate = NSPredicate(format: "accountID == %@", accountID)
            request.sortDescriptors = [
                NSSortDescriptor(key: "isPrimary", ascending: false),
                NSSortDescriptor(key: "email", ascending: true),
            ]
            return try context.fetch(request).compactMap { identity in
                guard let email = identity.value(forKey: "email") as? String else {
                    return nil
                }
                return SendAsIdentity(
                    email: email,
                    displayName: identity.value(forKey: "displayName") as? String,
                    signatureHTML: (identity.value(forKey: "signatureHTML") as? String) ?? "",
                    isPrimary: identity.value(forKey: "isPrimary") as? Bool ?? false
                )
            }
        }
    }

    func setIdentitySignature(accountID: String, email: String, signatureHTML: String) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let identity = try fetchOrInsertIdentity(accountID: accountID, email: email, in: context)
                    identity.setValue(accountID, forKey: "accountID")
                    identity.setValue(email, forKey: "email")
                    identity.setValue(signatureHTML, forKey: "signatureHTML")
                    identity.setValue(identity.value(forKey: "isPrimary") as? Bool ?? false, forKey: "isPrimary")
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

    func upsertIdentity(accountID: String, identity: SendAsIdentity) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let saved = try fetchOrInsertIdentity(accountID: accountID, email: identity.email, in: context)
                    saved.setValue(accountID, forKey: "accountID")
                    saved.setValue(identity.email, forKey: "email")
                    saved.setValue(identity.displayName, forKey: "displayName")
                    saved.setValue(identity.signatureHTML, forKey: "signatureHTML")
                    saved.setValue(identity.isPrimary, forKey: "isPrimary")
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

    func replaceIdentities(accountID: String, identities: [SendAsIdentity]) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let emails = Set(identities.map(\.email))
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Identity")
                    request.predicate = NSPredicate(format: "accountID == %@", accountID)
                    for saved in try context.fetch(request) {
                        guard let email = saved.value(forKey: "email") as? String, emails.contains(email) else {
                            context.delete(saved)
                            continue
                        }
                    }
                    for identity in identities {
                        let saved = try fetchOrInsertIdentity(accountID: accountID, email: identity.email, in: context)
                        saved.setValue(accountID, forKey: "accountID")
                        saved.setValue(identity.email, forKey: "email")
                        saved.setValue(identity.displayName, forKey: "displayName")
                        saved.setValue(identity.signatureHTML, forKey: "signatureHTML")
                        saved.setValue(identity.isPrimary, forKey: "isPrimary")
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

    func contacts(accountID: String, query: String, limit: Int) throws -> [Contact] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedQuery.count >= 2, limit > 0 else { return [] }

        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "ContactIndex")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "normalizedEmail CONTAINS %@", normalizedQuery),
                    NSPredicate(format: "normalizedName CONTAINS %@", normalizedQuery),
                ]),
            ])
            request.sortDescriptors = [
                NSSortDescriptor(key: "normalizedName", ascending: true),
                NSSortDescriptor(key: "normalizedEmail", ascending: true),
            ]
            request.fetchLimit = limit
            return try context.fetch(request).compactMap { row in
                guard let email = row.value(forKey: "email") as? String else { return nil }
                return Contact(
                    email: email,
                    name: row.value(forKey: "displayName") as? String
                )
            }
        }
    }

    func upsertSyncedThread(_ snapshot: MailSyncThreadSnapshot) throws {
        try upsertSyncedThreads([snapshot])
    }

    /// Commits one bounded Gmail page in a single Core Data transaction.
    /// Metadata paging can otherwise turn fifty network results into fifty
    /// SQLite saves and checkpoints, which is expensive on both CPU and power.
    func upsertSyncedThreads(_ snapshots: [MailSyncThreadSnapshot]) throws {
        guard !snapshots.isEmpty else { return }
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    try upsertContacts(from: snapshots, in: context)
                    for (accountID, accountSnapshots) in Dictionary(grouping: snapshots, by: \.accountID) {
                        var rows = try SyncedPageRows(accountID: accountID, snapshots: accountSnapshots, in: context)
                        for snapshot in accountSnapshots {
                            try upsertSyncedThread(snapshot, rows: &rows, in: context)
                        }
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    /// Writes one snapshot using rows prefetched for its page. Every field is set only when it
    /// differs, so an idle pass that re-reads unchanged mail writes nothing and posts no change.
    private func upsertSyncedThread(
        _ snapshot: MailSyncThreadSnapshot,
        rows: inout SyncedPageRows,
        in context: NSManagedObjectContext
    ) throws {
        let existing = rows.threads[snapshot.threadID]
        // Reads complete out of order. Gmail's thread history ID only grows, so a snapshot older
        // than the stored one would overwrite newer confirmed state: drop it whole.
        if let existing,
           let incoming = snapshot.historyID.flatMap(UInt64.init),
           let stored = (existing.value(forKey: "historyID") as? String).flatMap(UInt64.init),
           incoming < stored {
            return
        }
        let thread = existing
            ?? NSEntityDescription.insertNewObject(forEntityName: "Thread", into: context)
        rows.threads[snapshot.threadID] = thread
        thread.setIfChanged(snapshot.accountID, forKey: "accountID")
        thread.setIfChanged(snapshot.threadID, forKey: "threadID")
        thread.setIfChanged(snapshot.subject, forKey: "subject")
        thread.setIfChanged(snapshot.snippet, forKey: "snippet")
        thread.setIfChanged(encodeJSON(snapshot.labels), forKey: "confirmedLabels")
        // Fresh Gmail data resolves any legacy mailbox-index ambiguity for this row.
        thread.setIfChanged(Int64(1), forKey: "mailboxIndexVersion")
        thread.setIfChanged(snapshot.lastMessageAt, forKey: "lastMessageAt")
        thread.setIfChanged(snapshot.historyID, forKey: "historyID")

        let snapshotIDs = Set(snapshot.messages.map(\.gmailMessageID))
        let staleMessages = rows.messages.values.filter {
            $0.value(forKey: "threadID") as? String == snapshot.threadID
                && !snapshotIDs.contains($0.value(forKey: "gmailMessageID") as? String ?? "")
        }
        for message in staleMessages {
            let staleID = message.value(forKey: "gmailMessageID") as? String ?? ""
            try deleteMessageArtifacts(accountID: snapshot.accountID, gmailMessageID: staleID, in: context)
            context.delete(message)
            rows.messages[staleID] = nil
        }
        var messagesChanged = !staleMessages.isEmpty

        var projectionMessages: [NSManagedObject] = []
        for messageSnapshot in snapshot.messages {
            let messageID = messageSnapshot.gmailMessageID
            let savedMessage = rows.messages[messageID]
                ?? NSEntityDescription.insertNewObject(forEntityName: "Message", into: context)
            rows.messages[messageID] = savedMessage
            let fields: [(Any?, String)] = [
                (snapshot.accountID, "accountID"),
                (messageID, "gmailMessageID"),
                (messageSnapshot.threadID, "threadID"),
                (messageSnapshot.rfcMessageID, "rfcMessageID"),
                (messageSnapshot.inReplyTo, "inReplyTo"),
                (encodeJSON(messageSnapshot.references), "references"),
                (messageSnapshot.senderName, "senderName"),
                (messageSnapshot.senderEmail, "senderEmail"),
                (encodeRecipients(messageSnapshot.recipients), "recipients"),
                (encodeJSON(messageSnapshot.calendarInvite), "calendarInvite"),
                (messageSnapshot.date, "date"),
                (encodeJSON(messageSnapshot.labels), "labels"),
                (messageSnapshot.bodyPreview, "bodyPreview"),
            ]
            for (value, key) in fields where savedMessage.setIfChanged(value, forKey: key) {
                messagesChanged = true
            }
            projectionMessages.append(savedMessage)

            // A metadata page deliberately has no body. Never replace an
            // already-hydrated message or its attachment rows with empties.
            guard messageSnapshot.contentHydrated else { continue }
            let content = rows.contents[messageID]
                ?? NSEntityDescription.insertNewObject(forEntityName: "MessageContent", into: context)
            rows.contents[messageID] = content
            content.setIfChanged(snapshot.accountID, forKey: "accountID")
            content.setIfChanged(messageID, forKey: "gmailMessageID")
            content.setIfChanged(messageSnapshot.bodyHTML, forKey: "bodyHTML")
            content.setIfChanged(messageSnapshot.bodyText, forKey: "bodyText")
            content.setIfChanged(messageSnapshot.sanitizedHTML, forKey: "sanitizedHTML")
            content.setIfChanged(MailHTMLSanitizer.sourceRevision, forKey: "sourceRevision")

            let wanted = snapshot.attachments.filter { $0.gmailMessageID == messageID }
            let stored = rows.attachments[messageID] ?? []
            guard Set(stored.map(Self.attachmentFingerprint)) != Set(wanted.map(Self.attachmentFingerprint))
                || stored.count != wanted.count
            else { continue }
            stored.forEach(context.delete)
            rows.attachments[messageID] = wanted.map { attachmentSnapshot in
                let attachment = NSEntityDescription.insertNewObject(forEntityName: "Attachment", into: context)
                attachment.setValue(snapshot.accountID, forKey: "accountID")
                attachment.setValue(attachmentSnapshot.gmailMessageID, forKey: "gmailMessageID")
                attachment.setValue(attachmentSnapshot.attachmentID, forKey: "attachmentID")
                attachment.setValue(attachmentSnapshot.filename, forKey: "filename")
                attachment.setValue(attachmentSnapshot.mimeType, forKey: "mimeType")
                attachment.setValue(attachmentSnapshot.sizeBytes, forKey: "sizeBytes")
                attachment.setValue(attachmentSnapshot.contentID, forKey: "contentID")
                attachment.setValue(attachmentSnapshot.inline, forKey: "inline")
                return attachment
            }
        }

        let hydratedAttachmentNames = snapshot.messages.allSatisfy(\.contentHydrated)
            ? snapshot.attachments.map(\.filename)
            : decodeJSON([String].self, from: thread.value(forKey: "attachmentNames") as? String) ?? []
        materializeThreadProjection(
            thread,
            messages: projectionMessages,
            attachmentNames: hydratedAttachmentNames
        )
        if let fetchEpoch = snapshot.fetchEpoch {
            try retireEchoedIntents(
                accountID: snapshot.accountID,
                threadID: snapshot.threadID,
                readEpoch: fetchEpoch,
                in: context
            )
        }
        // Sync never writes the visible labels directly: they are Gmail's confirmed labels with
        // every unconfirmed intent replayed on top.
        try recomputePredictedLabels(thread: thread, in: context)
        if thread.hasChanges || messagesChanged {
            thread.setValue(Date(), forKey: "updatedAt")
        }
    }

    /// Identity of an attachment row for deciding whether a re-read changed it.
    private static func attachmentFingerprint(_ attachment: NSManagedObject) -> String {
        [
            attachment.value(forKey: "attachmentID") as? String ?? "",
            attachment.value(forKey: "filename") as? String ?? "",
            attachment.value(forKey: "mimeType") as? String ?? "",
            String(attachment.value(forKey: "sizeBytes") as? Int64 ?? 0),
            attachment.value(forKey: "contentID") as? String ?? "",
            String(attachment.value(forKey: "inline") as? Bool ?? false),
        ].joined(separator: "\u{0}")
    }

    private static func attachmentFingerprint(_ attachment: MailSyncAttachmentSnapshot) -> String {
        [
            attachment.attachmentID,
            attachment.filename,
            attachment.mimeType,
            String(attachment.sizeBytes),
            attachment.contentID ?? "",
            String(attachment.inline),
        ].joined(separator: "\u{0}")
    }

    /// Applies Gmail history label changes to cached messages without refetching their threads.
    /// A record at or below a thread's stored history ID is already contained in it and skipped.
    /// Threads whose thread or message is not cached are returned for the caller to fetch.
    ///
    /// - Parameter fetchEpoch: The `beginSyncRead` epoch taken before the history page was read;
    ///   intents Gmail accepted before it retire, exactly as for a fetched snapshot.
    func applyHistoryLabelDeltas(
        accountID: String,
        _ deltas: [MailHistoryLabelDelta],
        fetchEpoch: Int64
    ) throws -> MailHistoryApplication {
        guard !deltas.isEmpty else {
            return MailHistoryApplication(changedThreadIDs: [], threadsNeedingFetch: [])
        }
        return try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result = MailHistoryApplication(changedThreadIDs: [], threadsNeedingFetch: [])
            context.performAndWait {
                do {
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
                    let needsFetch = Set(deltas.filter { delta in
                        threads[delta.threadID] == nil
                            || decodeJSON([String].self, from: messages[delta.messageID]?.value(forKey: "labels") as? String) == nil
                    }.map(\.threadID))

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
                    result = MailHistoryApplication(
                        changedThreadIDs: Set(newestApplied.keys),
                        threadsNeedingFetch: needsFetch
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }

    /// Removes a thread Gmail no longer has (a permanent 404) with its messages and their content.
    func deleteThread(accountID: String, threadID: String) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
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
                    if context.hasChanges { try context.save() }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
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
            var capturedError: Error?
            context.performAndWait {
                do {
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

                    let message = try fetchOrInsertMessage(
                        accountID: accountID,
                        gmailMessageID: result.gmailMessageID,
                        entityName: "Message",
                        in: context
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
                            accountID: accountID,
                            senderName: nil,
                            senderEmail: result.senderEmail,
                            recipients: recipients,
                            date: result.date
                        ),
                        in: context
                    )

                    let content = try fetchOrInsertMessage(
                        accountID: accountID,
                        gmailMessageID: result.gmailMessageID,
                        entityName: "MessageContent",
                        in: context
                    )
                    content.setValue(accountID, forKey: "accountID")
                    content.setValue(result.gmailMessageID, forKey: "gmailMessageID")
                    content.setValue(result.bodyHTML, forKey: "bodyHTML")
                    content.setValue(preview.isEmpty ? nil : preview, forKey: "bodyText")
                    content.setValue(sanitizedHTML, forKey: "sanitizedHTML")
                    content.setValue(MailHTMLSanitizer.sourceRevision, forKey: "sourceRevision")

                    try recomputeThreadProjection(
                        thread,
                        accountID: accountID,
                        threadID: result.threadID,
                        in: context
                    )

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

    func upsertDraft(
        accountID: String,
        request: DraftSaveRequest,
        syncState: DraftSyncState
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    let draft = try fetchOrInsertDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        in: context
                    )
                    // Once a delete has been durably prepared, an ambient autosave must
                    // not resurrect or rewrite the draft while the remote delete is in
                    // flight. Keeping this check inside the mutation transaction closes
                    // the read-then-write race in callers.
                    if draft.value(forKey: "syncState") as? String == "deletePending"
                        || (draft.value(forKey: "tombstoned") as? Bool) == true
                    {
                        saved = try draftRecord(from: draft)
                        return
                    }
                    let createdAt = draft.isInserted
                        ? Date()
                        : draft.value(forKey: "createdAt") as? Date ?? Date()
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    let updatedAt = Date()
                    draft.setValue(request.draftID, forKey: "draftID")
                    draft.setValue(accountID, forKey: "accountID")
                    draft.setValue(request.mode.rawValue, forKey: "mode")
                    draft.setValue(request.threadID, forKey: "threadID")
                    draft.setValue(request.replyToRFCMessageID, forKey: "replyToRFCMessageID")
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    draft.setValue(encodeJSON(request.to), forKey: "toList")
                    draft.setValue(encodeJSON(request.cc), forKey: "ccList")
                    draft.setValue(encodeJSON(request.bcc), forKey: "bccList")
                    draft.setValue(request.subject, forKey: "subject")
                    draft.setValue(request.bodyHTML, forKey: "bodyHTML")
                    draft.setValue(encodeJSON(request.attachments), forKey: "attachmentsJSON")
                    draft.setValue(syncState.rawValue, forKey: "syncState")
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(createdAt, forKey: "createdAt")
                    draft.setValue(updatedAt, forKey: "updatedAt")
                    if context.hasChanges {
                        try context.save()
                    }
                    saved = try draftRecord(from: draft)
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            return saved!
        }
    }

    /// Persists the editor's complete current snapshot without weakening a
    /// terminal or reconciliation-required state already owned by another
    /// operation. The state check and content write share the draft mutation
    /// queue so callers never need a read-then-write guard.
    func stageDraftSnapshot(
        accountID: String,
        request: DraftSaveRequest,
        now: Date = Date()
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    let draft = try fetchOrInsertDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        in: context
                    )
                    let state = draft.value(forKey: "syncState") as? String
                    if (draft.value(forKey: "tombstoned") as? Bool) == true
                        || state == "deletePending"
                    {
                        saved = try draftRecord(from: draft)
                        return
                    }

                    let createdAt = draft.isInserted
                        ? now
                        : draft.value(forKey: "createdAt") as? Date ?? now
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    applyDraftRequest(request, accountID: accountID, to: draft)
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    draft.setValue(
                        state == "creating" || state == "createUncertain" ? state : "dirty",
                        forKey: "syncState"
                    )
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(createdAt, forKey: "createdAt")
                    draft.setValue(now, forKey: "updatedAt")
                    if context.hasChanges {
                        try context.save()
                    }
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func prepareDraftCreate(
        accountID: String,
        request: DraftSaveRequest,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRecord {
        try prepareDraftCreateReservation(
            accountID: accountID,
            request: request,
            requestID: requestID,
            now: now
        ).draft
    }

    func prepareDraftCreateReservation(
        accountID: String,
        request: DraftSaveRequest,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRemoteCreateReservation {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var reservation: DraftRemoteCreateReservation?
            context.performAndWait {
                do {
                    let existing = try fetchDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        includeTombstoned: true,
                        in: context
                    )
                    var requiresDuplicateCleanup = false
                    if let existing {
                        let state = existing.value(forKey: "syncState") as? String
                        if ["creating", "createUncertain", "deletePending"].contains(state) {
                            throw ZenMailExplicitOperationError.reconciliationRequired
                        }
                        let isClearedTombstone = (existing.value(forKey: "tombstoned") as? Bool) == true
                            && existing.value(forKey: "gmailDraftID") == nil
                        let isRetryableCreate = state == "dirty"
                            && (existing.value(forKey: "requiresRemoteCreate") as? Bool) == true
                            && existing.value(forKey: "gmailDraftID") == nil
                            && (existing.value(forKey: "tombstoned") as? Bool) != true
                            && {
                                let owner = existing.value(
                                    forKey: "pendingOperationRequestID"
                                ) as? String
                                return owner == nil || owner == Self.definiteCreateRetryOwner
                            }()
                        guard isClearedTombstone || isRetryableCreate else {
                            throw ZenMailExplicitOperationError.alreadyExists
                        }
                        requiresDuplicateCleanup = isRetryableCreate
                            && existing.value(forKey: "pendingOperationRequestID") as? String
                                != Self.definiteCreateRetryOwner
                    }
                    let draft = existing ?? NSEntityDescription.insertNewObject(
                        forEntityName: "Draft",
                        into: context
                    )
                    applyDraftRequest(request, accountID: accountID, to: draft)
                    draft.setValue("creating", forKey: "syncState")
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(nil, forKey: "gmailDraftID")
                    // Clear before dispatch: any failure after the HTTP call is
                    // uncertain and must never be routed into another create.
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
                    draft.setValue(nil, forKey: "preDeleteSyncState")
                    draft.setValue(draft.value(forKey: "createdAt") as? Date ?? now, forKey: "createdAt")
                    draft.setValue(now, forKey: "updatedAt")
                    try context.save()
                    reservation = DraftRemoteCreateReservation(
                        draft: try draftRecord(from: draft),
                        requiresDuplicateCleanup: requiresDuplicateCleanup
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return reservation!
        }
    }

    /// Claims an already-durable local draft immediately before its Gmail
    /// create dispatch. The owner and conservative create state are committed
    /// in the same serialized write, so every later observer either sees an
    /// ordinary dirty row or a fully owned create attempt.
    func reserveDraftRemoteCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRemoteCreateReservation {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var reservation: DraftRemoteCreateReservation?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) != true,
                       draft.value(forKey: "syncState") as? String == "dirty",
                       draft.value(forKey: "gmailDraftID") == nil
                    else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    let requiresDuplicateCleanup =
                        (draft.value(forKey: "requiresRemoteCreate") as? Bool) == true
                        && draft.value(forKey: "pendingOperationRequestID") as? String
                            != Self.definiteCreateRetryOwner
                    draft.setValue("creating", forKey: "syncState")
                    draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(now, forKey: "updatedAt")
                    try context.save()
                    reservation = DraftRemoteCreateReservation(
                        draft: try draftRecord(from: draft),
                        requiresDuplicateCleanup: requiresDuplicateCleanup
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return reservation!
        }
    }

    /// Records a complete exact-Message-ID no-match pass. A fresh uncertain
    /// create always consumes one pass and starts the grace interval. Only a
    /// later complete pass at or beyond `graceInterval` enables a new create.
    func recordDraftCreateNoMatch(
        accountID: String,
        draftID: String,
        now: Date,
        graceInterval: TimeInterval
    ) throws -> DraftCreateNoMatchResult {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: DraftCreateNoMatchResult?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) != true,
                       draft.value(forKey: "syncState") as? String == "createUncertain",
                       draft.value(forKey: "gmailDraftID") == nil
                    else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    let owner = draft.value(forKey: "pendingOperationRequestID") as? String
                    let updatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    if owner == Self.draftCreateNoMatchOwner,
                       now.timeIntervalSince(updatedAt) >= max(0, graceInterval) {
                        draft.setValue("dirty", forKey: "syncState")
                        draft.setValue(true, forKey: "requiresRemoteCreate")
                        draft.setValue(nil, forKey: "pendingOperationRequestID")
                        draft.setValue(max(updatedAt, now), forKey: "updatedAt")
                        try context.save()
                        result = .createEligible(try draftRecord(from: draft))
                    } else {
                        if owner != Self.draftCreateNoMatchOwner {
                            let graceStartedAt = max(updatedAt, now)
                            draft.setValue(
                                Self.draftCreateNoMatchOwner,
                                forKey: "pendingOperationRequestID"
                            )
                            draft.setValue(graceStartedAt, forKey: "updatedAt")
                            try context.save()
                        }
                        result = .waiting(try draftRecord(from: draft))
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result!
        }
    }

    /// Requires two complete no-match passes, separated by the same grace
    /// interval as uncertain-create reconciliation, before a terminal row
    /// may conclude that no response-lost Gmail draft remains.
    func recordTerminalDraftNoMatch(
        accountID: String,
        draftID: String,
        now: Date,
        graceInterval: TimeInterval
    ) throws -> DraftTerminalNoMatchResult {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: DraftTerminalNoMatchResult?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) == true,
                       draft.value(forKey: "gmailDraftID") == nil
                    else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    let state = draft.value(forKey: "syncState") as? String
                    let preDeleteState = draft.value(forKey: "preDeleteSyncState") as? String
                    guard [state, preDeleteState].compactMap({ $0 }).contains(where: {
                        $0 == "creating" || $0 == "createUncertain"
                    }) else {
                        result = .cleanupEligible
                        return
                    }
                    let startedGrace = (draft.value(forKey: "requiresRemoteCreate") as? Bool)
                        == true
                    let updatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    if startedGrace,
                       now.timeIntervalSince(updatedAt) >= max(0, graceInterval) {
                        result = .cleanupEligible
                        return
                    }
                    if startedGrace {
                        result = .waiting
                        return
                    }
                    draft.setValue(true, forKey: "requiresRemoteCreate")
                    draft.setValue(max(updatedAt, now), forKey: "updatedAt")
                    try context.save()
                    result = .waiting
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result!
        }
    }

    func markInterruptedDraftCreateUncertain(
        accountID: String,
        draftID: String,
        now: Date = Date()
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        throw ZenMailExplicitOperationError.resourceNotFound
                    }
                    if draft.value(forKey: "syncState") as? String == "creating" {
                        draft.setValue("createUncertain", forKey: "syncState")
                        draft.setValue(now, forKey: "updatedAt")
                        try context.save()
                    }
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func completeDraftCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        gmailDraftID: String,
        threadID: String? = nil,
        now: Date = Date()
    ) throws -> DraftRecord {
        try transitionDraftCreate(
            accountID: accountID,
            draftID: draftID,
            requestID: requestID,
            gmailDraftID: gmailDraftID,
            threadID: threadID,
            syncState: .synced,
            now: now
        )
    }

    /// Associates a create response while retaining a durable reconciliation
    /// obligation. This is used only after a create that followed an earlier
    /// unknown outcome: the row may become synchronized only after a complete
    /// stable-Message-ID lookup and every duplicate deletion succeeds.
    func recordDraftCreateCleanupObligation(
        accountID: String,
        draftID: String,
        requestID: UUID,
        gmailDraftID: String,
        threadID: String?,
        now: Date = Date()
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), draft.value(forKey: "syncState") as? String == "creating",
                       draft.value(forKey: "pendingOperationRequestID") as? String
                        == requestID.uuidString
                    else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    let durableUpdatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue("createUncertain", forKey: "syncState")
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(nil, forKey: "pendingOperationRequestID")
                    draft.setValue(max(durableUpdatedAt, now), forKey: "updatedAt")
                    try context.save()
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func markDraftCreateUncertain(
        accountID: String,
        draftID: String,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRecord {
        try transitionDraftCreate(
            accountID: accountID,
            draftID: draftID,
            requestID: requestID,
            gmailDraftID: nil,
            syncState: .createUncertain,
            now: now
        )
    }

    func rollbackDraftCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRecord {
        try transitionDraftCreate(
            accountID: accountID,
            draftID: draftID,
            requestID: requestID,
            gmailDraftID: nil,
            syncState: .dirty,
            now: now,
            definitePreDispatchRetry: true
        )
    }

    func prepareDraftUpdate(accountID: String, request: DraftSaveRequest) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) != true
                    else {
                        throw ZenMailExplicitOperationError.resourceNotFound
                    }
                    let state = draft.value(forKey: "syncState") as? String
                    guard !["creating", "createUncertain", "deletePending"].contains(state) else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    applyDraftRequest(request, accountID: accountID, to: draft)
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    draft.setValue("dirty", forKey: "syncState")
                    draft.setValue(Date(), forKey: "updatedAt")
                    try context.save()
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func prepareDraftDelete(
        accountID: String,
        draftID: String,
        requestID: UUID
    ) throws -> NativeDraftDeletePreparation {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: NativeDraftDeletePreparation?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        throw ZenMailExplicitOperationError.resourceNotFound
                    }
                    let state = draft.value(forKey: "syncState") as? String ?? "dirty"
                    let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool) == true
                    if isTombstoned {
                        guard state == "deletePending" else {
                            throw ZenMailExplicitOperationError.resourceNotFound
                        }
                        guard draft.value(forKey: "pendingOperationRequestID") as? String
                            == requestID.uuidString else {
                            throw ZenMailExplicitOperationError.reconciliationRequired
                        }
                        if let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String {
                            result = .remote(gmailDraftID: gmailDraftID)
                        } else {
                            result = .localTombstoned
                        }
                        return
                    }
                    if state == "deletePending" {
                        guard draft.value(forKey: "pendingOperationRequestID") as? String
                            == requestID.uuidString else {
                            throw ZenMailExplicitOperationError.reconciliationRequired
                        }
                        draft.setValue(true, forKey: "tombstoned")
                        draft.setValue(Date(), forKey: "updatedAt")
                        if let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String {
                            result = .remote(gmailDraftID: gmailDraftID)
                        } else {
                            result = .localTombstoned
                        }
                        try context.save()
                        return
                    }
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    draft.setValue("deletePending", forKey: "syncState")
                    draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
                    draft.setValue(state, forKey: "preDeleteSyncState")
                    draft.setValue(true, forKey: "tombstoned")
                    draft.setValue(Date(), forKey: "updatedAt")
                    if let gmailDraftID {
                        result = .remote(gmailDraftID: gmailDraftID)
                    } else {
                        result = .localTombstoned
                    }
                    try context.save()
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result!
        }
    }

    private func transitionDraftCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        gmailDraftID: String?,
        threadID: String? = nil,
        syncState: DraftSyncState,
        now: Date,
        definitePreDispatchRetry: Bool = false
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), draft.value(forKey: "syncState") as? String == "creating",
                        draft.value(forKey: "pendingOperationRequestID") as? String == requestID.uuidString
                    else {
                        throw ZenMailExplicitOperationError.reconciliationRequired
                    }
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue(syncState.rawValue, forKey: "syncState")
                    draft.setValue(syncState == .dirty, forKey: "requiresRemoteCreate")
                    if syncState == .synced {
                        draft.setValue(nil, forKey: "pendingOperationRequestID")
                    } else if syncState == .dirty {
                        draft.setValue(
                            definitePreDispatchRetry
                                ? Self.definiteCreateRetryOwner
                                : nil,
                            forKey: "pendingOperationRequestID"
                        )
                    }
                    draft.setValue(now, forKey: "updatedAt")
                    try context.save()
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func markDraftSynced(
        accountID: String,
        draftID: String,
        gmailDraftID: String,
        threadID: String? = nil
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        return
                    }
                    if (draft.value(forKey: "tombstoned") as? Bool) == true
                        || draft.value(forKey: "syncState") as? String == "deletePending"
                    {
                        saved = try draftRecord(from: draft)
                        return
                    }
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue("synced", forKey: "syncState")
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(Date(), forKey: "updatedAt")
                    if context.hasChanges {
                        try context.save()
                    }
                    saved = try draftRecord(from: draft)
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            guard let saved else {
                throw MailPersistenceError.accountNotFound(id: accountID)
            }
            return saved
        }
    }

    /// Completes one exact remote write without allowing an older response to
    /// mark newer local content synchronized. Identifier association and the
    /// full snapshot comparison are atomic with respect to every draft write.
    func completeDraftRemoteSave(
        accountID: String,
        sentSnapshot: DraftSaveRequest,
        gmailDraftID: String,
        threadID: String? = nil,
        now: Date = Date()
    ) throws -> DraftRemoteCompletionResult {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result = DraftRemoteCompletionResult.missing
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: sentSnapshot.draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        return
                    }
                    let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool) == true
                    let state = draft.value(forKey: "syncState") as? String
                    let isTerminal = isTombstoned || state == "deletePending"

                    let contentMatches = draftContentMatches(draft, request: sentSnapshot)
                    let durableUpdatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty,
                       draft.value(forKey: "threadID") as? String == sentSnapshot.threadID {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    if state != "deletePending" {
                        draft.setValue(nil, forKey: "pendingOperationRequestID")
                    }
                    // A delayed remote response may carry an older injected
                    // completion time than a local edit persisted while the
                    // request was in flight. Never move that local ordering
                    // timestamp backwards.
                    draft.setValue(max(durableUpdatedAt, now), forKey: "updatedAt")

                    if isTerminal {
                        let saved = try draftRecord(from: draft)
                        try context.save()
                        result = .terminal(saved)
                    } else if contentMatches {
                        draft.setValue("synced", forKey: "syncState")
                        let saved = try draftRecord(from: draft)
                        try context.save()
                        result = .synchronized(saved)
                    } else {
                        draft.setValue("dirty", forKey: "syncState")
                        let saved = try draftRecord(from: draft)
                        try context.save()
                        result = .identifierAssociatedButNewerLocalContent(
                            saved
                        )
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }

    /// Returns the bounded account-local worklist needed to recover draft
    /// persistence. Terminal tombstones precede uncertain/in-progress rows,
    /// which precede ordinary dirty rows; every group is stable oldest-first.
    func draftRecoveryBatch(accountID: String, limit: Int) throws -> [DraftRecord] {
        try draftRecoveryBatch(accountID: accountID, after: nil, limit: limit)
    }

    func draftRecoveryBatch(
        accountID: String,
        after cursor: DraftRecoveryCursor?,
        limit: Int
    ) throws -> [DraftRecord] {
        guard limit > 0 else { return [] }
        return try draftMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                var records: [DraftRecord] = []
                let predicates: [(priority: Int, predicate: NSPredicate)] = [
                    (0, NSPredicate(format: "accountID == %@ AND tombstoned == YES", accountID)),
                    (1, NSPredicate(
                        format: "accountID == %@ AND tombstoned == NO AND syncState IN %@",
                        accountID,
                        ["creating", "createUncertain", "deletePending"]
                    )),
                    (2, NSPredicate(
                        format: "accountID == %@ AND tombstoned == NO AND syncState == %@",
                        accountID,
                        "dirty"
                    )),
                ]
                for entry in predicates where records.count < limit {
                    if let cursor, entry.priority < cursor.priority { continue }
                    let predicate: NSPredicate
                    if let cursor, entry.priority == cursor.priority {
                        let afterCursor = NSCompoundPredicate(orPredicateWithSubpredicates: [
                            NSPredicate(format: "createdAt > %@", cursor.createdAt as NSDate),
                            NSCompoundPredicate(andPredicateWithSubpredicates: [
                                NSPredicate(format: "createdAt == %@", cursor.createdAt as NSDate),
                                NSPredicate(format: "draftID > %@", cursor.draftID),
                            ]),
                        ])
                        predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                            entry.predicate,
                            afterCursor,
                        ])
                    } else {
                        predicate = entry.predicate
                    }
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
                    request.predicate = predicate
                    request.sortDescriptors = [
                        NSSortDescriptor(key: "createdAt", ascending: true),
                        NSSortDescriptor(key: "draftID", ascending: true),
                    ]
                    request.fetchLimit = limit - records.count
                    records.append(contentsOf: try context.fetch(request).map(draftRecord(from:)))
                }
                return records
            }
        }
    }

    func draftForRecovery(accountID: String, draftID: String) throws -> DraftRecord? {
        let context = newBackgroundContext()
        return try context.performAndWait {
            guard let draft = try fetchDraft(
                accountID: accountID,
                draftID: draftID,
                includeTombstoned: true,
                in: context
            ) else {
                return nil
            }
            return try draftRecord(from: draft)
        }
    }

    /// Physically removes a terminal draft only after the caller has completed
    /// the stable-Message-ID lookup and every required Gmail deletion. A
    /// recovered explicit delete is finalized in the same save so its request
    /// remains replayable after the lifecycle row is gone.
    func completeDraftTerminalRecovery(
        accountID: String,
        draftID: String,
        deleteDisposition: MailOperationDeleteDraftDisposition
    ) throws {
        try draftMutationQueue.sync {
            try operationMutationQueue.sync {
                let context = newOperationContext()
                var capturedError: Error?
                context.performAndWait {
                    do {
                        guard let draft = try fetchDraft(
                            accountID: accountID,
                            draftID: draftID,
                            includeTombstoned: true,
                            in: context
                        ) else {
                            return
                        }
                        let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool)
                            == true
                        let state = draft.value(forKey: "syncState") as? String
                        if state == "deletePending",
                           let requestIDString = draft.value(
                               forKey: "pendingOperationRequestID"
                           ) as? String,
                           let requestID = UUID(uuidString: requestIDString),
                           let record = try fetchMailOperationRecord(
                               accountID: accountID,
                               requestID: requestID,
                               in: context
                           ) {
                            guard record.value(forKey: "operationID") as? String
                                == "deleteDraft" else {
                                throw ZenMailExplicitOperationError.reconciliationRequired
                            }
                            let operationState = record.value(forKey: "state") as? String
                            if operationState != MailOperationRecordState.completed.rawValue,
                               operationState != MailOperationRecordState.failed.rawValue {
                                guard operationState == MailOperationRecordState.resumable.rawValue
                                        || operationState == MailOperationRecordState.inProgress.rawValue,
                                      let inputFingerprint = record.value(
                                          forKey: "inputFingerprint"
                                      ) as? String,
                                      let rawApproval = record.value(
                                          forKey: "approvalOutcome"
                                      ) as? String,
                                      let approval = MailOperationApprovalOutcome(
                                          rawValue: rawApproval
                                      ),
                                      approval == .approved || approval == .notRequired,
                                      let descriptor = MailOperationCatalog.builtIn.descriptor(
                                          id: "deleteDraft"
                                      ) else {
                                    throw ZenMailExplicitOperationError.reconciliationRequired
                                }
                                let envelope = MailOperationEnvelope(
                                    operationID: "deleteDraft",
                                    requestID: requestID,
                                    outcome: .success(
                                        outputSchema: descriptor.outputSchema,
                                        output: .deleteDraft(disposition: deleteDisposition)
                                    )
                                )
                                let encoder = JSONEncoder()
                                encoder.outputFormatting = [.sortedKeys]
                                let envelopeData = try encoder.encode(envelope)
                                applyTerminalFinalize(
                                    MailOperationFinalizeRequest(
                                        accountID: accountID,
                                        requestID: requestID,
                                        operationID: "deleteDraft",
                                        inputFingerprint: inputFingerprint,
                                        state: .completed,
                                        envelopeData: envelopeData,
                                        resultCode: .success,
                                        approvalOutcome: approval,
                                        durationMilliseconds: (
                                            record.value(forKey: "durationMilliseconds")
                                                as? NSNumber
                                        )?.int64Value ?? 0
                                    ),
                                    to: record
                                )
                            }
                        } else if !isTombstoned {
                            throw ZenMailExplicitOperationError.reconciliationRequired
                        }
                        try markOutgoingAttachmentDraftCleanup(
                            accountID: accountID,
                            draftID: draftID,
                            in: context
                        )
                        context.delete(draft)
                        try context.save()
                    } catch {
                        context.rollback()
                        capturedError = error
                    }
                }
                if let capturedError { throw capturedError }
            }
        }
    }

    func draft(accountID: String, draftID: String) throws -> DraftRecord? {
        let context = readContext
        return try context.performAndWait {
            guard let draft = try fetchDraft(
                accountID: accountID,
                draftID: draftID,
                includeTombstoned: false,
                in: context
            ) else {
                return nil
            }
            return try draftRecord(from: draft)
        }
    }

    func draft(accountID: String, threadID: String) throws -> DraftRecord? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@ AND tombstoned == NO",
                accountID,
                threadID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            request.fetchLimit = 1
            guard let draft = try context.fetch(request).first else { return nil }
            return try draftRecord(from: draft)
        }
    }

    func tombstoneDraft(accountID: String, draftID: String) throws {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        return
                    }
                    draft.setValue(true, forKey: "tombstoned")
                    draft.setValue(Date(), forKey: "updatedAt")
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

    func tombstoneMatchingDraft(accountID: String, email: OutgoingEmail) throws {
        if let draftID = email.draftID {
            try tombstoneDraft(accountID: accountID, draftID: draftID)
            return
        }
        if email.threadID == nil, email.replyToRFCMessageID == nil {
            try tombstoneDraft(accountID: accountID, draftID: "compose:new")
            return
        }
        guard let draft = try matchingDraftForSend(accountID: accountID, email: email) else {
            return
        }
        try tombstoneDraft(accountID: accountID, draftID: draft.draftID)
    }

    func expiredSnoozedThreadIDs(accountID: String, now: Date) throws -> [String] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND snoozedUntil <= %@",
                accountID,
                now as NSDate
            )
            return try context.fetch(request).compactMap { $0.value(forKey: "threadID") as? String }
        }
    }

    /// Removes only stale expired snooze rows that have lost every local mail
    /// artifact. The bounded account-scoped pass avoids turning each heartbeat
    /// into one fetch per orphan, while the seven-day floor protects rows that
    /// may be waiting for an eventual sync to recreate their thread.
    @discardableResult
    func reapExpiredOrphanedSnoozes(
        accountID: String,
        now: Date,
        retention: TimeInterval = 7 * 24 * 60 * 60
    ) throws -> Int {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                let candidateRequest = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
                candidateRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND snoozedUntil <= %@ AND createdAt <= %@",
                    accountID,
                    now as NSDate,
                    now.addingTimeInterval(-retention) as NSDate
                )
                let candidates = try context.fetch(candidateRequest)
                let candidateIDs = Set(candidates.compactMap { $0.value(forKey: "threadID") as? String })
                guard !candidateIDs.isEmpty else { return 0 }

                let threadRequest = NSFetchRequest<NSDictionary>(entityName: "Thread")
                threadRequest.resultType = .dictionaryResultType
                threadRequest.propertiesToFetch = ["threadID"]
                threadRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@",
                    accountID,
                    Array(candidateIDs)
                )
                let threadIDs = Set(try context.fetch(threadRequest).compactMap { $0["threadID"] as? String })

                let messageRequest = NSFetchRequest<NSDictionary>(entityName: "Message")
                messageRequest.resultType = .dictionaryResultType
                messageRequest.propertiesToFetch = ["threadID"]
                messageRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND threadID IN %@",
                    accountID,
                    Array(candidateIDs)
                )
                let messageThreadIDs = Set(try context.fetch(messageRequest).compactMap { $0["threadID"] as? String })
                let liveThreadIDs = threadIDs.union(messageThreadIDs)

                var removedCount = 0
                for candidate in candidates {
                    guard let threadID = candidate.value(forKey: "threadID") as? String,
                          !liveThreadIDs.contains(threadID)
                    else { continue }
                    context.delete(candidate)
                    removedCount += 1
                }
                if context.hasChanges {
                    try context.save()
                }
                return removedCount
            }
        }
    }

    func messageIDsForThread(accountID: String, threadID: String, limit: Int? = nil) throws -> [String] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            if let limit {
                request.fetchLimit = max(1, limit)
            }
            return try context.fetch(request).compactMap { $0.value(forKey: "gmailMessageID") as? String }
        }
    }

    func inboxArrivals(accountID: String, ids: Set<String>) throws -> [String: Int] {
        guard !ids.isEmpty else { return [:] }
        return try readContext.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Message")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID", "labels"]
            let keys = Array(ids)
            var counts = [String: Int]()
            for start in stride(from: 0, to: keys.count, by: 400) {
                let chunk = Array(keys[start...].prefix(400))
                request.predicate = NSPredicate(format: "accountID == %@ AND gmailMessageID IN %@", accountID, chunk)
                for row in try readContext.fetch(request) {
                    guard let id = row["threadID"] as? String,
                          let labels = decodeJSON([String].self, from: row["labels"] as? String),
                          labels.contains("INBOX"), !labels.contains("TRASH"), !labels.contains("SPAM"),
                          !labels.contains("DRAFT") else { continue }
                    counts[id, default: 0] += 1
                }
            }
            return counts
        }
    }

    func threadLabels(accountID: String, threadID: String) throws -> [String]? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.fetchLimit = 1
            guard let value = try context.fetch(request).first?.value(forKey: "labels") as? String else {
                return nil
            }
            return (decodeJSON([String].self, from: value) ?? []).sorted()
        }
    }

    func threadMailboxMutationRevision(accountID: String, threadID: String) throws -> Int64? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@", accountID, threadID
            )
            request.fetchLimit = 1
            return try context.fetch(request).first?
                .value(forKey: "mailboxMutationRevision") as? Int64
        }
    }

    func setThreadLabels(accountID: String, threadID: String, labels: [String]) throws -> Bool {
        try mutateThread(accountID: accountID, threadID: threadID) { thread in
            updateThreadLabels(labels, on: thread)
        }
    }

    func setThreadSnoozedUntil(accountID: String, threadID: String, until: Date?) throws -> Bool {
        try mutateThread(accountID: accountID, threadID: threadID) { thread in
            if (thread.value(forKey: "snoozedUntil") as? Date) != until {
                thread.setValue(until, forKey: "snoozedUntil")
            }
        }
    }

    /// Deletes cached Inbox threads that a complete Gmail Inbox listing no longer contains.
    ///
    /// A thread whose Inbox membership comes from an intent Gmail has not confirmed (for example a
    /// queued un-trash) is absent from that listing by design and is kept, as are snoozed and
    /// follow-up threads. Runs on the action mutation lane so no intent can be staged between the
    /// check and the delete.
    func pruneInboxThreads(accountID: String, keepingThreadIDs: Set<String>) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    // Legacy rows without a materialized mailbox index still match on their labels,
                    // as in `mailboxThreadPredicate`.
                    let threadRequest = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    threadRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "accountID == %@", accountID),
                        NSPredicate(format: "NOT (threadID IN %@)", keepingThreadIDs),
                        NSPredicate(format: "snoozedUntil == nil"),
                        NSPredicate(format: "followUp == nil OR followUp == NO"),
                        NSCompoundPredicate(orPredicateWithSubpredicates: [
                            NSPredicate(format: "mailboxIndexVersion == 1 AND inInbox == YES"),
                            NSPredicate(format: "mailboxIndexVersion != 1 AND labels CONTAINS %@", "\"INBOX\""),
                        ]),
                    ])
                    let candidates = try context.fetch(threadRequest)
                    let candidateIDs = candidates.compactMap { $0.value(forKey: "threadID") as? String }
                    guard !candidateIDs.isEmpty else { return }

                    // Threads with a durable SnoozedItem row are mid-snooze (or
                    // mid-unsnooze with the optimistic `snoozedUntil` clear already
                    // applied) and must never be pruned.
                    let snoozedItemRequest = NSFetchRequest<NSDictionary>(entityName: "SnoozedItem")
                    snoozedItemRequest.resultType = .dictionaryResultType
                    snoozedItemRequest.propertiesToFetch = ["threadID"]
                    snoozedItemRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID IN %@",
                        accountID,
                        candidateIDs
                    )
                    let snoozedThreadIDs = Set(
                        try context.fetch(snoozedItemRequest).compactMap { $0["threadID"] as? String }
                    )

                    var prunedThreadIDs: [String] = []
                    for thread in candidates {
                        guard let threadID = thread.value(forKey: "threadID") as? String,
                              !snoozedThreadIDs.contains(threadID),
                              try unconfirmedActions(accountID: accountID, threadID: threadID, in: context).isEmpty
                        else { continue }
                        prunedThreadIDs.append(threadID)
                        context.delete(thread)
                    }
                    guard !prunedThreadIDs.isEmpty else { return }

                    let messageRequest = NSFetchRequest<NSManagedObject>(entityName: "Message")
                    messageRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID IN %@",
                        accountID,
                        prunedThreadIDs
                    )
                    let messages = try context.fetch(messageRequest)
                    let messageIDs = messages.compactMap { $0.value(forKey: "gmailMessageID") as? String }
                    messages.forEach(context.delete)
                    if !messageIDs.isEmpty {
                        for entityName in ["MessageContent", "Attachment"] {
                            let artifactRequest = NSFetchRequest<NSManagedObject>(entityName: entityName)
                            artifactRequest.predicate = NSPredicate(
                                format: "accountID == %@ AND gmailMessageID IN %@",
                                accountID,
                                messageIDs
                            )
                            artifactRequest.includesPropertyValues = false
                            try context.fetch(artifactRequest).forEach(context.delete)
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

    func threadProjection(accountID: String, mailbox: Mailbox) throws -> [MailThread] {
        let context = projectionContext
        return try context.performAndWait {
            var offset = 0
            var rows: [MailThread] = []
            while true {
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                request.predicate = mailboxThreadPredicate(accountID: accountID, mailbox: mailbox)
                request.sortDescriptors = [
                    NSSortDescriptor(key: "lastMessageAt", ascending: false),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchBatchSize = Self.threadProjectionFetchBatchSize
                request.fetchLimit = 50
                request.fetchOffset = offset
                let threads = try context.fetch(request)
                rows.append(contentsOf: try threadProjections(from: threads, in: context))
                guard threads.count == 50 else { break }
                offset += threads.count
            }
            return rows
        }
    }

    /// The Inbox's thread IDs in list order, in one dictionary fetch. Full-sync change detection
    /// needs only identity and order; this matches `threadProjection(accountID:mailbox: .inbox)`
    /// row for row (including its drop of rows without a subject or date) without building any.
    func inboxThreadIDs(accountID: String) throws -> [String] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                mailboxThreadPredicate(accountID: accountID, mailbox: .inbox),
                NSPredicate(format: "subject != nil AND lastMessageAt != nil"),
            ])
            request.sortDescriptors = [
                NSSortDescriptor(key: "lastMessageAt", ascending: false),
                NSSortDescriptor(key: "threadID", ascending: true),
            ]
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            return try context.fetch(request).compactMap { $0["threadID"] as? String }
        }
    }

    /// Fetches one keyset page for a system mailbox on the projection queue.
    ///
    /// Unlike `threadProjection(accountID:mailbox:)`, this request never walks
    /// the complete result set. The extra fetched row determines `hasMore`
    /// without issuing a second count query.
    ///
    /// - Parameters:
    ///   - accountID: Account that owns the cached mailbox rows.
    ///   - mailbox: System mailbox predicate to apply.
    ///   - direction: Newest edge or an adjacent cursor boundary.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: At most `limit` summaries in newest-to-oldest order and a
    ///   continuation flag for the requested direction.
    /// - Throws: Core Data fetch or projection failures.
    func threadProjectionPage(
        accountID: String,
        mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) throws -> MailThreadPage {
        try threadProjectionPage(
            scopePredicate: mailboxThreadPredicate(accountID: accountID, mailbox: mailbox),
            direction: direction,
            limit: limit
        )
    }

    /// Fetches one keyset page for an account-scoped Gmail label.
    ///
    /// - Parameters:
    ///   - accountID: Account that owns the label and cached rows.
    ///   - labelID: Gmail label identifier; malformed identifiers are rejected.
    ///   - direction: Newest edge or an adjacent cursor boundary.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: At most `limit` summaries in newest-to-oldest order and a
    ///   continuation flag for the requested direction.
    /// - Throws: `MailPersistenceError.invalidLabelID` or a Core Data failure.
    func threadProjectionPage(
        accountID: String,
        labelID: String,
        direction: MailThreadPageDirection,
        limit: Int
    ) throws -> MailThreadPage {
        try validateLabelID(labelID)
        return try threadProjectionPage(
            scopePredicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "labels CONTAINS %@", "\"\(labelID)\""),
            ]),
            direction: direction,
            limit: limit
        )
    }

    /// Counts unread rows through Core Data without projecting mailbox summaries.
    ///
    /// The list cache is intentionally bounded, while the Dock badge represents
    /// the complete Inbox. A count request keeps those responsibilities separate.
    ///
    /// - Parameters:
    ///   - accountID: Account that owns the mailbox.
    ///   - mailbox: System mailbox whose unread rows should be counted.
    /// - Returns: Number of matching unread threads.
    /// - Throws: Core Data count failures.
    func unreadThreadCount(accountID: String, mailbox: Mailbox) throws -> Int {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Thread")
            request.resultType = .countResultType
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                mailboxThreadPredicate(accountID: accountID, mailbox: mailbox),
                NSPredicate(format: "unread == YES"),
            ])
            return try context.count(for: request)
        }
    }

    /// Returns the local smart view for one Gmail user-label. The Core Data
    /// predicate narrows the candidate set, while the decoded-ID check below
    /// preserves exact matching for IDs such as `Label_1` and `Label_10`.
    func threadProjection(accountID: String, labelID: String) throws -> [MailThread] {
        try validateLabelID(labelID)
        let context = projectionContext
        return try context.performAndWait {
            var offset = 0
            var rows: [MailThread] = []
            while true {
                let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "accountID == %@", accountID),
                    NSPredicate(format: "labels CONTAINS %@", "\"\(labelID)\""),
                ])
                request.sortDescriptors = [
                    NSSortDescriptor(key: "lastMessageAt", ascending: false),
                    NSSortDescriptor(key: "threadID", ascending: true),
                ]
                request.fetchBatchSize = Self.threadProjectionFetchBatchSize
                request.fetchLimit = 50
                request.fetchOffset = offset
                let threads = try context.fetch(request)
                rows.append(contentsOf: try threadProjections(from: threads, in: context)
                    .filter { $0.labelIDs.contains(labelID) })
                guard threads.count == 50 else { break }
                offset += threads.count
            }
            return rows
        }
    }

    /// Executes a bounded page request shared by mailbox and label scopes.
    ///
    /// Newer pages query in inverse order so `LIMIT` selects the 50 rows closest
    /// to the cursor, then reverse those rows back to the canonical display order.
    ///
    /// - Parameters:
    ///   - scopePredicate: Fully account-scoped mailbox or label predicate.
    ///   - direction: Newest edge or adjacent cursor boundary.
    ///   - limit: Requested page size, clamped to 1...100.
    /// - Returns: A bounded newest-to-oldest page and directional continuation flag.
    /// - Throws: Core Data fetch or projection failures.
    private func threadProjectionPage(
        scopePredicate: NSPredicate,
        direction: MailThreadPageDirection,
        limit: Int
    ) throws -> MailThreadPage {
        let context = projectionContext
        return try context.performAndWait {
            let cappedLimit = min(100, max(1, limit))
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            var predicates = [scopePredicate]
            switch direction {
            case .newest:
                request.sortDescriptors = Self.canonicalThreadSortDescriptors
            case .older(let cursor):
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "lastMessageAt < %@", cursor.date as NSDate),
                    NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "lastMessageAt == %@", cursor.date as NSDate),
                        NSPredicate(format: "threadID > %@", cursor.threadID),
                    ]),
                ]))
                request.sortDescriptors = Self.canonicalThreadSortDescriptors
            case .newer(let cursor):
                predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "lastMessageAt > %@", cursor.date as NSDate),
                    NSCompoundPredicate(andPredicateWithSubpredicates: [
                        NSPredicate(format: "lastMessageAt == %@", cursor.date as NSDate),
                        NSPredicate(format: "threadID < %@", cursor.threadID),
                    ]),
                ]))
                request.sortDescriptors = Self.inverseThreadSortDescriptors
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            request.fetchLimit = cappedLimit + 1
            request.fetchBatchSize = cappedLimit + 1
            var objects = try context.fetch(request)
            let hasMore = objects.count > cappedLimit
            if hasMore {
                objects.removeLast(objects.count - cappedLimit)
            }
            if case .newer = direction {
                objects.reverse()
            }
            return MailThreadPage(
                threads: try threadProjections(from: objects, in: context),
                hasMore: hasMore
            )
        }
    }

    /// Canonical newest-to-oldest ordering with a deterministic Gmail ID tie-breaker.
    private static let canonicalThreadSortDescriptors = [
        NSSortDescriptor(key: "lastMessageAt", ascending: false),
        NSSortDescriptor(key: "threadID", ascending: true),
    ]

    /// Inverse ordering used to select the closest page newer than a cursor.
    private static let inverseThreadSortDescriptors = [
        NSSortDescriptor(key: "lastMessageAt", ascending: true),
        NSSortDescriptor(key: "threadID", ascending: false),
    ]

    /// Stable keyset scan for repairing cached Gmail metadata after history
    /// expires. Neither arrival order nor label changes move the boundary.
    func cachedThreadIDs(accountID: String, after: String, limit: Int) throws -> [String] {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            request.predicate = NSPredicate(format: "accountID == %@ AND threadID > %@", accountID, after)
            request.sortDescriptors = [NSSortDescriptor(key: "threadID", ascending: true)]
            request.fetchLimit = limit
            return try context.fetch(request).compactMap { $0["threadID"] as? String }
        }
    }

    func threadProjection(accountID: String, threadID: String) throws -> MailThread? {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", accountID, threadID)
            request.fetchLimit = 1
            guard let thread = try context.fetch(request).first else { return nil }
            return try threadProjections(from: [thread], in: context).first
        }
    }

    /// Resolves one bounded engine-event delta in a single Core Data fetch.
    /// Missing IDs are deliberately omitted so callers can remove projections
    /// deleted by another Gmail client.
    func threadProjections(accountID: String, threadIDs: [String]) throws -> [MailThread] {
        let uniqueIDs = Array(Set(threadIDs))
        guard !uniqueIDs.isEmpty else { return [] }
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "threadID IN %@", uniqueIDs),
            ])
            request.sortDescriptors = Self.canonicalThreadSortDescriptors
            request.fetchBatchSize = min(uniqueIDs.count, Self.threadProjectionFetchBatchSize)
            return try threadProjections(from: context.fetch(request), in: context)
        }
    }

    func threadExists(accountID: String, threadID: String) throws -> Bool {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObjectID>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                accountID,
                threadID
            )
            request.resultType = .managedObjectIDResultType
            request.fetchLimit = 1
            return try !context.fetch(request).isEmpty
        }
    }

    /// Batch existence probe for bounded Gmail ID pages. Fetching only the
    /// thread ID column avoids fifty independent context hops per backfill
    /// heartbeat and prevents already-synced rows from being downloaded again.
    func existingThreadIDs(accountID: String, candidates: Set<String>) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Thread")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSPredicate(format: "threadID IN %@", candidates),
            ])
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["threadID"]
            request.returnsDistinctResults = true
            return Set(try context.fetch(request).compactMap { $0["threadID"] as? String })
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

    func searchThreadProjection(accountID: String, query: String, limit: Int) throws -> [MailThread] {
        guard !query.isEmpty, limit > 0 else { return [] }
        // Keep mailbox paging off the queue used for cache scans.
        let context = newBackgroundContext()
        return try context.performAndWait {
            try Task.checkCancellation()
            let cappedLimit = min(limit, 50)
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND projectionVersion == %lld AND (subject CONTAINS[cd] %@ OR snippet CONTAINS[cd] %@ OR latestSenderName CONTAINS[cd] %@ OR latestSenderEmail CONTAINS[cd] %@)",
                accountID,
                Self.threadProjectionVersion,
                query,
                query,
                query,
                query
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "lastMessageAt", ascending: false),
                NSSortDescriptor(key: "threadID", ascending: true),
            ]
            request.fetchLimit = cappedLimit
            var rows = try context.fetch(request)
            guard rows.count < cappedLimit else { return try threadProjections(from: rows, in: context) }

            // Pull only identifiers from SQLite. Never materialize message bodies
            // or an unbounded conversation graph in a search result.
            func identifiers(_ entity: String, _ key: String, _ predicate: NSPredicate) throws -> [String] {
                try Task.checkCancellation()
                let ids = NSFetchRequest<NSDictionary>(entityName: entity)
                ids.resultType = .dictionaryResultType
                ids.propertiesToFetch = [key]
                ids.returnsDistinctResults = true
                ids.fetchLimit = 4 * cappedLimit
                ids.predicate = predicate
                return try context.fetch(ids).compactMap { $0[key] as? String }
            }
            let bodies = query.count < 3 ? [] : try identifiers("MessageContent", "gmailMessageID",
                NSPredicate(format: "accountID == %@ AND bodyText CONTAINS[cd] %@", accountID, query))
            let matches = try identifiers("Message", "threadID", NSPredicate(
                format: "accountID == %@ AND (gmailMessageID IN %@ OR senderName CONTAINS[cd] %@ OR senderEmail CONTAINS[cd] %@ OR recipients CONTAINS[cd] %@)",
                accountID, bodies, query, query, query))
            let unseen = Set(matches).subtracting(rows.compactMap { $0.value(forKey: "threadID") as? String })
            if !unseen.isEmpty {
                request.predicate = NSPredicate(format: "accountID == %@ AND threadID IN %@", accountID, Array(unseen))
                request.fetchLimit = cappedLimit - rows.count
                rows += try context.fetch(request)
            }
            return try threadProjections(from: rows, in: context)
        }
    }

    func latestActionStatus(accountID: String, kind: NativeActionKind, targetID: String) throws -> ActionStatus? {
        let context = newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND kind == %@ AND targetID == %@",
                accountID,
                kind.rawValue,
                targetID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            request.fetchLimit = 1
            guard let raw = try context.fetch(request).first?.value(forKey: "status") as? String else {
                return nil
            }
            return ActionStatus(rawValue: raw)
        }
    }

    /// Deletes an account's finished `UserAction` rows last updated before `cutoff`: completed,
    /// permanently failed, or cancelled, and no longer awaiting a sync echo. A row awaiting its echo
    /// is still in the prediction fold and is never deleted, whatever its age.
    ///
    /// Runs on the action mutation lane, where the queue and the fold change these rows.
    /// - Returns: The number of rows deleted.
    @discardableResult
    func pruneFinishedUserActions(accountID: String, olderThan cutoff: Date) throws -> Int {
        let predicate = NSPredicate(
            format: "accountID == %@ AND status IN %@ AND awaitingSyncEcho == NO AND updatedAt < %@ AND NOT (kind == 'send' AND status == 'failedPermanent')",
            accountID,
            [ActionStatus.completed, .failedPermanent, .cancelled].map(\.rawValue),
            cutoff as NSDate
        )
        let deletedObjectIDs: [NSManagedObjectID] = try actionMutationQueue.sync {
            let context = newBackgroundContext()
            return try context.performAndWait {
                if container.persistentStoreCoordinator.persistentStores.first?.type == NSSQLiteStoreType {
                    let fetchRequest = NSFetchRequest<NSFetchRequestResult>(entityName: "UserAction")
                    fetchRequest.predicate = predicate
                    let deleteRequest = NSBatchDeleteRequest(fetchRequest: fetchRequest)
                    deleteRequest.resultType = .resultTypeObjectIDs
                    let result = try context.execute(deleteRequest) as? NSBatchDeleteResult
                    return result?.result as? [NSManagedObjectID] ?? []
                }
                // Batch deletes need a SQLite store; the in-memory store deletes through the context.
                let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
                request.predicate = predicate
                request.includesPropertyValues = false
                let rows = try context.fetch(request)
                rows.forEach(context.delete)
                if context.hasChanges { try context.save() }
                return rows.map(\.objectID)
            }
        }
        // A batch delete bypasses every context; tell the long-lived readers. `viewContext` is not
        // read by production code, so it is left out rather than hopping to the main queue.
        if !deletedObjectIDs.isEmpty {
            NSManagedObjectContext.mergeChanges(
                fromRemoteContextSave: [NSDeletedObjectsKey: deletedObjectIDs],
                into: [projectionContext, readContext]
            )
        }
        return deletedObjectIDs.count
    }

    func attachments(accountID: String, messageID: String) throws -> [MessageAttachment] {
        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID == %@",
                accountID,
                messageID
            )
            request.sortDescriptors = [NSSortDescriptor(key: "filename", ascending: true)]
            let fetched: [NSManagedObject] = try context.fetch(request)
            return fetched.compactMap(projectedAttachment(from:))
        }
    }

    private func projectedAttachment(from attachment: NSManagedObject) -> MessageAttachment? {
        guard
            let messageID = attachment.value(forKey: "gmailMessageID") as? String,
            let attachmentID = attachment.value(forKey: "attachmentID") as? String,
            let filename = attachment.value(forKey: "filename") as? String,
            let mimeType = attachment.value(forKey: "mimeType") as? String
        else { return nil }
        return MessageAttachment(
            id: attachmentID,
            messageID: messageID,
            filename: filename,
            mimeType: mimeType,
            sizeBytes: attachment.value(forKey: "sizeBytes") as? Int64 ?? 0,
            contentID: attachment.value(forKey: "contentID") as? String,
            inline: attachment.value(forKey: "inline") as? Bool ?? false
        )
    }

    /// Builds the account contact index once after the lightweight model adds
    /// it. This work runs on a utility task and never occurs in autocomplete.
    func backfillContactIndexIfNeeded(accountID: String) throws {
        let context = newBackgroundContext()
        var capturedError: Error?
        context.performAndWait {
            do {
                let markerKey = "contact_index_backfill_v1"
                let markerRequest = NSFetchRequest<NSManagedObject>(entityName: "Meta")
                markerRequest.predicate = NSPredicate(
                    format: "accountID == %@ AND key == %@",
                    accountID,
                    markerKey
                )
                markerRequest.fetchLimit = 1
                if try context.fetch(markerRequest).first?.value(forKey: "value") as? String == "complete" {
                    return
                }

                let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
                request.predicate = NSPredicate(format: "accountID == %@", accountID)
                request.sortDescriptors = [
                    NSSortDescriptor(key: "date", ascending: true),
                    NSSortDescriptor(key: "gmailMessageID", ascending: true),
                ]
                request.fetchBatchSize = 500
                var candidates: [String: IndexedContactCandidate] = [:]
                for message in try context.fetch(request) {
                    let date = message.value(forKey: "date") as? Date ?? .distantPast
                    for candidate in contactCandidates(
                        accountID: accountID,
                        senderName: message.value(forKey: "senderName") as? String,
                        senderEmail: message.value(forKey: "senderEmail") as? String,
                        recipients: decodeRecipients(from: message.value(forKey: "recipients") as? String),
                        date: date
                    ) {
                        mergeContactCandidate(candidate, into: &candidates)
                    }
                }
                try upsertContacts(candidates: Array(candidates.values), in: context)
                let marker = try context.fetch(markerRequest).first
                    ?? NSEntityDescription.insertNewObject(forEntityName: "Meta", into: context)
                marker.setValue(accountID, forKey: "accountID")
                marker.setValue(markerKey, forKey: "key")
                marker.setValue("complete", forKey: "value")
                if context.hasChanges { try context.save() }
            } catch {
                context.rollback()
                capturedError = error
            }
        }
        if let capturedError { throw capturedError }
    }

    private func upsertContacts(
        from snapshots: [MailSyncThreadSnapshot],
        in context: NSManagedObjectContext
    ) throws {
        var candidates: [String: IndexedContactCandidate] = [:]
        for snapshot in snapshots {
            for message in snapshot.messages {
                for candidate in contactCandidates(
                    accountID: snapshot.accountID,
                    senderName: message.senderName,
                    senderEmail: message.senderEmail,
                    recipients: message.recipients,
                    date: message.date
                ) {
                    mergeContactCandidate(candidate, into: &candidates)
                }
            }
        }
        try upsertContacts(candidates: Array(candidates.values), in: context)
    }

    private func contactCandidates(
        accountID: String,
        senderName: String?,
        senderEmail: String?,
        recipients: [MessageRecipient],
        date: Date
    ) -> [IndexedContactCandidate] {
        var candidates: [IndexedContactCandidate] = []
        func append(email rawEmail: String?, name rawName: String?) {
            guard let rawEmail else { return }
            let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !email.isEmpty else { return }
            let trimmedName = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName?.isEmpty == false ? trimmedName : nil
            candidates.append(IndexedContactCandidate(
                accountID: accountID,
                email: email,
                displayName: name,
                firstSeenAt: date,
                nameSeenAt: name == nil ? nil : date,
                lastSeenAt: date
            ))
        }
        append(email: senderEmail, name: senderName)
        for recipient in recipients {
            append(email: recipient.email, name: recipient.name)
        }
        return candidates
    }

    private func mergeContactCandidate(
        _ candidate: IndexedContactCandidate,
        into candidates: inout [String: IndexedContactCandidate]
    ) {
        let key = candidate.accountID + "\u{0}" + candidate.email
        guard var existing = candidates[key] else {
            candidates[key] = candidate
            return
        }
        existing.firstSeenAt = min(existing.firstSeenAt, candidate.firstSeenAt)
        existing.lastSeenAt = max(existing.lastSeenAt, candidate.lastSeenAt)
        if let candidateName = candidate.displayName,
           existing.nameSeenAt == nil || candidate.firstSeenAt < existing.nameSeenAt! {
            existing.displayName = candidateName
            existing.nameSeenAt = candidate.firstSeenAt
        }
        candidates[key] = existing
    }

    private func upsertContacts(
        candidates: [IndexedContactCandidate],
        in context: NSManagedObjectContext
    ) throws {
        for group in Dictionary(grouping: candidates, by: \.accountID) {
            let emails = group.value.map(\.email)
            guard !emails.isEmpty else { continue }
            let request = NSFetchRequest<NSManagedObject>(entityName: "ContactIndex")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", group.key),
                NSPredicate(format: "email IN %@", emails),
            ])
            var existingByEmail = Dictionary(uniqueKeysWithValues: try context.fetch(request).compactMap {
                row -> (String, NSManagedObject)? in
                guard let email = row.value(forKey: "email") as? String else { return nil }
                return (email, row)
            })
            for candidate in group.value {
                let row = existingByEmail[candidate.email]
                    ?? NSEntityDescription.insertNewObject(forEntityName: "ContactIndex", into: context)
                existingByEmail[candidate.email] = row
                let storedFirstSeen = row.isInserted
                    ? candidate.firstSeenAt
                    : row.value(forKey: "firstSeenAt") as? Date ?? candidate.firstSeenAt
                let storedLastSeen = row.isInserted
                    ? candidate.lastSeenAt
                    : row.value(forKey: "lastSeenAt") as? Date ?? candidate.lastSeenAt
                let storedNameSeen = row.value(forKey: "nameSeenAt") as? Date
                let shouldReplaceName = candidate.displayName != nil
                    && (storedNameSeen == nil || candidate.nameSeenAt! < storedNameSeen!)
                row.setValue(candidate.accountID, forKey: "accountID")
                row.setValue(candidate.email, forKey: "email")
                row.setValue(candidate.email, forKey: "normalizedEmail")
                if shouldReplaceName || row.isInserted {
                    row.setValue(candidate.displayName, forKey: "displayName")
                    row.setValue(candidate.displayName?.lowercased() ?? "", forKey: "normalizedName")
                    row.setValue(candidate.nameSeenAt, forKey: "nameSeenAt")
                }
                row.setValue(min(storedFirstSeen, candidate.firstSeenAt), forKey: "firstSeenAt")
                row.setValue(max(storedLastSeen, candidate.lastSeenAt), forKey: "lastSeenAt")
            }
        }
    }

    func attachmentRepairRecord(
        accountID: String,
        messageID: String,
        attachmentID: String
    ) throws -> AttachmentRepairRecord? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@",
                accountID,
                messageID,
                attachmentID
            )
            request.fetchLimit = 2
            let rows = try context.fetch(request)
            guard !rows.isEmpty else { return nil }
            guard rows.count == 1 else {
                throw AttachmentRepairPersistenceError.ambiguousOrCorruptRecord
            }
            let row = rows[0]
            guard !row.objectID.isTemporaryID,
                  let rowAccountID = row.value(forKey: "accountID") as? String,
                  let rowMessageID = row.value(forKey: "gmailMessageID") as? String,
                  let rowAttachmentID = row.value(forKey: "attachmentID") as? String,
                  let filename = row.value(forKey: "filename") as? String,
                  let mimeType = row.value(forKey: "mimeType") as? String,
                  rowAccountID == accountID,
                  rowMessageID == messageID,
                  rowAttachmentID == attachmentID else {
                throw AttachmentRepairPersistenceError.ambiguousOrCorruptRecord
            }
            return AttachmentRepairRecord(
                rowURI: row.objectID.uriRepresentation(),
                accountID: rowAccountID,
                messageID: rowMessageID,
                attachmentID: rowAttachmentID,
                filename: filename,
                mimeType: mimeType,
                sizeBytes: row.value(forKey: "sizeBytes") as? Int64 ?? 0,
                contentID: row.value(forKey: "contentID") as? String,
                inline: row.value(forKey: "inline") as? Bool ?? false,
                downloadedPath: row.value(forKey: "downloadedPath") as? String
            )
        }
    }

    func replaceAttachmentID(record: AttachmentRepairRecord, freshID: String) throws {
        var updatedObjectID: NSManagedObjectID?
        var capturedError: Error?
        accountMutationQueue.sync {
            let context = newBackgroundContext()
            context.mergePolicy = NSErrorMergePolicy
            context.performAndWait {
                do {
                    guard let objectID = container.persistentStoreCoordinator.managedObjectID(
                        forURIRepresentation: record.rowURI
                    ) else {
                        throw AttachmentRepairPersistenceError.invalidRowURI
                    }
                    let row: NSManagedObject
                    do {
                        row = try context.existingObject(with: objectID)
                    } catch {
                        throw AttachmentRepairPersistenceError.rowNotFound
                    }
                    guard row.entity.name == "Attachment",
                          row.value(forKey: "accountID") as? String == record.accountID,
                          row.value(forKey: "gmailMessageID") as? String == record.messageID else {
                        throw AttachmentRepairPersistenceError.rowNotFound
                    }

                    let ownerRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
                    ownerRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@",
                        record.accountID,
                        record.messageID,
                        freshID
                    )
                    ownerRequest.fetchLimit = 2
                    if try context.fetch(ownerRequest).contains(where: { $0.objectID != objectID }) {
                        context.rollback()
                        throw AttachmentRepairPersistenceError.collision
                    }

                    let currentID = row.value(forKey: "attachmentID") as? String
                    if currentID == freshID {
                        return
                    }
                    guard currentID == record.attachmentID else {
                        context.rollback()
                        throw AttachmentRepairPersistenceError.staleState
                    }
                    row.setValue(freshID, forKey: "attachmentID")
                    do {
                        try context.save()
                    } catch {
                        context.rollback()
                        if Self.containsCoreDataError(error, code: NSManagedObjectConstraintMergeError) {
                            throw AttachmentRepairPersistenceError.collision
                        }
                        if Self.containsCoreDataError(error, code: NSPersistentStoreSaveConflictsError) {
                            throw AttachmentRepairPersistenceError.staleState
                        }
                        throw error
                    }
                    updatedObjectID = objectID
                } catch {
                    capturedError = error
                }
            }
        }

        if let capturedError {
            throw capturedError
        }
        if let updatedObjectID {
            container.viewContext.performAndWait {
                NSManagedObjectContext.mergeChanges(
                    fromRemoteContextSave: [NSUpdatedObjectsKey: [updatedObjectID]],
                    into: [container.viewContext, readContext, projectionContext]
                )
            }
        }
    }

    private static func containsCoreDataError(_ error: Error, code: Int) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == code {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error,
           containsCoreDataError(underlying, code: code) {
            return true
        }
        if let detailed = error.userInfo[NSDetailedErrorsKey] as? [Error] {
            return detailed.contains { containsCoreDataError($0, code: code) }
        }
        return false
    }

    private static func defaultStoreURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("ZenMail", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("ZenMail.sqlite")
    }

    private static func account(from object: NSManagedObject) -> Account? {
        guard
            let id = object.value(forKey: "accountID") as? String,
            let email = object.value(forKey: "email") as? String
        else {
            return nil
        }
        return Account(
            id: id,
            email: email,
            displayName: object.value(forKey: "displayName") as? String,
            avatarColor: (object.value(forKey: "avatarColor") as? String) ?? "#505058"
        )
    }

    private func fetchOrInsertMessage(
        accountID: String,
        gmailMessageID: String,
        entityName: String,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        return try context.fetch(request).first
            ?? NSEntityDescription.insertNewObject(forEntityName: entityName, into: context)
    }

    private func fetchFirst(
        entityName: String,
        predicate: NSPredicate,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = predicate
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func markOutgoingAttachmentDraftCleanup(
        accountID: String,
        draftID: String,
        in context: NSManagedObjectContext
    ) throws {
        let key = Self.outgoingAttachmentDraftCleanupMetaKeyPrefix + draftID
        let data = try JSONSerialization.data(
            withJSONObject: ["draftID": draftID, "status": "pendingDeleteCleanup"],
            options: [.sortedKeys]
        )
        let marker = try fetchOrInsertMeta(accountID: accountID, key: key, in: context)
        marker.setValue(accountID, forKey: "accountID")
        marker.setValue(key, forKey: "key")
        marker.setValue(String(decoding: data, as: UTF8.self), forKey: "value")
    }

    private func fetchOrInsertMeta(accountID: String, key: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        try fetchFirst(
            entityName: "Meta",
            predicate: NSPredicate(format: "accountID == %@ AND key == %@", accountID, key),
            in: context
        ) ?? NSEntityDescription.insertNewObject(forEntityName: "Meta", into: context)
    }

    private func hasUnresolvedSendIntent(
        accountID: String,
        draftID: String,
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND key BEGINSWITH %@",
            accountID,
            Self.sentReconciliationMetaKeyPrefix
        )
        for row in try context.fetch(request) {
            guard let value = row.value(forKey: "value") as? String,
                  let data = value.data(using: .utf8),
                  let marker = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                // An unreadable account-scoped intent cannot prove which
                // draft Gmail may already have accepted. Block explicit draft
                // sends in this account; nil-draft sends never call this scan.
                return true
            }
            guard let markerDraftID = marker["draftID"] as? String,
                  !markerDraftID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                // This can be a historical malformed marker or a valid
                // intent-only send. Neither can safely be attributed to a
                // particular draft, so explicit draft sends fail closed.
                return true
            }
            // Once a marker identifies its draft, any incomplete or unknown
            // status is still unresolved state for that draft. A marker is
            // deleted on terminal success, so its mere presence must block.
            if markerDraftID == draftID { return true }
        }
        return false
    }

    private func fetchOrInsertDomainAvatar(domain: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        try fetchFirst(
            entityName: "DomainAvatar",
            predicate: NSPredicate(format: "domain == %@", domain),
            in: context
        ) ?? NSEntityDescription.insertNewObject(forEntityName: "DomainAvatar", into: context)
    }

    private func fetchOrInsertIdentity(accountID: String, email: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        try fetchFirst(
            entityName: "Identity",
            predicate: NSPredicate(format: "accountID == %@ AND email == %@", accountID, email),
            in: context
        ) ?? NSEntityDescription.insertNewObject(forEntityName: "Identity", into: context)
    }

    private func deleteMessageArtifacts(accountID: String, gmailMessageID: String, in context: NSManagedObjectContext) throws {
        let contentRequest = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
        contentRequest.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        for content in try context.fetch(contentRequest) {
            context.delete(content)
        }

        let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
        attachmentRequest.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        for attachment in try context.fetch(attachmentRequest) {
            context.delete(attachment)
        }
    }

    private func includeThread(_ thread: NSManagedObject, in mailbox: Mailbox) -> Bool {
        let labels = decodeJSON([String].self, from: thread.value(forKey: "labels") as? String) ?? []
        let archived = thread.value(forKey: "archived") as? Bool ?? false
        let snoozedUntil = thread.value(forKey: "snoozedUntil") as? Date
        let isSpam = labels.contains("SPAM")
        let isTrash = labels.contains("TRASH")
        switch mailbox {
        case .inbox:
            return labels.contains("INBOX") && !archived && !isSpam && !isTrash && snoozedUntil == nil
        case .sent:
            return labels.contains("SENT")
        case .starred:
            return labels.contains("STARRED")
        case .allMail:
            return !isSpam
                && !isTrash
        case .spam:
            return isSpam
        case .trash:
            return isTrash
        case .snoozed:
            return snoozedUntil != nil
        case .drafts:
            return labels.contains("DRAFT")
        }
    }

    private func mailboxThreadPredicate(accountID: String, mailbox: Mailbox) -> NSPredicate {
        let account = NSPredicate(format: "accountID == %@", accountID)
        let hasLabel: (String) -> NSPredicate = { label in
            NSPredicate(format: "labels CONTAINS %@", "\"\(label)\"")
        }
        let lacksLabel: (String) -> NSPredicate = { label in
            NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "labels == nil"),
                NSCompoundPredicate(notPredicateWithSubpredicate: hasLabel(label)),
            ])
        }
        let migrated = NSPredicate(format: "mailboxIndexVersion == 1")
        let legacy = NSPredicate(format: "mailboxIndexVersion != 1")
        let indexedOrLegacy: (NSPredicate, NSPredicate) -> NSPredicate = { indexed, legacyPredicate in
            NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSCompoundPredicate(andPredicateWithSubpredicates: [migrated, indexed]),
                NSCompoundPredicate(andPredicateWithSubpredicates: [legacy, legacyPredicate]),
            ])
        }
        let mailboxPredicate: NSPredicate
        switch mailbox {
        case .inbox:
            let common = [
                NSPredicate(format: "archived == NO"),
                NSPredicate(format: "snoozedUntil == nil"),
            ]
            mailboxPredicate = indexedOrLegacy(
                NSCompoundPredicate(andPredicateWithSubpredicates: common + [
                    NSPredicate(format: "inInbox == YES"),
                    NSPredicate(format: "inSpam == NO"),
                    NSPredicate(format: "inTrash == NO"),
                ]),
                NSCompoundPredicate(andPredicateWithSubpredicates: common + [
                hasLabel("INBOX"),
                lacksLabel("SPAM"),
                lacksLabel("TRASH"),
                ])
            )
        case .sent:
            mailboxPredicate = indexedOrLegacy(
                NSPredicate(format: "inSent == YES"),
                hasLabel("SENT")
            )
        case .starred:
            mailboxPredicate = NSPredicate(format: "starred == YES")
        case .allMail:
            mailboxPredicate = indexedOrLegacy(
                NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "inSpam == NO"),
                    NSPredicate(format: "inTrash == NO"),
                ]),
                NSCompoundPredicate(andPredicateWithSubpredicates: [
                    lacksLabel("SPAM"), lacksLabel("TRASH"),
                ])
            )
        case .spam:
            mailboxPredicate = indexedOrLegacy(
                NSPredicate(format: "inSpam == YES"),
                hasLabel("SPAM")
            )
        case .trash:
            mailboxPredicate = indexedOrLegacy(
                NSPredicate(format: "inTrash == YES"),
                hasLabel("TRASH")
            )
        case .snoozed:
            mailboxPredicate = NSPredicate(format: "snoozedUntil != nil")
        case .drafts:
            mailboxPredicate = indexedOrLegacy(
                NSPredicate(format: "inDraft == YES"),
                hasLabel("DRAFT")
            )
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [account, mailboxPredicate])
    }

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

    private func threadProjections(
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
            for threadID in staleThreadIDs {
                let threadMessages = messagesByThreadID[threadID] ?? []
                compatibilityByThreadID[threadID] = ThreadProjectionCompatibility(
                    latestMessage: threadMessages.first,
                    messageCount: threadMessages.count,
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

    private func threadProjection(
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

    private struct ThreadProjectionCompatibility {
        let latestMessage: NSManagedObject?
        let messageCount: Int
        let participantNames: [String]
        let attachmentNames: [String]
    }

    private func recomputeThreadProjection(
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

    private func materializeThreadProjection(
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

    private func participantNames(fromNewestFirst messages: [NSManagedObject]) -> [String] {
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

    private func fetchMessageContent(accountID: String, gmailMessageID: String, in context: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func mergedLabels(_ labels: [String], adding label: String) -> [String] {
        if labels.contains(label) {
            return labels
        }
        return labels + [label]
    }

    private func validateLabelID(_ labelID: String) throws {
        guard !labelID.isEmpty, labelID.utf8.count <= 1_024 else {
            throw MailPersistenceError.invalidLabelID
        }
    }

    private func htmlPreview(_ html: String) -> String {
        html
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func encodeRecipients(_ recipients: [MessageRecipient]) -> String? {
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

    private func decodeJSON<T: Decodable>(_ type: T.Type, from string: String?) -> T? {
        guard let string, let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func decodeRecipients(from string: String?) -> [MessageRecipient] {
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

    private func fetchOrInsertDraft(
        accountID: String,
        draftID: String,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        if let existing = try fetchDraft(
            accountID: accountID,
            draftID: draftID,
            includeTombstoned: true,
            in: context
        ) {
            return existing
        }
        return NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
    }

    private func applyDraftRequest(
        _ request: DraftSaveRequest,
        accountID: String,
        to draft: NSManagedObject
    ) {
        draft.setValue(request.draftID, forKey: "draftID")
        draft.setValue(accountID, forKey: "accountID")
        draft.setValue(request.mode.rawValue, forKey: "mode")
        draft.setValue(request.threadID, forKey: "threadID")
        draft.setValue(request.replyToRFCMessageID, forKey: "replyToRFCMessageID")
        draft.setValue(encodeJSON(request.to), forKey: "toList")
        draft.setValue(encodeJSON(request.cc), forKey: "ccList")
        draft.setValue(encodeJSON(request.bcc), forKey: "bccList")
        draft.setValue(request.subject, forKey: "subject")
        draft.setValue(request.bodyHTML, forKey: "bodyHTML")
        draft.setValue(encodeJSON(request.attachments), forKey: "attachmentsJSON")
    }

    private func draftContentMatches(
        _ draft: NSManagedObject,
        request: DraftSaveRequest
    ) -> Bool {
        guard
            let to = decodeStoredDraftArray(
                String.self,
                from: draft.value(forKey: "toList") as? String
            ),
            let cc = decodeStoredDraftArray(
                String.self,
                from: draft.value(forKey: "ccList") as? String
            ),
            let bcc = decodeStoredDraftArray(
                String.self,
                from: draft.value(forKey: "bccList") as? String
            ),
            let attachments = decodeStoredDraftArray(
                OutgoingAttachment.self,
                from: draft.value(forKey: "attachmentsJSON") as? String
            )
        else {
            return false
        }
        return draft.value(forKey: "mode") as? String == request.mode.rawValue
            && draft.value(forKey: "threadID") as? String == request.threadID
            && draft.value(forKey: "replyToRFCMessageID") as? String
                == request.replyToRFCMessageID
            && to == request.to
            && cc == request.cc
            && bcc == request.bcc
            && draft.value(forKey: "subject") as? String == request.subject
            && draft.value(forKey: "bodyHTML") as? String == request.bodyHTML
            && attachments == request.attachments
    }

    /// Legacy absent arrays represent empty values; present-but-invalid JSON
    /// remains distinguishable so corruption cannot satisfy an exact match.
    private func decodeStoredDraftArray<Element: Decodable>(
        _ elementType: Element.Type,
        from encoded: String?
    ) -> [Element]? {
        guard let encoded else { return [] }
        return decodeJSON([Element].self, from: encoded)
    }

    private func fetchDraft(
        accountID: String,
        draftID: String,
        includeTombstoned: Bool,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
        if includeTombstoned {
            request.predicate = NSPredicate(format: "accountID == %@ AND draftID == %@", accountID, draftID)
        } else {
            request.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@ AND tombstoned == NO",
                accountID,
                draftID
            )
        }
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func draftRecord(from draft: NSManagedObject) throws -> DraftRecord {
        guard
            let draftID = draft.value(forKey: "draftID") as? String,
            let storedMode = draft.value(forKey: "mode") as? String,
            let mode = DraftMode(rawValue: storedMode),
            let subject = draft.value(forKey: "subject") as? String,
            let bodyHTML = draft.value(forKey: "bodyHTML") as? String,
            let storedSyncState = draft.value(forKey: "syncState") as? String,
            let syncState = DraftSyncState(rawValue: storedSyncState),
            let updatedAt = draft.value(forKey: "updatedAt") as? Date
        else {
            throw MailPersistenceError.loadFailed(NSError(domain: "zenmail.draft", code: 1))
        }
        let attachments: [OutgoingAttachment]
        if let encodedAttachments = draft.value(forKey: "attachmentsJSON") as? String {
            guard let decoded = decodeJSON([OutgoingAttachment].self, from: encodedAttachments) else {
                throw MailPersistenceError.loadFailed(NSError(domain: "zenmail.draft.attachments", code: 1))
            }
            attachments = decoded
        } else {
            attachments = []
        }
        let preDeleteSyncState = draft.value(forKey: "preDeleteSyncState") as? String
        let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool) == true
        let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
        return DraftRecord(
            draftID: draftID,
            mode: mode,
            threadID: draft.value(forKey: "threadID") as? String,
            replyToRFCMessageID: draft.value(forKey: "replyToRFCMessageID") as? String,
            gmailDraftID: gmailDraftID,
            to: decodeJSON([String].self, from: draft.value(forKey: "toList") as? String) ?? [],
            cc: decodeJSON([String].self, from: draft.value(forKey: "ccList") as? String) ?? [],
            bcc: decodeJSON([String].self, from: draft.value(forKey: "bccList") as? String) ?? [],
            subject: subject,
            bodyHTML: bodyHTML,
            // The terminal flag is authoritative even for legacy rows whose
            // auxiliary state predates the explicit `tombstoned` value.
            syncState: isTombstoned ? .tombstoned : syncState,
            updatedAt: updatedAt,
            createdAt: draft.value(forKey: "createdAt") as? Date ?? Date(timeIntervalSince1970: 0),
            attachments: attachments,
            requiresRemoteCreate: (draft.value(forKey: "requiresRemoteCreate") as? Bool) ?? false,
            terminalCreateMayBeUnresolved: isTombstoned
                && gmailDraftID == nil
                && ([storedSyncState, preDeleteSyncState].compactMap { $0 }.contains {
                    $0 == "creating" || $0 == "createUncertain"
                })
        )
    }

    func matchingDraftForSend(accountID: String, email: OutgoingEmail) throws -> DraftRecord? {
        guard let id = email.draftID else { return nil }
        return try draft(accountID: accountID, draftID: id)
    }

    private func updateAction(actionID: String, mutation: (NSManagedObject) throws -> Void) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let action = try fetchAction(actionID: actionID, in: context)
                    try mutation(action)
                    action.setValue(Date(), forKey: "updatedAt")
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

    private func fetchAction(actionID: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(format: "actionID == %@", actionID)
        request.fetchLimit = 1
        guard let action = try context.fetch(request).first else {
            throw NSError(domain: "MailPersistenceController", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Missing user action \(actionID)."
            ])
        }
        return action
    }

    private func nativeUserAction(from action: NSManagedObject) throws -> NativeUserAction {
        guard
            let actionID = action.value(forKey: "actionID") as? String,
            let accountID = action.value(forKey: "accountID") as? String,
            let kindRawValue = action.value(forKey: "kind") as? String,
            let kind = NativeActionKind(rawValue: kindRawValue),
            let targetID = action.value(forKey: "targetID") as? String,
            let statusRawValue = action.value(forKey: "status") as? String,
            let status = ActionStatus(rawValue: statusRawValue),
            let dedupeKey = action.value(forKey: "dedupeKey") as? String,
            let createdAt = action.value(forKey: "createdAt") as? Date,
            let updatedAt = action.value(forKey: "updatedAt") as? Date,
            let payload = decodeJSON(NativeUserActionPayload.self, from: action.value(forKey: "payload") as? String)
        else {
            throw NSError(domain: "MailPersistenceController", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Invalid user action row."
            ])
        }

        let operationRequestID: UUID?
        if let rawRequestID = action.value(forKey: "operationRequestID") as? String {
            guard let decodedRequestID = UUID(uuidString: rawRequestID) else {
                throw NSError(domain: "MailPersistenceController", code: 422, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid user action correlation."
                ])
            }
            operationRequestID = decodedRequestID
        } else {
            operationRequestID = nil
        }

        return NativeUserAction(
            actionID: actionID,
            accountID: accountID,
            kind: kind,
            targetID: targetID,
            status: status,
            tryCount: Int(action.value(forKey: "tryCount") as? Int64 ?? 0),
            lastError: action.value(forKey: "lastError") as? String,
            executeAfter: action.value(forKey: "executeAfter") as? Date,
            dedupeKey: dedupeKey,
            operationRequestID: operationRequestID,
            payload: payload,
            createdAt: createdAt,
            updatedAt: updatedAt,
            transportFailures: Int(action.value(forKey: "transportFailures") as? Int64 ?? 0)
        )
    }

    private func mutateThread(
        accountID: String,
        threadID: String,
        _ mutation: (NSManagedObject) throws -> Void
    ) throws -> Bool {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var didMutate = false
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
                        return
                    }
                    try mutation(thread)
                    didMutate = context.hasChanges
                    if didMutate {
                        thread.setValue(Date(), forKey: "updatedAt")
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            return didMutate
        }
    }

    /// Re-derives a thread's visible labels from Gmail's confirmed labels plus every intent Gmail
    /// has not confirmed yet. Callers run on `actionMutationQueue`, so no optimistic or sync write
    /// can land between this read and its write.
    private func recomputePredictedLabels(thread: NSManagedObject, in context: NSManagedObjectContext) throws {
        guard let accountID = thread.value(forKey: "accountID") as? String,
              let threadID = thread.value(forKey: "threadID") as? String else { return }
        let intents = try unconfirmedActions(accountID: accountID, threadID: threadID, in: context)
            .compactMap(mailboxIntent(from:))
        let predicted: Set<String>
        if let confirmed = confirmedMessageLabels(of: thread) {
            predicted = MailboxPredictor.predictedLabels(confirmedMessageLabels: confirmed, intents: intents)
        } else if let confirmed = decodeJSON([String].self, from: thread.value(forKey: "confirmedLabels") as? String) {
            predicted = MailboxPredictor.predictedLabels(confirmedThreadLabels: Set(confirmed), intents: intents)
        } else {
            // Nothing Gmail confirmed is known: folding intents into the visible labels could never
            // be undone. Leave them until a sync read confirms the thread.
            return
        }
        // An unresolved legacy row (archived flag vs cached INBOX label disagree) is left to the
        // repair job, which asks Gmail; a user action must not silently resolve it into the Inbox.
        let isUnresolvedLegacyRow = thread.value(forKey: "mailboxIndexVersion") as? Int64 != 1
        updateThreadLabels(predicted.sorted(), on: thread, materializingIndex: !isUnresolvedLegacyRow)
        let unread = predicted.contains("UNREAD")
        if thread.value(forKey: "unread") as? Bool != unread {
            thread.setValue(unread, forKey: "unread")
        }
    }

    private func recomputePredictedLabels(
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", accountID, threadID)
        request.fetchLimit = 1
        guard let thread = try context.fetch(request).first else { return }
        try recomputePredictedLabels(thread: thread, in: context)
    }

    /// Gmail's confirmed labels per message, or `nil` when any message lacks them: a partial map
    /// would silently drop labels only the unreadable message carries.
    private func confirmedMessageLabels(of thread: NSManagedObject) -> [String: Set<String>]? {
        var confirmed: [String: Set<String>] = [:]
        for case let message as NSManagedObject in thread.value(forKey: "messages") as? NSSet ?? []
        where !message.isDeleted {
            guard let messageID = message.value(forKey: "gmailMessageID") as? String,
                  let labels = decodeJSON([String].self, from: message.value(forKey: "labels") as? String)
            else {
                ZenLog.sync.error("message labels unreadable; folding over confirmed thread labels")
                return nil
            }
            confirmed[messageID] = Set(labels)
        }
        return confirmed.isEmpty ? nil : confirmed
    }

    /// A thread cached before confirmed labels were tracked, with no intent in flight, shows
    /// exactly what Gmail last confirmed; record that before an intent is folded on top.
    private func adoptVisibleLabelsAsConfirmedIfUnknown(
        thread: NSManagedObject,
        in context: NSManagedObjectContext
    ) throws {
        guard confirmedMessageLabels(of: thread) == nil,
              thread.value(forKey: "confirmedLabels") == nil,
              let accountID = thread.value(forKey: "accountID") as? String,
              let threadID = thread.value(forKey: "threadID") as? String,
              try unconfirmedActions(accountID: accountID, threadID: threadID, in: context).isEmpty
        else { return }
        thread.setValue(thread.value(forKey: "labels") as? String ?? "[]", forKey: "confirmedLabels")
    }

    /// Undoes a rejected action locally: the fold drops it, and local-only snooze state it wrote
    /// is restored from what Gmail-backed state remains.
    private func rollBackLocalEffects(of action: NativeUserAction, in context: NSManagedObjectContext) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@", action.accountID, action.targetID
        )
        request.fetchLimit = 1
        guard let thread = try context.fetch(request).first else { return }
        switch action.kind {
        case .snooze:
            // The snooze never reached Gmail, so the thread is back in the Inbox, not snoozed.
            thread.setValue(nil, forKey: "snoozedUntil")
        case .unsnooze:
            // Still snoozed in Gmail: keep it in the snoozed list so the next sweep retries.
            let snoozeRequest = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
            snoozeRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@", action.accountID, action.targetID
            )
            snoozeRequest.fetchLimit = 1
            if let until = try context.fetch(snoozeRequest).first?.value(forKey: "snoozedUntil") as? Date {
                thread.setValue(until, forKey: "snoozedUntil")
            }
        default:
            break
        }
        try recomputePredictedLabels(thread: thread, in: context)
    }

    private func visibleMailboxState(of thread: NSManagedObject) -> (String?, Bool?, Bool?, Date?) {
        (
            thread.value(forKey: "labels") as? String,
            thread.value(forKey: "unread") as? Bool,
            thread.value(forKey: "archived") as? Bool,
            thread.value(forKey: "snoozedUntil") as? Date
        )
    }

    private static let activeActionStatuses = [
        ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue,
    ]

    private static let intentOrder = [
        NSSortDescriptor(key: "sequence", ascending: true),
        NSSortDescriptor(key: "createdAt", ascending: true),
        NSSortDescriptor(key: "actionID", ascending: true),
    ]

    /// Actions still in the fold: active, or accepted by Gmail and awaiting a sync read that echoes
    /// them. The store predicate bounds the fetch; the in-memory check covers unsaved changes.
    private func unconfirmedActions(
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND targetID == %@ AND (status IN %@ OR awaitingSyncEcho == YES)",
            accountID,
            threadID,
            Self.activeActionStatuses
        )
        request.sortDescriptors = Self.intentOrder
        return try context.fetch(request).filter {
            Self.activeActionStatuses.contains($0.value(forKey: "status") as? String ?? "")
                || $0.value(forKey: "awaitingSyncEcho") as? Bool == true
        }
    }

    private func mailboxIntent(from action: NSManagedObject) -> MailboxLabelIntent? {
        guard let kind = NativeActionKind(rawValue: action.value(forKey: "kind") as? String ?? ""),
              let payload = decodeJSON(NativeUserActionPayload.self, from: action.value(forKey: "payload") as? String)
        else { return nil }
        return MailboxLabelIntent(kind: kind, payload: payload)
    }

    /// Ends the echo window for intents Gmail accepted before `readEpoch` began: the snapshot being
    /// committed was read after Gmail applied them, so it already contains their effect.
    private func retireEchoedIntents(
        accountID: String,
        threadID: String,
        readEpoch: Int64,
        in context: NSManagedObjectContext
    ) throws {
        for action in try unconfirmedActions(accountID: accountID, threadID: threadID, in: context)
        where action.value(forKey: "awaitingSyncEcho") as? Bool == true
            && (action.value(forKey: "acceptedEpoch") as? Int64 ?? 0) < readEpoch {
            action.setValue(false, forKey: "awaitingSyncEcho")
        }
    }

    /// The active action a repeat press duplicates, if any. It is a duplicate only while the active
    /// action is still the newest intent for the thread and already covers every message the repeat
    /// targets. After an inverse (star, unstar, star), or once a reply arrived since the first
    /// archive, the repeat is a new intent; dropping it would let Gmail end in a state other than
    /// the one the row shows.
    private func activeDuplicate(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND targetID == %@ AND status IN %@",
            accountID,
            targetID,
            Self.activeActionStatuses
        )
        request.sortDescriptors = Self.intentOrder.map { NSSortDescriptor(key: $0.key, ascending: false) }
        request.fetchLimit = 1
        guard let newest = try context.fetch(request).first,
              newest.value(forKey: "dedupeKey") as? String == dedupeKey
        else { return nil }
        if kind.mutatesWholeThread { return newest }
        let covered = decodeJSON(NativeUserActionPayload.self, from: newest.value(forKey: "payload") as? String)?
            .messageIDs ?? []
        return Set(payload.messageIDs).isSubset(of: covered) ? newest : nil
    }

    private func existingAction(
        accountID: String,
        operationRequestID: UUID,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND operationRequestID == %@",
            accountID,
            operationRequestID.uuidString.uppercased()
        )
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func insertAction(
        accountID: String,
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        operationRequestID: UUID?,
        executeAfter: Date?,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        let sequenceRequest = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        sequenceRequest.predicate = NSPredicate(format: "accountID == %@", accountID)
        sequenceRequest.sortDescriptors = [NSSortDescriptor(key: "sequence", ascending: false)]
        sequenceRequest.fetchLimit = 1
        let sequence = (try context.fetch(sequenceRequest).first?.value(forKey: "sequence") as? Int64 ?? 0) + 1

        let now = Date()
        let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
        action.setValue(UUID().uuidString, forKey: "actionID")
        action.setValue(accountID, forKey: "accountID")
        action.setValue(kind.rawValue, forKey: "kind")
        action.setValue("thread", forKey: "targetKind")
        action.setValue(targetID, forKey: "targetID")
        action.setValue(ActionStatus.pending.rawValue, forKey: "status")
        action.setValue(Int64(0), forKey: "tryCount")
        action.setValue(nil, forKey: "lastError")
        action.setValue(executeAfter, forKey: "executeAfter")
        action.setValue(dedupeKey, forKey: "dedupeKey")
        action.setValue(operationRequestID?.uuidString.uppercased(), forKey: "operationRequestID")
        action.setValue(encodeJSON(payload), forKey: "payload")
        action.setValue(sequence, forKey: "sequence")
        action.setValue(now, forKey: "createdAt")
        action.setValue(now, forKey: "updatedAt")
        return action
    }

    @discardableResult
    private func updateThreadLabels(
        _ labels: [String],
        on thread: NSManagedObject,
        materializingIndex: Bool = true
    ) -> Bool {
        let normalized = Array(Set(labels)).sorted()
        let current = (decodeJSON(
            [String].self, from: thread.value(forKey: "labels") as? String
        ) ?? []).sorted()
        let changed = current != normalized
        if changed {
            thread.setValue(encodeJSON(normalized), forKey: "labels")
            let revision = thread.value(forKey: "mailboxMutationRevision") as? Int64 ?? 0
            thread.setValue(revision == Int64.max ? Int64.max : revision + 1, forKey: "mailboxMutationRevision")
        }
        if materializingIndex {
            materializeMailboxIndex(labels: normalized, on: thread)
        }
        return changed
    }

    /// A thread is archived when it is in none of the mailboxes that hide or own it. Sent-only
    /// threads are archived; the Sent mailbox reads `inSent`, not this flag.
    static func isArchived(_ labels: Set<String>) -> Bool {
        !labels.contains("INBOX") && !labels.contains("TRASH") && !labels.contains("SPAM")
    }

    private func materializeMailboxIndex(labels: [String], on thread: NSManagedObject) {
        let labels = Set(labels)
        thread.setIfChanged(Self.isArchived(labels), forKey: "archived")
        thread.setIfChanged(labels.contains("STARRED"), forKey: "starred")
        thread.setIfChanged(labels.contains("INBOX"), forKey: "inInbox")
        thread.setIfChanged(labels.contains("SENT"), forKey: "inSent")
        thread.setIfChanged(labels.contains("DRAFT"), forKey: "inDraft")
        thread.setIfChanged(labels.contains("SPAM"), forKey: "inSpam")
        thread.setIfChanged(labels.contains("TRASH"), forKey: "inTrash")
        thread.setIfChanged(Int64(1), forKey: "mailboxIndexVersion")
    }

    private func setThreadSnoozedUntil(
        _ snoozedUntil: Date?,
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        request.fetchLimit = 1
        if let thread = try context.fetch(request).first {
            thread.setValue(snoozedUntil, forKey: "snoozedUntil")
            thread.setValue(Date(), forKey: "updatedAt")
        }
    }

    private func deleteSnoozedItems(
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@",
            accountID,
            threadID
        )
        for item in try context.fetch(request) {
            context.delete(item)
        }
    }

    static func makeModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        let account = accountEntity()
        let operationRecord = mailOperationRecordEntity()
        let operationRecords = NSRelationshipDescription()
        operationRecords.name = "operationRecords"
        operationRecords.destinationEntity = operationRecord
        operationRecords.isOptional = true
        operationRecords.isOrdered = false
        operationRecords.minCount = 0
        operationRecords.maxCount = 0
        operationRecords.deleteRule = .cascadeDeleteRule
        let operationAccount = NSRelationshipDescription()
        operationAccount.name = "account"
        operationAccount.destinationEntity = account
        operationAccount.isOptional = false
        operationAccount.minCount = 1
        operationAccount.maxCount = 1
        operationAccount.deleteRule = .nullifyDeleteRule
        operationRecords.inverseRelationship = operationAccount
        operationAccount.inverseRelationship = operationRecords
        account.properties.append(operationRecords)
        operationRecord.properties.append(operationAccount)
        operationRecord.indexes = [
            NSFetchIndexDescription(
                name: "byAccountRequest",
                elements: [
                    NSFetchIndexElementDescription(
                        property: operationRecord.attributesByName["accountID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: operationRecord.attributesByName["requestID"]!,
                        collationType: .binary
                    ),
                ]
            )
        ]
        let thread = threadEntity()
        let message = messageEntity()
        let messages = NSRelationshipDescription()
        messages.name = "messages"
        messages.destinationEntity = message
        messages.isOptional = true
        messages.isOrdered = false
        messages.minCount = 0
        messages.maxCount = 0
        messages.deleteRule = .nullifyDeleteRule
        let owner = NSRelationshipDescription()
        owner.name = "thread"
        owner.destinationEntity = thread
        owner.isOptional = true
        owner.minCount = 0
        owner.maxCount = 1
        owner.deleteRule = .nullifyDeleteRule
        messages.inverseRelationship = owner
        owner.inverseRelationship = messages
        thread.properties.append(messages)
        message.properties.append(owner)
        let byAccountLastMessageAt = NSFetchIndexDescription(
            name: "byAccountLastMessageAt",
            elements: [
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["accountID"]!,
                    collationType: .binary
                ),
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["lastMessageAt"]!,
                    collationType: .binary
                ),
            ]
        )
        let byAccountMailboxLastMessageAt = NSFetchIndexDescription(
            name: "byAccountMailboxLastMessageAt",
            elements: [
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["accountID"]!,
                    collationType: .binary
                ),
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["labels"]!,
                    collationType: .binary
                ),
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["lastMessageAt"]!,
                    collationType: .binary
                ),
            ]
        )
        func threadIndex(_ name: String, properties: [String]) -> NSFetchIndexDescription {
            NSFetchIndexDescription(
                name: name,
                elements: properties.map {
                    NSFetchIndexElementDescription(
                        property: thread.attributesByName[$0]!,
                        collationType: .binary
                    )
                }
            )
        }
        // Assign indexes after relationships are appended. Reassigning an
        // entity's properties can discard index descriptions already attached
        // by the entity factory.
        thread.indexes = [
            byAccountLastMessageAt,
            byAccountMailboxLastMessageAt,
            threadIndex("byAccountInboxLastMessageAt", properties: ["accountID", "inInbox", "lastMessageAt"]),
            threadIndex("byAccountSentLastMessageAt", properties: ["accountID", "inSent", "lastMessageAt"]),
            threadIndex("byAccountDraftLastMessageAt", properties: ["accountID", "inDraft", "lastMessageAt"]),
            threadIndex("byAccountSpamLastMessageAt", properties: ["accountID", "inSpam", "lastMessageAt"]),
            threadIndex("byAccountTrashLastMessageAt", properties: ["accountID", "inTrash", "lastMessageAt"]),
            threadIndex("byAccountStarredLastMessageAt", properties: ["accountID", "starred", "lastMessageAt"]),
            threadIndex(
                "byAccountSpamTrashLastMessageAt",
                properties: ["accountID", "inSpam", "inTrash", "lastMessageAt"]
            ),
        ]
        message.indexes = [
            NSFetchIndexDescription(
                name: "byAccountThreadDate",
                elements: [
                    NSFetchIndexElementDescription(
                        property: message.attributesByName["accountID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: message.attributesByName["threadID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: message.attributesByName["date"]!,
                        collationType: .binary
                    ),
                ]
            )
        ]
        let entities = [
            account,
            thread,
            message,
            messageContentEntity(),
            attachmentEntity(),
            legacySenderDecisionEntity(),
            snoozedItemEntity(),
            followUpReminderEntity(),
            draftEntity(),
            userActionEntity(),
            identityEntity(),
            metaEntity(),
            operationRecord,
            domainAvatarEntity(),
            contactIndexEntity(),
        ]
        model.entities = entities
        return model
    }

    private static func accountEntity() -> NSEntityDescription {
        entity("Account", [
            attr("accountID", defaultValue: ""),
            attr("email", defaultValue: ""),
            attr("displayName", optional: true),
            attr("avatarColor", optional: true),
            attr("position", .integer64AttributeType, defaultValue: Int64(0)),
            // Matches `upsertAccount`'s own behavior for a freshly inserted,
            // not-yet-activated account.
            attr("isActive", .booleanAttributeType, defaultValue: false),
            attr("historyID", optional: true),
            // Matches the literal `false` `upsertAccount` sets for every
            // newly inserted account.
            attr("needsFullSync", .booleanAttributeType, defaultValue: false),
        ], constraints: [["accountID"], ["email"]])
    }

    private static func threadEntity() -> NSEntityDescription {
        let entity = entity("Thread", [
            attr("accountID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            // Gmail's labels for this thread as of the newest committed read. The prediction fold
            // uses them only when per-message labels are unavailable.
            attr("confirmedLabels", optional: true),
            attr("subject", defaultValue: ""),
            attr("snippet", optional: true),
            attr("labels", optional: true),
            // Matches `insertLocalSentMessage`'s own `?? false` fallback for
            // a freshly inserted thread.
            attr("unread", .booleanAttributeType, defaultValue: false),
            attr("starred", .booleanAttributeType, defaultValue: false),
            attr("archived", .booleanAttributeType, defaultValue: false),
            // Retained solely to preserve compatibility with existing local
            // stores. No active mail projection reads or writes this value.
            attr("screener", .booleanAttributeType, defaultValue: false),
            attr("snoozedUntil", .dateAttributeType, optional: true),
            attr("lastMessageAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("historyID", optional: true),
            attr("updatedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("projectionVersion", .integer64AttributeType, defaultValue: Int64(0)),
            attr("mailboxMutationRevision", .integer64AttributeType, defaultValue: Int64(0)),
            attr("mailboxIndexVersion", .integer64AttributeType, defaultValue: Int64(0)),
            attr("inInbox", .booleanAttributeType, defaultValue: false),
            attr("inSent", .booleanAttributeType, defaultValue: false),
            attr("inDraft", .booleanAttributeType, defaultValue: false),
            attr("inSpam", .booleanAttributeType, defaultValue: false),
            attr("inTrash", .booleanAttributeType, defaultValue: false),
            attr("latestSenderName", optional: true),
            attr("latestSenderEmail", optional: true),
            attr("latestGmailMessageID", optional: true),
            attr("messageCount", .integer64AttributeType, defaultValue: Int64(0)),
            attr("participantNames", optional: true),
            attr("attachmentNames", optional: true),
            attr("aiCategory", optional: true),
            attr("followUp", .booleanAttributeType, defaultValue: false),
            attr("followUpDueAt", .dateAttributeType, optional: true),
        ], constraints: [["accountID", "threadID"]])

        return entity
    }

    private static func messageEntity() -> NSEntityDescription {
        entity("Message", [
            attr("accountID", defaultValue: ""),
            attr("gmailMessageID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            attr("rfcMessageID", optional: true),
            attr("inReplyTo", optional: true),
            attr("references", optional: true),
            attr("senderName", optional: true),
            attr("senderEmail", optional: true),
            attr("recipients", optional: true),
            attr("calendarInvite", optional: true),
            attr("date", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("labels", optional: true),
            attr("bodyPreview", optional: true),
        ], constraints: [["accountID", "gmailMessageID"]])
    }

    private static func messageContentEntity() -> NSEntityDescription {
        entity("MessageContent", [
            attr("accountID", defaultValue: ""),
            attr("gmailMessageID", defaultValue: ""),
            attr("bodyHTML", optional: true),
            attr("bodyText", optional: true),
            attr("sanitizedHTML", optional: true),
            attr("summaryText", optional: true),
            attr(
                "sourceRevision",
                .integer64AttributeType,
                defaultValue: Int64(0)
            ),
        ], constraints: [["accountID", "gmailMessageID"]])
    }

    private static func attachmentEntity() -> NSEntityDescription {
        entity("Attachment", [
            attr("accountID", defaultValue: ""),
            attr("gmailMessageID", defaultValue: ""),
            attr("attachmentID", defaultValue: ""),
            attr("filename", defaultValue: ""),
            attr("mimeType", defaultValue: ""),
            attr("sizeBytes", .integer64AttributeType, defaultValue: Int64(0)),
            attr("contentID", optional: true),
            // Legacy-only compatibility column. Remove with the next batched
            // model-version bump; deterministic cache lookup does not use it.
            attr("downloadedPath", optional: true),
            attr("inline", .booleanAttributeType, defaultValue: false),
        ], constraints: [["accountID", "gmailMessageID", "attachmentID"]])
    }

    /// Retained unchanged so older local stores open without a destructive
    /// Core Data migration. No active feature reads or writes this entity.
    private static func legacySenderDecisionEntity() -> NSEntityDescription {
        entity("SenderRule", [
            attr("accountID", defaultValue: ""),
            attr("pattern", defaultValue: ""),
            attr("action", defaultValue: ""),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "pattern"]])
    }

    private static func snoozedItemEntity() -> NSEntityDescription {
        let entity = entity("SnoozedItem", [
            attr("accountID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            attr("snoozedUntil", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "threadID"]])

        let bySnoozedUntil = NSFetchIndexDescription(
            name: "bySnoozedUntil",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["snoozedUntil"]!, collationType: .binary),
            ]
        )
        entity.indexes = [bySnoozedUntil]
        return entity
    }

    private static func followUpReminderEntity() -> NSEntityDescription {
        let entity = entity("FollowUpReminder", [
            attr("accountID", defaultValue: ""),
            attr("threadID", defaultValue: ""),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("dueAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("senderIdentity", defaultValue: ""),
        ], constraints: [["accountID", "threadID"]])
        entity.indexes = [
            NSFetchIndexDescription(
                name: "byAccountDueAt",
                elements: [
                    NSFetchIndexElementDescription(
                        property: entity.attributesByName["accountID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: entity.attributesByName["dueAt"]!,
                        collationType: .binary
                    ),
                ]
            )
        ]
        return entity
    }

    private static func draftEntity() -> NSEntityDescription {
        entity("Draft", [
            attr("draftID", defaultValue: ""),
            attr("accountID", defaultValue: ""),
            attr("mode", defaultValue: ""),
            attr("threadID", optional: true),
            attr("replyToRFCMessageID", optional: true),
            attr("gmailDraftID", optional: true),
            attr("toList", optional: true),
            attr("ccList", optional: true),
            attr("bccList", optional: true),
            attr("subject", defaultValue: ""),
            attr("bodyHTML", defaultValue: ""),
            attr("attachmentsJSON", optional: true),
            attr("syncState", defaultValue: ""),
            attr("pendingOperationRequestID", optional: true),
            attr("preDeleteSyncState", optional: true),
            // Added with a default so existing SQLite drafts migrate as
            // ordinary dirty drafts and can never be duplicated remotely.
            attr("requiresRemoteCreate", .booleanAttributeType, defaultValue: false),
            // Newly inserted drafts are live unless a Gmail deletion marks
            // them tombstoned during the normal draft lifecycle.
            attr("tombstoned", .booleanAttributeType, defaultValue: false),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("updatedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "draftID"]])
    }

    private static func userActionEntity() -> NSEntityDescription {
        let entity = entity("UserAction", [
            attr("actionID", defaultValue: ""),
            attr("accountID", defaultValue: ""),
            attr("kind", defaultValue: ""),
            // Matches the literal `"thread"` `enqueueAction` sets for every
            // newly inserted action — the only kind of target it supports today.
            attr("targetKind", defaultValue: "thread"),
            attr("targetID", defaultValue: ""),
            // Matches the literal `ActionStatus.pending` `enqueueAction` sets
            // for every newly inserted action.
            attr("status", defaultValue: ActionStatus.pending.rawValue),
            // Matches the literal `Int64(0)` `enqueueAction` sets for every
            // newly inserted action.
            attr("tryCount", .integer64AttributeType, defaultValue: Int64(0)),
            attr("lastError", optional: true),
            attr("executeAfter", .dateAttributeType, optional: true),
            attr("dedupeKey", defaultValue: ""),
            attr("operationRequestID", optional: true),
            attr("payload", optional: true),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("updatedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            // Per-account order of intents; the fold replays and the queue claims in this order.
            attr("sequence", .integer64AttributeType, defaultValue: Int64(0)),
            // True from Gmail accepting a mailbox action until a sync read that began after that
            // commits. Until then the action stays in the prediction fold, so a read that started
            // before Gmail applied the change cannot visibly undo it.
            attr("awaitingSyncEcho", .booleanAttributeType, defaultValue: false),
            // The sync-read epoch current when Gmail accepted the action (`beginSyncRead`).
            attr("acceptedEpoch", .integer64AttributeType, defaultValue: Int64(0)),
            // Transport failures while online. Offline waits and rate-limit retries do not count
            // toward `NativeActionQueue.maxTransportAttempts`.
            attr("transportFailures", .integer64AttributeType, defaultValue: Int64(0)),
        ], constraints: [["actionID"]])

        let byStatusExecuteAfter = NSFetchIndexDescription(
            name: "byStatusExecuteAfter",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["status"]!, collationType: .binary),
                NSFetchIndexElementDescription(property: entity.attributesByName["executeAfter"]!, collationType: .binary),
            ]
        )
        // The prediction fold reads every intent for one thread on each sync write.
        let byAccountTarget = NSFetchIndexDescription(
            name: "byAccountTarget",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                NSFetchIndexElementDescription(property: entity.attributesByName["targetID"]!, collationType: .binary),
            ]
        )
        let byAccountSequence = NSFetchIndexDescription(
            name: "byAccountSequence",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                NSFetchIndexElementDescription(property: entity.attributesByName["sequence"]!, collationType: .binary),
            ]
        )
        entity.indexes = [byStatusExecuteAfter, byAccountTarget, byAccountSequence]
        return entity
    }

    private static func mailOperationRecordEntity() -> NSEntityDescription {
        let entity = entity("MailOperationRecord", [
            attr("accountID", defaultValue: ""),
            attr("requestID", defaultValue: ""),
            attr("operationID", defaultValue: ""),
            attr("inputFingerprint", defaultValue: ""),
            attr("state", defaultValue: "inProgress"),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("completedAt", .dateAttributeType, optional: true),
            attr("envelopeData", .binaryDataAttributeType, optional: true),
            attr("accountHash", defaultValue: ""),
            attr("resourceHashesData", .binaryDataAttributeType, defaultValue: Data()),
            attr("actorKind", defaultValue: ""),
            attr("actorSessionHash", optional: true),
            attr("risk", defaultValue: ""),
            attr("approvalOutcome", defaultValue: "notEvaluated"),
            attr("resultCode", defaultValue: ""),
            attr("durationMilliseconds", .integer64AttributeType, defaultValue: Int64(0)),
        ], constraints: [["accountID", "requestID"]])

        return entity
    }

    private static func identityEntity() -> NSEntityDescription {
        entity("Identity", [
            attr("accountID", defaultValue: ""),
            attr("email", defaultValue: ""),
            attr("displayName", optional: true),
            attr("replyToAddress", optional: true),
            attr("signatureHTML", optional: true),
            // Matches `setIdentitySignature`'s own `?? false` fallback for a
            // freshly inserted identity.
            attr("isPrimary", .booleanAttributeType, defaultValue: false),
        ], constraints: [["accountID", "email"]])
    }

    private static func metaEntity() -> NSEntityDescription {
        entity("Meta", [
            attr("accountID", defaultValue: ""),
            attr("key", defaultValue: ""),
            attr("value", defaultValue: ""),
        ], constraints: [["accountID", "key"]])
    }

    private static func domainAvatarEntity() -> NSEntityDescription {
        let entity = entity("DomainAvatar", [
            attr("domain", defaultValue: ""),
            attr("imageData", .binaryDataAttributeType, optional: true),
            attr("fetchedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["domain"]])

        let byDomain = NSFetchIndexDescription(
            name: "byDomain",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["domain"]!, collationType: .binary),
            ]
        )
        entity.indexes = [byDomain]
        return entity
    }

    private static func contactIndexEntity() -> NSEntityDescription {
        let entity = entity("ContactIndex", [
            attr("accountID", defaultValue: ""),
            attr("email", defaultValue: ""),
            attr("normalizedEmail", defaultValue: ""),
            attr("displayName", optional: true),
            attr("normalizedName", defaultValue: ""),
            attr("firstSeenAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("nameSeenAt", .dateAttributeType, optional: true),
            attr("lastSeenAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "email"]])
        entity.indexes = [
            NSFetchIndexDescription(
                name: "byAccountContactEmail",
                elements: [
                    NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                    NSFetchIndexElementDescription(property: entity.attributesByName["normalizedEmail"]!, collationType: .binary),
                ]
            ),
            NSFetchIndexDescription(
                name: "byAccountContactName",
                elements: [
                    NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                    NSFetchIndexElementDescription(property: entity.attributesByName["normalizedName"]!, collationType: .binary),
                ]
            ),
        ]
        return entity
    }

    private static func entity(
        _ name: String,
        _ properties: [NSPropertyDescription],
        constraints: [[String]] = []
    ) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = "NSManagedObject"
        entity.properties = properties
        entity.uniquenessConstraints = constraints
        return entity
    }

    private static func attr(
        _ name: String,
        _ type: NSAttributeType = .stringAttributeType,
        optional: Bool = false,
        defaultValue: Any? = nil
    ) -> NSAttributeDescription {
        let attr = NSAttributeDescription()
        attr.name = name
        attr.attributeType = type
        attr.isOptional = optional
        attr.defaultValue = defaultValue
        return attr
    }
}

/// One sync page's existing rows, fetched up front so the write loop issues a handful of `IN`
/// fetches per page instead of one per thread, message, content row, and attachment set.
private struct SyncedPageRows {
    var threads: [String: NSManagedObject]
    var messages: [String: NSManagedObject]
    var contents: [String: NSManagedObject]
    var attachments: [String: [NSManagedObject]]

    init(accountID: String, snapshots: [MailSyncThreadSnapshot], in context: NSManagedObjectContext) throws {
        let threadIDs = Array(Set(snapshots.map(\.threadID)))
        let messageIDs = Array(Set(snapshots.flatMap { $0.messages.map(\.gmailMessageID) }))
        threads = try Self.rows("Thread", keyedBy: "threadID", NSPredicate(
            format: "accountID == %@ AND threadID IN %@", accountID, threadIDs
        ), in: context)
        messages = try Self.rows("Message", keyedBy: "gmailMessageID", NSPredicate(
            format: "accountID == %@ AND (threadID IN %@ OR gmailMessageID IN %@)", accountID, threadIDs, messageIDs
        ), in: context)
        contents = try Self.rows("MessageContent", keyedBy: "gmailMessageID", NSPredicate(
            format: "accountID == %@ AND gmailMessageID IN %@", accountID, messageIDs
        ), in: context)
        let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
        attachmentRequest.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID IN %@", accountID, messageIDs
        )
        attachments = Dictionary(grouping: try context.fetch(attachmentRequest)) {
            $0.value(forKey: "gmailMessageID") as? String ?? ""
        }
    }

    private static func rows(
        _ entityName: String,
        keyedBy key: String,
        _ predicate: NSPredicate,
        in context: NSManagedObjectContext
    ) throws -> [String: NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = predicate
        return try context.fetch(request).reduce(into: [:]) { $0[$1.value(forKey: key) as? String ?? ""] = $1 }
    }
}

extension NSManagedObject {
    /// Sets `value` only when it differs from the stored one. Core Data marks an object updated
    /// (so the context saves and posts it) even when the new value equals the old one.
    /// - Returns: Whether the value changed.
    @discardableResult
    func setIfChanged(_ value: Any?, forKey key: String) -> Bool {
        guard (self.value(forKey: key) as? NSObject) != (value as? NSObject) else { return false }
        setValue(value, forKey: key)
        return true
    }
}
