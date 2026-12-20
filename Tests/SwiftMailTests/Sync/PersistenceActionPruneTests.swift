// SPDX-License-Identifier: MIT
//
// Executable tests for pruning finished `UserAction` rows. Every mailbox action leaves a row, and
// nothing deleted them, so the table (and every fold and status fetch over it) grew for the life
// of the install. Only rows that can no longer matter may go: finished (completed, failed, or
// cancelled), no longer awaiting a sync echo, and a week old. A row awaiting its echo is still in
// the prediction fold; deleting it would let a stale sync read undo the user's change.

import CoreData
import Foundation
import Testing
@testable import SwiftMail

@Suite(.serialized)
struct PersistenceActionPruneTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let cutoff = now.addingTimeInterval(-7 * 86_400)
    private static let statuses: [ActionStatus] = [.pending, .running, .retrying, .completed, .failedPermanent, .cancelled]
    private static let terminal: Set<ActionStatus> = [.completed, .failedPermanent, .cancelled]

    private struct Row: Hashable {
        let accountID: String
        let status: ActionStatus
        let awaitingSyncEcho: Bool
        let isOld: Bool

        var actionID: String { "\(accountID)-\(status.rawValue)-\(awaitingSyncEcho)-\(isOld)" }
        var isPrunable: Bool { PersistenceActionPruneTests.terminal.contains(status) && !awaitingSyncEcho && isOld }
    }

    private static func matrix(accountID: String) -> [Row] {
        statuses.flatMap { status in
            [false, true].flatMap { echo in
                [false, true].map { Row(accountID: accountID, status: status, awaitingSyncEcho: echo, isOld: $0) }
            }
        }
    }

    private func seed(_ rows: [Row], into controller: MailPersistenceController) throws {
        let context = controller.newBackgroundContext()
        try context.performAndWait {
            for row in rows {
                let action = NSEntityDescription.insertNewObject(forEntityName: "UserAction", into: context)
                // Eight days old, or six: either side of the seven-day window.
                let updatedAt = Self.now.addingTimeInterval((row.isOld ? -8 : -6) * 86_400)
                action.setValue(row.actionID, forKey: "actionID")
                action.setValue(row.accountID, forKey: "accountID")
                action.setValue(NativeActionKind.archive.rawValue, forKey: "kind")
                action.setValue("thread-\(row.actionID)", forKey: "targetID")
                action.setValue(row.status.rawValue, forKey: "status")
                action.setValue(row.awaitingSyncEcho, forKey: "awaitingSyncEcho")
                action.setValue("archive:thread", forKey: "dedupeKey")
                action.setValue(updatedAt, forKey: "createdAt")
                action.setValue(updatedAt, forKey: "updatedAt")
            }
            try context.save()
        }
    }

    private func storedActionIDs(_ controller: MailPersistenceController) throws -> Set<String> {
        let context = controller.newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "UserAction")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["actionID"]
            return Set(try context.fetch(request).compactMap { $0["actionID"] as? String })
        }
    }

    private func sqliteController() throws -> (MailPersistenceController, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftmail-action-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try MailPersistenceController(storeURL: directory.appendingPathComponent("mail.sqlite")), directory)
    }

    /// Production stores are SQLite, where the prune is a batch delete.
    @Test func deletesOnlyOldFinishedRowsNoLongerAwaitingAnEcho() throws {
        let (controller, directory) = try sqliteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rows = Self.matrix(accountID: "account-a") + Self.matrix(accountID: "account-b")
        try seed(rows, into: controller)

        let deleted = try controller.pruneFinishedUserActions(accountID: "account-a", olderThan: Self.cutoff)

        let expected = Set(rows.filter { !($0.accountID == "account-a" && $0.isPrunable) }.map(\.actionID))
        #expect(deleted == 3)
        #expect(try storedActionIDs(controller) == expected)
        // Every awaiting-echo row survives, whatever its status and age.
        #expect(expected.isSuperset(of: rows.filter(\.awaitingSyncEcho).map(\.actionID)))
        // The other account keeps its old finished rows.
        #expect(expected.isSuperset(of: Self.matrix(accountID: "account-b").map(\.actionID)))
    }

    @Test func inMemoryStoreAppliesTheSameRule() throws {
        let controller = try MailPersistenceController(inMemory: true)
        let rows = Self.matrix(accountID: "account-a")
        try seed(rows, into: controller)

        #expect(try controller.pruneFinishedUserActions(accountID: "account-a", olderThan: Self.cutoff) == 3)
        #expect(try storedActionIDs(controller) == Set(rows.filter { !$0.isPrunable }.map(\.actionID)))
    }

    /// Maintenance can run again before anything new finishes; the second pass deletes nothing.
    @Test func pruningTwiceMatchesPruningOnce() throws {
        let (controller, directory) = try sqliteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        try seed(Self.matrix(accountID: "account-a"), into: controller)

        #expect(try controller.pruneFinishedUserActions(accountID: "account-a", olderThan: Self.cutoff) == 3)
        let afterFirst = try storedActionIDs(controller)
        #expect(try controller.pruneFinishedUserActions(accountID: "account-a", olderThan: Self.cutoff) == 0)
        #expect(try storedActionIDs(controller) == afterFirst)
    }

    /// Readers on other contexts must not keep serving a row the batch delete removed.
    @Test func prunedRowsDisappearFromStatusReads() throws {
        let (controller, directory) = try sqliteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        let row = Row(accountID: "account-a", status: .completed, awaitingSyncEcho: false, isOld: true)
        try seed([row], into: controller)
        #expect(try controller.latestActionStatus(accountID: "account-a", kind: .archive, targetID: "thread-\(row.actionID)") == .completed)

        try controller.pruneFinishedUserActions(accountID: "account-a", olderThan: Self.cutoff)

        #expect(try controller.latestActionStatus(accountID: "account-a", kind: .archive, targetID: "thread-\(row.actionID)") == nil)
    }

    /// The daily maintenance pass is what runs the prune in the app, with a seven-day window.
    @Test func backgroundMaintenancePrunesEachAccountsWeekOldFinishedRows() async throws {
        let (controller, directory) = try sqliteController()
        defer { try? FileManager.default.removeItem(at: directory) }
        for id in ["account-a", "account-b"] {
            try controller.upsertAccount(
                Account(id: id, email: "\(id)@example.com", displayName: nil, avatarColor: "gray"),
                makeActive: id == "account-a"
            )
        }
        let rows = Self.matrix(accountID: "account-a") + Self.matrix(accountID: "account-b")
        try seed(rows, into: controller)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("swiftmail-prune-cache-\(UUID().uuidString)")
        let downloads = FileManager.default.temporaryDirectory.appendingPathComponent("swiftmail-prune-downloads-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.removeItem(at: downloads)
        }
        let engine = NativeSwiftMailEngine(
            persistence: controller,
            gmailServiceFactory: { _ in RecordingSyncService(rawThreads: [:]) },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads),
            now: { Self.now }
        )

        await engine.performBackgroundMaintenance()

        #expect(try storedActionIDs(controller) == Set(rows.filter { !$0.isPrunable }.map(\.actionID)))
    }
}
