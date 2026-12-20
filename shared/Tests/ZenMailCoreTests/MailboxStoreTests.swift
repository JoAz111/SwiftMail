import Foundation
import Testing
@testable import ZenMailCore

@Suite("Companion mailbox store")
struct MailboxStoreTests {
    @Test("Cached inbox is readable immediately without a refresh gate")
    @MainActor
    func cachedInboxIsImmediate() {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let store = MailboxStore(
            service: TestMailboxService(snapshot: snapshot),
            initialSnapshot: snapshot
        )

        #expect(store.inboxThreads == snapshot.inboxThreads)
        #expect(store.inboxCount == 11)
        #expect(store.revision == snapshot.revision)
        #expect(store.priorityThreads.map(\.id.providerID) == [
            "atlas-team-visit",
            "approve-launch",
            "westside-practice",
        ])
        #expect(store.urgentThreads == store.priorityThreads)
        #expect(store.refreshErrorMessage == nil)
    }

    @Test("Split projections are mutually exclusive and ordered for display")
    @MainActor
    func splitInboxProjections() {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let store = MailboxStore(
            service: TestMailboxService(snapshot: snapshot),
            initialSnapshot: snapshot
        )

        #expect(InboxSplit.allCases == [
            .priority,
            .personal,
            .transactions,
            .newsletters,
            .promotions,
            .notifications,
            .other,
            .all,
        ])
        #expect(store.threads(in: .all) == snapshot.inboxThreads)
        #expect(store.count(in: .all) == snapshot.inboxThreads.count)
        #expect(store.threads(in: .priority).map(\.id.providerID) == [
            "atlas-team-visit",
            "approve-launch",
            "westside-practice",
        ])

        for (category, split) in zip(
            MailCategory.allCases,
            InboxSplit.allCases.dropLast()
        ) {
            #expect(split.rawValue == category.rawValue)
            #expect(store.count(in: split) > 0)
            #expect(
                store.threads(in: split).allSatisfy {
                    $0.category == category
                }
            )
        }
    }

    @Test("Done disappears immediately and undo restores the prior position")
    @MainActor
    func doneAndUndoAreImmediate() async throws {
        let threads = PreviewMailboxFixtures.inbox
        let service = TestMailboxService(
            snapshot: .init(inboxThreads: threads)
        )
        let store = MailboxStore(service: service, initialThreads: threads)
        let target = try #require(threads.first)

        let doneTask = store.markDone(target.id)

        #expect(store.inboxThreads.map(\.id) == Array(threads.dropFirst()).map(\.id))

        let undoTask = store.undoLastAction()

        #expect(store.inboxThreads == threads)

        await doneTask?.value
        await undoTask?.value
        #expect(await service.actions() == [
            .done(threadID: target.id),
            .restoreInbox(threadID: target.id),
        ])
    }

    @Test("Trash disappears immediately and undo uses untrash intent")
    @MainActor
    func trashAndUndoAreImmediate() async throws {
        let threads = PreviewMailboxFixtures.inbox
        let service = TestMailboxService(
            snapshot: .init(inboxThreads: threads)
        )
        let store = MailboxStore(service: service, initialThreads: threads)
        let target = try #require(threads.first)

        let trashTask = store.markTrash(target.id)
        #expect(!store.inboxThreads.contains(target))

        let undoTask = store.undoLastAction()
        #expect(store.inboxThreads == threads)

        await trashTask?.value
        await undoTask?.value
        #expect(await service.actions() == [
            .trash(threadID: target.id),
            .restoreTrash(threadID: target.id),
        ])
    }

    @Test("Later moves immediately into the Later projection")
    @MainActor
    func laterIsImmediate() async throws {
        let threads = PreviewMailboxFixtures.inbox
        let service = TestMailboxService(
            snapshot: .init(inboxThreads: threads)
        )
        let store = MailboxStore(service: service, initialThreads: threads)
        let target = try #require(threads.first)
        let until = Date(timeIntervalSince1970: 1_785_312_000)

        let task = store.markLater(target.id, until: until)

        #expect(!store.inboxThreads.contains(target))
        #expect(store.laterThreads == [target])

        await task?.value
        #expect(await service.actions() == [
            .later(threadID: target.id, until: until),
        ])
    }

    @Test("Reply state is immediate and blank replies are rejected")
    @MainActor
    func replyIsImmediate() async throws {
        let threads = PreviewMailboxFixtures.inbox
        let service = TestMailboxService(
            snapshot: .init(inboxThreads: threads)
        )
        let store = MailboxStore(service: service, initialThreads: threads)
        let target = try #require(threads.first)

        #expect(store.sendReply("   ", to: target.id) == nil)

        let task = store.sendReply("  Thursday works.  ", to: target.id)

        #expect(store.sentReplyThreadIDs.contains(target.id))

        await task?.value
        #expect(await service.actions() == [
            .reply(threadID: target.id, body: "Thursday works."),
        ])
    }

    @Test("Compose validates locally and enters the serialized send path")
    @MainActor
    func composeUsesProviderBoundary() async {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let service = TestMailboxService(snapshot: snapshot)
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )

        #expect(
            store.sendMessage(
                to: [],
                subject: "Hello",
                body: "Body"
            ) == nil
        )
        #expect(
            store.sendMessage(
                to: ["dana@example.com"],
                subject: "Hello",
                body: "   "
            ) == nil
        )

        let task = store.sendMessage(
            to: [" dana@example.com "],
            subject: " Austin visit ",
            body: " Thursday works. "
        )
        await task?.value

        #expect(await service.actions() == [
            .compose(
                recipients: ["dana@example.com"],
                subject: "Austin visit",
                body: "Thursday works."
            ),
        ])
    }

    @Test("A failed refresh preserves the readable cached inbox")
    @MainActor
    func failedRefreshPreservesCache() async {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let service = TestMailboxService(
            snapshot: .init(inboxThreads: []),
            fetchError: TestError.offline
        )
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )

        await store.refresh()

        #expect(store.inboxThreads == snapshot.inboxThreads)
        #expect(store.inboxCount == snapshot.totalCount)
        #expect(store.refreshErrorMessage == TestError.offline.localizedDescription)
    }

    @Test("A failed optimistic action rolls visible state and count back")
    @MainActor
    func failedDoneRollsBack() async throws {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let service = TestMailboxService(
            snapshot: snapshot,
            actionError: TestError.offline
        )
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )
        let target = try #require(snapshot.inboxThreads.first)

        let task = store.markDone(target.id)
        #expect(!store.inboxThreads.contains(target))
        #expect(store.inboxCount == 10)

        await task?.value

        #expect(store.inboxThreads == snapshot.inboxThreads)
        #expect(store.inboxCount == 11)
        #expect(store.actionErrorMessage == TestError.offline.localizedDescription)
    }

    @Test("A failed Later action removes the optimistic Later projection")
    @MainActor
    func failedLaterRollsBackEveryVisibleProjection() async throws {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let service = TestMailboxService(
            snapshot: snapshot,
            actionError: TestError.offline
        )
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )
        let target = try #require(snapshot.inboxThreads.first)

        let task = store.markLater(target.id)
        #expect(!store.inboxThreads.contains(target))
        #expect(store.laterThreads == [target])

        await task?.value

        #expect(store.inboxThreads == snapshot.inboxThreads)
        #expect(store.laterThreads.isEmpty)
        #expect(store.inboxCount == snapshot.totalCount)
        #expect(store.actionErrorMessage == TestError.offline.localizedDescription)
    }

    @Test("A failed Undo reconciles to the provider-authoritative inbox")
    @MainActor
    func failedUndoReconcilesInbox() async throws {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let target = try #require(snapshot.inboxThreads.first)
        let service = UndoRestoreFailureService(snapshot: snapshot)
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )

        let doneTask = store.markDone(target.id)
        await doneTask?.value
        #expect(!store.inboxThreads.contains(target))

        let undoTask = store.undoLastAction()
        #expect(store.inboxThreads.contains(target))

        await undoTask?.value

        #expect(!store.inboxThreads.contains(target))
        #expect(store.inboxCount == snapshot.totalCount - 1)
        #expect(
            store.actionErrorMessage
                == TestError.restoreRejected.localizedDescription
        )
    }

    @Test("Bundle archive removes its bounded projection and undo restores it")
    @MainActor
    func bundleArchiveAndUndo() async throws {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let service = TestMailboxService(snapshot: snapshot)
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )
        let bundle = try #require(snapshot.lowAttentionBundle)

        let archiveTask = store.archiveLowAttentionBundle()

        #expect(store.inboxThreads == [
            PreviewMailboxFixtures.westsidePractice,
            PreviewMailboxFixtures.danaAustin,
            PreviewMailboxFixtures.mayaApproval,
            PreviewMailboxFixtures.jordanDinner,
            PreviewMailboxFixtures.cedarCourtyard,
        ])
        #expect(store.inboxCount == 5)
        #expect(store.lowAttentionBundle == nil)

        let undoTask = store.undoLastAction()

        #expect(store.inboxThreads == snapshot.inboxThreads)
        #expect(store.inboxCount == 11)
        #expect(store.lowAttentionBundle == bundle)

        await archiveTask?.value
        await undoTask?.value
        #expect(await service.actions() == [
            .archiveLowAttentionBundle(bundleID: bundle.id),
            .restoreLowAttentionBundle(bundleID: bundle.id),
        ])
    }

    @Test("An accepted Watch operation preserves its UUID and applies once")
    @MainActor
    func acceptedOperationIsIdempotent() async throws {
        let snapshot = PreviewMailboxFixtures.inboxSnapshot
        let service = TestMailboxService(snapshot: snapshot)
        let store = MailboxStore(
            service: service,
            initialSnapshot: snapshot
        )
        let target = try #require(snapshot.inboxThreads.first)
        let operationID = try #require(
            UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        )
        let operation = MailOperation(
            id: operationID,
            accountID: snapshot.accountID,
            createdAt: Date(timeIntervalSince1970: 1_785_229_200),
            action: .done(threadID: target.id)
        )

        let firstTask = store.accept(operation)
        let duplicateTask = store.accept(operation)

        #expect(firstTask != nil)
        #expect(duplicateTask == nil)
        #expect(!store.inboxThreads.contains(target))

        await firstTask?.value
        #expect(await service.operations().map(\.id) == [operationID])
    }
}

private actor TestMailboxService: MailboxServing {
    private let snapshot: MailboxSnapshot
    private let fetchError: TestError?
    private let actionError: TestError?
    private var recordedOperations: [MailOperation] = []

    init(
        snapshot: MailboxSnapshot,
        fetchError: TestError? = nil,
        actionError: TestError? = nil
    ) {
        self.snapshot = snapshot
        self.fetchError = fetchError
        self.actionError = actionError
    }

    func fetchInbox() async throws -> MailboxSnapshot {
        if let fetchError {
            throw fetchError
        }
        return snapshot
    }

    func perform(_ operation: MailOperation) async throws {
        recordedOperations.append(operation)
        if let actionError {
            throw actionError
        }
    }

    func actions() -> [MailAction] {
        recordedOperations.map(\.action)
    }

    func operations() -> [MailOperation] {
        recordedOperations
    }
}

private actor UndoRestoreFailureService: MailboxServing {
    private var snapshot: MailboxSnapshot

    init(snapshot: MailboxSnapshot) {
        self.snapshot = snapshot
    }

    func fetchInbox() async throws -> MailboxSnapshot {
        snapshot
    }

    func perform(_ operation: MailOperation) async throws {
        switch operation.action {
        case let .done(threadID):
            let remaining = snapshot.inboxThreads.filter {
                $0.id != threadID
            }
            snapshot = MailboxSnapshot(
                accountID: snapshot.accountID,
                inboxThreads: remaining,
                fetchedAt: .now,
                revision: snapshot.revision + 1,
                totalCount: max(0, snapshot.totalCount - 1),
                nextPageToken: snapshot.nextPageToken,
                lowAttentionBundle: snapshot.lowAttentionBundle
            )

        case .restoreInbox:
            throw TestError.restoreRejected

        default:
            break
        }
    }
}

private enum TestError: LocalizedError {
    case offline
    case restoreRejected

    var errorDescription: String? {
        switch self {
        case .offline:
            "You appear to be offline."
        case .restoreRejected:
            "Gmail could not restore this message."
        }
    }
}
