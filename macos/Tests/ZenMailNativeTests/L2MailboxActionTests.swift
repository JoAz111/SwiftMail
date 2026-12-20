// SPDX-License-Identifier: MIT
//
// This file contains executable tests for L2 Mailbox Action Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct L2MailboxActionTests {
    @Test func queueUsesThreadLevelContractsAndKeepsCompletedReceipts() async throws {
        let cases: [(NativeActionKind, L2ThreadActionService.Call)] = [
            (.trash, .trash("thread")),
            (.untrash, .untrash("thread")),
            (.markSpam, .modify("thread", ["SPAM"], ["INBOX", "TRASH"])),
            (.unmarkSpam, .modify("thread", ["INBOX"], ["SPAM", "TRASH"])),
            (.star, .modify("thread", ["STARRED"], [])),
            (.unstar, .modify("thread", [], ["STARRED"])),
        ]

        for (kind, expectedCall) in cases {
            let persistence = try MailPersistenceController(inMemory: true)
            let account = l2Account("account")
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(l2Snapshot(accountID: account.id, threadID: "thread"))
            let service = L2ThreadActionService()
            let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })

            let receipt = try await queue.enqueueAndRun(
                kind: kind,
                targetID: "thread",
                dedupeKey: "\(kind.rawValue):thread",
                payload: .init(threadID: "thread", messageIDs: ["message"], until: nil),
                account: account,
                requestID: UUID()
            )

            if kind == .untrash {
                #expect(await service.calls == [
                    .untrash("thread"), .modify("thread", ["INBOX"], ["SPAM"]),
                ])
            } else {
                #expect(await service.calls == [expectedCall])
            }
            #expect(receipt.status == .completed)
            #expect(try persistence.userAction(accountID: account.id, actionID: receipt.actionID)?.status == .completed)
        }
    }

    @Test func labelMutationsPreserveUnrelatedLabelsAndAreAccountScoped() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = l2Account("a")
        let accountB = l2Account("b")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        try persistence.upsertSyncedThread(l2Snapshot(accountID: accountA.id, threadID: "shared", labels: ["INBOX", "STARRED", "CATEGORY_PERSONAL"]))
        try persistence.upsertSyncedThread(l2Snapshot(accountID: accountB.id, threadID: "shared", labels: ["INBOX", "IMPORTANT"]))

        #expect(try l2Stage(persistence, accountA.id, .markSpam, threadID: "shared")?.didChangeThread == true)
        #expect(try persistence.threadProjection(accountID: accountA.id, mailbox: .spam).map(\.id) == ["shared"])
        #expect(try persistence.threadLabels(accountID: accountA.id, threadID: "shared") == ["CATEGORY_PERSONAL", "SPAM", "STARRED"])
        #expect(try persistence.threadLabels(accountID: accountB.id, threadID: "shared") == ["IMPORTANT", "INBOX"])

        #expect(try l2Stage(persistence, accountA.id, .trash, threadID: "shared")?.didChangeThread == true)
        #expect(try persistence.threadLabels(accountID: accountA.id, threadID: "shared") == ["CATEGORY_PERSONAL", "STARRED", "TRASH"])
        #expect(try persistence.threadProjection(accountID: accountA.id, mailbox: .trash).map(\.id) == ["shared"])
        #expect(try persistence.threadProjection(accountID: accountA.id, mailbox: .spam).isEmpty)

        #expect(try l2Stage(persistence, accountA.id, .markSpam, threadID: "shared")?.didChangeThread == true)
        #expect(try persistence.threadLabels(accountID: accountA.id, threadID: "shared") == ["CATEGORY_PERSONAL", "SPAM", "STARRED"])
        #expect(try persistence.threadProjection(accountID: accountA.id, mailbox: .trash).isEmpty)

        #expect(try l2Stage(persistence, accountA.id, .unmarkSpam, threadID: "shared")?.didChangeThread == true)
        #expect(try persistence.threadLabels(accountID: accountA.id, threadID: "shared") == ["CATEGORY_PERSONAL", "INBOX", "STARRED"])
    }

    @Test func starringPreservesUnrelatedLabelsAndIsIdempotent() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = l2Account("a")
        let accountB = l2Account("b")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: accountA.id,
            threadID: "shared",
            labels: ["INBOX", "CATEGORY_PERSONAL"]
        ))
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: accountB.id,
            threadID: "shared",
            labels: ["INBOX"]
        ))

        let starred = try l2Stage(persistence, accountA.id, .star, threadID: "shared")
        #expect(starred?.didChangeThread == true)
        #expect(try persistence.threadLabels(accountID: accountA.id, threadID: "shared") == [
            "CATEGORY_PERSONAL", "INBOX", "STARRED",
        ])
        #expect(try persistence.threadProjection(accountID: accountA.id, mailbox: .starred).map(\.id) == ["shared"])
        #expect(try l2Stage(persistence, accountA.id, .star, threadID: "shared")?.didChangeThread == false)
        #expect(try persistence.threadLabels(accountID: accountB.id, threadID: "shared") == ["INBOX"])
    }

    @Test func customLabelMutationsAreIdempotentAccountScopedAndUseThreadModify() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = l2Account("a")
        let accountB = l2Account("b")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: accountA.id, threadID: "shared", labels: ["INBOX"]
        ))
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: accountB.id, threadID: "shared", labels: ["INBOX"]
        ))

        let applyRequest = UUID()
        let applied = try l2Stage(
            persistence, accountA.id, .applyLabel, threadID: "shared", labelID: "Label_1", requestID: applyRequest
        )
        #expect(applied?.didChangeThread == true)
        #expect(try l2Stage(
            persistence, accountA.id, .applyLabel, threadID: "shared", labelID: "Label_1"
        )?.didChangeThread == false)
        #expect(try persistence.threadLabels(accountID: accountA.id, threadID: "shared")
            == ["INBOX", "Label_1"])
        #expect(try persistence.threadLabels(accountID: accountB.id, threadID: "shared") == ["INBOX"])

        let service = L2ThreadActionService()
        let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
        _ = try await queue.enqueueAndRun(
            kind: .applyLabel,
            targetID: "shared",
            dedupeKey: "applyLabel:shared:Label_1",
            payload: .init(
                threadID: "shared", messageIDs: ["message"], until: nil,
                labelID: "Label_1"
            ),
            account: accountA,
            requestID: applyRequest
        )
        _ = try await queue.enqueueAndRun(
            kind: .removeLabel,
            targetID: "shared",
            dedupeKey: "removeLabel:shared:Label_1",
            payload: .init(
                threadID: "shared", messageIDs: ["message"], until: nil,
                labelID: "Label_1"
            ),
            account: accountA,
            requestID: UUID()
        )

        #expect(await service.calls == [
            .modify("shared", ["Label_1"], []),
            .modify("shared", [], ["Label_1"]),
        ])
    }

    @Test func starringRoutesThroughTheCatalogAndReplaysWithoutAnotherGmailCall() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = l2Account("account")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id,
            threadID: "thread",
            labels: ["INBOX"]
        ))
        let service = L2ThreadActionService()
        let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
        let executor = MailOperationExecutor(
            engine: NativeZenMailEngine(persistence: persistence, actionQueue: queue),
            persistence: persistence,
            approvalStore: RequestScopedMailOperationApprovalStore(),
            auditHasher: L2AuditHasher()
        )
        let requestID = UUID()
        let context = MailOperationContext(
            accountID: account.id,
            requestID: requestID,
            actor: .user,
            grantedScope: .thread(accountID: account.id, threadID: "thread")
        )
        let input = try JSONEncoder().encode(ThreadOperationInput(schemaVersion: 1, threadID: "thread"))

        let first = await executor.execute(id: "starThread", input: input, context: context)
        let replay = await executor.execute(id: "starThread", input: input, context: context)

        #expect(first == replay)
        #expect(first.outcome == .success(
            outputSchema: .init(name: "starThread.output", version: 1),
            output: .mailboxMutation(disposition: .completed)
        ))
        #expect(await service.calls == [.modify("thread", ["STARRED"], [])])
        #expect(try persistence.threadProjection(
            accountID: account.id,
            threadID: "thread"
        )?.isStarred == true)
    }

    @Test func customLabelsRouteThroughStableOperationsAndReplayWithoutDuplicateModify() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = l2Account("account")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id, threadID: "thread", labels: ["INBOX"]
        ))
        let service = L2ThreadActionService()
        let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
        let executor = MailOperationExecutor(
            engine: NativeZenMailEngine(persistence: persistence, actionQueue: queue),
            persistence: persistence,
            approvalStore: RequestScopedMailOperationApprovalStore(),
            auditHasher: L2AuditHasher()
        )
        let input = try JSONEncoder().encode(LabelThreadInput(
            schemaVersion: 1,
            threadID: "thread",
            labelID: "Label_1"
        ))
        let requestID = UUID()
        let context = MailOperationContext(
            accountID: account.id,
            requestID: requestID,
            actor: .user,
            grantedScope: .thread(accountID: account.id, threadID: "thread")
        )

        let first = await executor.execute(id: "applyLabel", input: input, context: context)
        let replay = await executor.execute(id: "applyLabel", input: input, context: context)

        #expect(first == replay)
        #expect(first.outcome == .success(
            outputSchema: .init(name: "applyLabel.output", version: 1),
            output: .mailboxMutation(disposition: .completed)
        ))
        #expect(await service.calls == [.modify("thread", ["Label_1"], [])])
        #expect(try persistence.threadLabels(accountID: account.id, threadID: "thread")
            == ["INBOX", "Label_1"])
    }

    @Test func authoritativeSyncAdvancesRevisionOnlyWhenLabelsChange() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = l2Account("account")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id, threadID: "thread", labels: ["INBOX"]
        ))
        #expect(try persistence.threadMailboxMutationRevision(
            accountID: account.id, threadID: "thread"
        ) == 1)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id, threadID: "thread", labels: ["INBOX"]
        ))
        #expect(try persistence.threadMailboxMutationRevision(
            accountID: account.id, threadID: "thread"
        ) == 1)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id, threadID: "thread", labels: ["SPAM"]
        ))
        #expect(try persistence.threadMailboxMutationRevision(
            accountID: account.id, threadID: "thread"
        ) == 2)
    }

    @Test func localSentInsertAndMailboxMutationSerializeLabelsAndRevisions() throws {
        let sentReadLabels = DispatchSemaphore(value: 0)
        let releaseSentWrite = DispatchSemaphore(value: 0)
        let spamStarted = DispatchSemaphore(value: 0)
        let work = DispatchGroup()
        let errors = L2ErrorRecorder()
        let persistence = try MailPersistenceController(
            inMemory: true,
            localSentLabelReadObserver: {
                sentReadLabels.signal()
                releaseSentWrite.wait()
            }
        )
        let account = l2Account("account")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id, threadID: "thread", labels: ["INBOX"]
        ))

        work.enter()
        DispatchQueue.global().async {
            defer { work.leave() }
            do {
                try persistence.insertLocalSentMessage(
                    accountID: account.id,
                    result: l2SentResult(threadID: "thread"),
                    recipients: [],
                    references: []
                )
            } catch {
                errors.record(error)
            }
        }
        guard sentReadLabels.wait(timeout: .now() + 2) == .success else {
            releaseSentWrite.signal()
            Issue.record("Local sent insert did not reach the deterministic label-read gate")
            return
        }

        work.enter()
        DispatchQueue.global().async {
            defer { work.leave() }
            spamStarted.signal()
            do {
                _ = try l2Stage(persistence, account.id, .markSpam)
            } catch {
                errors.record(error)
            }
        }
        #expect(spamStarted.wait(timeout: .now() + 2) == .success)
        releaseSentWrite.signal()
        #expect(work.wait(timeout: .now() + 5) == .success)
        try errors.throwIfRecorded()

        #expect(try persistence.threadLabels(
            accountID: account.id, threadID: "thread"
        ) == ["SENT", "SPAM"])
        #expect(try persistence.threadMailboxMutationRevision(
            accountID: account.id, threadID: "thread"
        ) == 3)
    }

    @Test func permanentFailureAfterRestartRestoresExactOriginalLabels() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("l2-label-rollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let account = l2Account("account")
        let actionID: String
        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(l2Snapshot(
                accountID: account.id,
                threadID: "thread",
                labels: ["CATEGORY_PERSONAL", "STARRED"]
            ))
            actionID = try #require(try l2Stage(persistence, account.id, .markSpam)?.action?.actionID)
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let service = L2ThreadActionService(modifyError: GmailServiceError.requestFailed(
            GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400")
        ))
        let queue = NativeActionQueue(persistence: reopened, serviceFactory: { _ in service })
        await queue.drainReadyActions(account: account)

        #expect(try reopened.threadLabels(accountID: account.id, threadID: "thread") == [
            "CATEGORY_PERSONAL", "STARRED",
        ])
        #expect(try reopened.userAction(accountID: account.id, actionID: actionID)?.status == .failedPermanent)
    }

    @Test func permanentStarFailureRestoresTheUnstarredProjection() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = l2Account("account")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id,
            threadID: "thread",
            labels: ["INBOX"]
        ))
        _ = try l2Stage(persistence, account.id, .star)
        let service = L2ThreadActionService(modifyError: GmailServiceError.requestFailed(
            GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400")
        ))

        await NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
            .drainReadyActions(account: account)

        #expect(try persistence.threadLabels(accountID: account.id, threadID: "thread") == ["INBOX"])
        #expect(try persistence.threadProjection(
            accountID: account.id,
            threadID: "thread"
        )?.isStarred == false)
    }

    @Test func inverseNativeMutationsSnapshotPersistenceAfterTheirFailedPredecessorSettles() async throws {
        let failure = GmailServiceError.requestFailed(
            GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400")
        )

        do {
            let persistence = try MailPersistenceController(inMemory: true)
            let account = l2Account("account")
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(l2Snapshot(
                accountID: account.id,
                threadID: "thread",
                labels: ["INBOX"]
            ))
            let service = L2ThreadActionService(modifyError: failure, gateFirstCall: true)
            let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
            let engine = NativeZenMailEngine(persistence: persistence, actionQueue: queue)

            let star = Task {
                try await engine.star(
                    threadID: "thread",
                    accountID: account.id,
                    requestID: UUID()
                )
            }
            await service.waitUntilFirstCall()
            let unstar = Task {
                try await engine.unstar(
                    threadID: "thread",
                    accountID: account.id,
                    requestID: UUID()
                )
            }
            for _ in 0 ..< 20 { await Task.yield() }
            await service.releaseFirstCall()

            do {
                _ = try await star.value
                Issue.record("The permanent star failure should reach the caller")
            } catch {}
            #expect(try await unstar.value == .alreadyInDesiredState)
            #expect(try persistence.threadLabels(accountID: account.id, threadID: "thread") == ["INBOX"])
        }

        do {
            let persistence = try MailPersistenceController(inMemory: true)
            let account = l2Account("account")
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(l2Snapshot(
                accountID: account.id,
                threadID: "thread",
                labels: ["INBOX"]
            ))
            let service = L2ThreadActionService(modifyError: failure, gateFirstCall: true)
            let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
            let engine = NativeZenMailEngine(persistence: persistence, actionQueue: queue)

            let apply = Task {
                try await engine.applyLabel(
                    threadID: "thread",
                    labelID: "Label_1",
                    accountID: account.id,
                    requestID: UUID()
                )
            }
            await service.waitUntilFirstCall()
            let remove = Task {
                try await engine.removeLabel(
                    threadID: "thread",
                    labelID: "Label_1",
                    accountID: account.id,
                    requestID: UUID()
                )
            }
            for _ in 0 ..< 20 { await Task.yield() }
            await service.releaseFirstCall()

            do {
                _ = try await apply.value
                Issue.record("The permanent label failure should reach the caller")
            } catch {}
            #expect(try await remove.value == .alreadyInDesiredState)
            #expect(try persistence.threadLabels(accountID: account.id, threadID: "thread") == ["INBOX"])
        }
    }

    /// Durable rows written before rollback became the prediction fold carry retired keys. They
    /// must still decode, or the queue would fail a user's pending action after the upgrade.
    @Test func legacyPayloadWithRetiredRollbackKeysStillDecodes() throws {
        let legacy = Data(#"""
        {"messageIDs":["m"],"threadID":"t","until":null,"originalLabelIDs":["INBOX"],
         "expectedOptimisticLabelIDs":[],"expectedMailboxMutationRevision":2,"predecessorActionID":"a"}
        """#.utf8)
        let payload = try JSONDecoder().decode(NativeUserActionPayload.self, from: legacy)
        #expect(payload == NativeUserActionPayload(threadID: "t", messageIDs: ["m"], until: nil))
    }

    @Test func twoFailedInverseActionsRestoreThePreChainLabels() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = l2Account("account")
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertSyncedThread(l2Snapshot(
            accountID: account.id,
            threadID: "thread",
            labels: ["INBOX"]
        ))

        let first = try #require(try l2Stage(persistence, account.id, .star)?.action)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let claimedFirst = try #require(
            persistence.claimReadyActions(now: start, limit: 1).first
        )
        try persistence.retryAction(
            claimedFirst,
            after: start.addingTimeInterval(1),
            error: "offline"
        )

        let second = try #require(try l2Stage(persistence, account.id, .unstar)?.action)

        let failure = GmailServiceError.requestFailed(
            GmailRequestFailure(
                outcome: .permanentFailure,
                statusCode: 400,
                summary: "status=400"
            )
        )
        let service = L2ThreadActionService(modifyError: failure)
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service },
            now: { start.addingTimeInterval(1) }
        )
        await queue.drainReadyActions(account: account)

        #expect(try persistence.userAction(
            accountID: account.id,
            actionID: first.actionID
        )?.status == .failedPermanent)
        #expect(try persistence.userAction(
            accountID: account.id,
            actionID: second.actionID
        )?.status == .failedPermanent)
        #expect(try persistence.threadLabels(
            accountID: account.id,
            threadID: "thread"
        ) == ["INBOX"])
    }

    @Test func failedPredecessorAfterRestartDoesNotOverwriteNewerSuccessorLabels() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("l2-label-successor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let account = l2Account("account")
        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(l2Snapshot(
                accountID: account.id, threadID: "thread", labels: ["INBOX", "STARRED"]
            ))
            _ = try l2Stage(persistence, account.id, .markSpam)
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        _ = try l2Stage(reopened, account.id, .trash)
        let service = L2ThreadActionService(modifyError: GmailServiceError.requestFailed(
            GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400")
        ))
        await NativeActionQueue(persistence: reopened, serviceFactory: { _ in service })
            .drainReadyActions(account: account)

        // The rejected spam rolls back, but the newer trash Gmail accepted stays visible.
        #expect(try reopened.threadLabels(accountID: account.id, threadID: "thread") == ["STARRED", "TRASH"])
    }

    @Test func staleUntrashRollbackCannotWinAfterSpamABAEndsAtInbox() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("l2-label-aba-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let account = l2Account("account")
        var predecessorRevision: Int64 = 0
        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(account, makeActive: true)
            try persistence.upsertSyncedThread(l2Snapshot(
                accountID: account.id, threadID: "thread", labels: ["STARRED", "TRASH"]
            ))
            _ = try l2Stage(persistence, account.id, .untrash)
            predecessorRevision = try #require(try persistence.threadMailboxMutationRevision(
                accountID: account.id, threadID: "thread"
            ))
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        for spam in [true, false] {
            _ = try l2Stage(reopened, account.id, spam ? .markSpam : .unmarkSpam)
        }
        let service = L2ThreadActionService(
            modifyError: GmailServiceError.requestFailed(
                GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400")
            ),
            // Untrash's follow-up modify removes only SPAM; the spam toggles also touch TRASH.
            failsModify: { _, removeLabelIDs in removeLabelIDs == ["SPAM"] }
        )
        await NativeActionQueue(persistence: reopened, serviceFactory: { _ in service })
            .drainReadyActions(account: account)

        #expect(try reopened.threadLabels(accountID: account.id, threadID: "thread") == ["INBOX", "STARRED"])
        #expect(try reopened.threadMailboxMutationRevision(
            accountID: account.id, threadID: "thread"
        ) == predecessorRevision + 2)
    }

    @Test func drainingAccountADoesNotClaimPendingAccountBAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = l2Account("a")
        let accountB = l2Account("b")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        let actionBID = try persistence.enqueueOrReturnActiveAction(
            accountID: accountB.id,
            kind: .trash,
            targetID: "shared",
            dedupeKey: "trash:shared",
            payload: .init(threadID: "shared", messageIDs: ["b-message"], until: nil),
            operationRequestID: nil
        ).action.actionID
        let serviceA = L2ThreadActionService()
        let serviceB = L2ThreadActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { $0.id == accountA.id ? serviceA : serviceB }
        )

        _ = try await queue.enqueueAndRun(
            kind: .trash,
            targetID: "shared",
            dedupeKey: "trash:shared",
            payload: .init(threadID: "shared", messageIDs: ["a-message"], until: nil),
            account: accountA,
            requestID: UUID()
        )

        #expect(await serviceA.calls == [.trash("shared")])
        #expect(await serviceB.calls.isEmpty)
        #expect(try persistence.userAction(
            accountID: accountB.id,
            actionID: actionBID
        )?.status == .pending)
    }

    @Test func doubleFireDedupesEveryReversibleMailboxOperation() async throws {
        let cases: [(NativeActionKind, [L2ThreadActionService.Call])] = [
            (.trash, [.trash("thread")]),
            (.untrash, [.untrash("thread"), .modify("thread", ["INBOX"], ["SPAM"])]),
            (.markSpam, [.modify("thread", ["SPAM"], ["INBOX", "TRASH"])]),
            (.unmarkSpam, [.modify("thread", ["INBOX"], ["SPAM", "TRASH"])]),
            (.star, [.modify("thread", ["STARRED"], [])]),
            (.unstar, [.modify("thread", [], ["STARRED"])]),
        ]
        for (kind, expectedCalls) in cases {
            let persistence = try MailPersistenceController(inMemory: true)
            let account = l2Account("account")
            try persistence.upsertAccount(account, makeActive: true)
            let service = L2ThreadActionService(gateFirstCall: true)
            let queue = NativeActionQueue(persistence: persistence, serviceFactory: { _ in service })
            let first = Task {
                try await queue.enqueueAndRun(
                    kind: kind, targetID: "thread", dedupeKey: "\(kind.rawValue):thread",
                    payload: .init(threadID: "thread", messageIDs: ["message"], until: nil),
                    account: account, requestID: UUID()
                )
            }
            await service.waitUntilFirstCall()
            let duplicate = try await queue.enqueueAndRun(
                kind: kind, targetID: "thread", dedupeKey: "\(kind.rawValue):thread",
                payload: .init(threadID: "thread", messageIDs: ["message"], until: nil),
                account: account, requestID: UUID()
            )
            #expect(!duplicate.inserted)
            await service.releaseFirstCall()
            _ = try await first.value
            #expect(await service.calls == expectedCalls)
        }
    }

    @Test func sameThreadAcrossAccountsExecutesExactlyOncePerAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = l2Account("a")
        let accountB = l2Account("b")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        let serviceA = L2ThreadActionService(gateFirstCall: true)
        let serviceB = L2ThreadActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { $0.id == accountA.id ? serviceA : serviceB }
        )
        let actionA = Task {
            try await queue.enqueueAndRun(
                kind: .trash, targetID: "shared", dedupeKey: "trash:shared",
                payload: .init(threadID: "shared", messageIDs: ["a-message"], until: nil),
                account: accountA, requestID: UUID()
            )
        }
        await serviceA.waitUntilFirstCall()
        let actionB = try await queue.enqueueAndRun(
            kind: .trash, targetID: "shared", dedupeKey: "trash:shared",
            payload: .init(threadID: "shared", messageIDs: ["b-message"], until: nil),
            account: accountB, requestID: UUID()
        )
        await serviceA.releaseFirstCall()
        _ = try await actionA.value

        #expect(actionB.inserted)
        #expect(await serviceA.calls == [.trash("shared")])
        #expect(await serviceB.calls == [.trash("shared")])
    }

}

private struct L2AuditHasher: MailOperationAuditHashing {
    func hash(domain: String, value: String) throws -> String {
        "\(domain):\(value)"
    }
}

private actor L2ThreadActionService: NativeGmailActionService {
    enum Call: Equatable, Sendable {
        case trash(String)
        case untrash(String)
        case modify(String, [String], [String])
    }

    private(set) var calls: [Call] = []
    private let modifyError: Error?
    private let failsModify: @Sendable (_ addLabelIDs: [String], _ removeLabelIDs: [String]) -> Bool
    private let gateFirstCall: Bool
    private var firstCallContinuation: CheckedContinuation<Void, Never>?
    private var firstCallWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        modifyError: Error? = nil,
        failsModify: @escaping @Sendable (_ addLabelIDs: [String], _ removeLabelIDs: [String]) -> Bool = { _, _ in true },
        gateFirstCall: Bool = false
    ) {
        self.modifyError = modifyError
        self.failsModify = failsModify
        self.gateFirstCall = gateFirstCall
    }

    func batchModifyMessages(ids: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {}
    func trashThread(id: String) async throws { await record(.trash(id)) }
    func untrashThread(id: String) async throws { await record(.untrash(id)) }
    func modifyThread(id: String, addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        await record(.modify(id, addLabelIDs, removeLabelIDs))
        if let modifyError, failsModify(addLabelIDs, removeLabelIDs) { throw modifyError }
    }

    private func record(_ call: Call) async {
        calls.append(call)
        guard gateFirstCall, calls.count == 1 else { return }
        let waiters = firstCallWaiters
        firstCallWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { firstCallContinuation = $0 }
    }

    func waitUntilFirstCall() async {
        if !calls.isEmpty { return }
        await withCheckedContinuation { firstCallWaiters.append($0) }
    }

    func releaseFirstCall() {
        firstCallContinuation?.resume()
        firstCallContinuation = nil
    }
}

private func l2Account(_ id: String) -> Account {
    Account(id: id, email: "\(id)@example.test", displayName: nil, avatarColor: "gray")
}

private func l2Snapshot(
    accountID: String,
    threadID: String,
    labels: [String] = ["INBOX"]
) -> MailSyncThreadSnapshot {
    MailSyncThreadSnapshot(
        accountID: accountID,
        threadID: threadID,
        historyID: "1",
        subject: "Subject",
        snippet: "Snippet",
        labels: labels,
        categories: [],
        unread: true,
        starred: labels.contains("STARRED"),
        archived: !labels.contains("INBOX"),
        lastMessageAt: Date(timeIntervalSince1970: 1),
        messages: [MailSyncMessageSnapshot(
            gmailMessageID: "message",
            threadID: threadID,
            rfcMessageID: nil,
            inReplyTo: nil,
            references: [],
            senderName: "Sender",
            senderEmail: "sender@example.test",
            recipients: [],
            date: Date(timeIntervalSince1970: 1),
            subject: "Subject",
            bodyPreview: "Snippet",
            bodyHTML: "",
            bodyText: nil,
            sanitizedHTML: "",
            labels: labels
        )],
        attachments: []
    )
}

private func l2SentResult(threadID: String) -> SentMessageResult {
    SentMessageResult(
        gmailMessageID: "sent-message",
        threadID: threadID,
        date: Date(timeIntervalSince1970: 2),
        senderEmail: "account@example.test",
        bodyHTML: "<p>Sent</p>",
        subject: "Subject",
        rfcMessageID: "<sent-message@example.test>"
    )
}

private final class L2ErrorRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var firstError: Error?

    func record(_ error: Error) {
        lock.withLock {
            if firstError == nil { firstError = error }
        }
    }

    func throwIfRecorded() throws {
        if let error = lock.withLock({ firstError }) { throw error }
    }
}

/// The production mailbox-action path: the visible change and its durable intent in one
/// transaction, exactly as `NativeZenMailEngine.performMailboxAction` stages them.
@discardableResult
private func l2Stage(
    _ persistence: MailPersistenceController,
    _ accountID: String,
    _ kind: NativeActionKind,
    threadID: String = "thread",
    labelID: String? = nil,
    requestID: UUID = UUID()
) throws -> MailboxIntentStage? {
    try persistence.stageMailboxIntent(
        accountID: accountID,
        kind: kind,
        dedupeKey: [kind.rawValue, threadID, labelID].compactMap { $0 }.joined(separator: ":"),
        payload: NativeUserActionPayload(threadID: threadID, messageIDs: ["message"], until: nil, labelID: labelID),
        operationRequestID: requestID
    )
}
