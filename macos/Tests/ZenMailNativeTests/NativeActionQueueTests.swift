// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Action Queue Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeActionQueueTests {
    @Test func scheduledSendWaitsForDeadlineAndSurvivesQueueReconstruction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = MutableActionClock(now: start)
        let sends = ScheduledSendRecorder()
        let firstQueue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in RecordingActionService() },
            sendExecutor: { email, account, actionID in
                await sends.record(email: email, account: account, actionID: actionID)
            },
            now: { clock.value }
        )
        let email = OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Wait before sending",
            bodyHTML: "<p>Undo remains possible.</p>",
            fromIdentity: SendAsIdentity(
                email: "alias@example.com",
                displayName: "Alias",
                signatureHTML: "<p>Signature</p>",
                isPrimary: false
            ),
            draftID: "draft-scheduled",
            attachments: [OutgoingAttachment(
                id: String(repeating: "a", count: 32),
                filename: "report.pdf",
                mimeType: "application/pdf",
                byteCount: 512
            )]
        )
        let deadline = start.addingTimeInterval(10)

        let receipt = try await firstQueue.enqueueSend(
            email,
            account: testAccount,
            executeAfter: deadline,
            requestID: UUID()
        )

        #expect(receipt.status == .pending)
        #expect(await sends.count == 0)
        #expect(try persistence.userAction(
            accountID: testAccount.id,
            actionID: receipt.actionID
        )?.executeAfter == deadline)

        // Reconstructing the queue models an app relaunch: the persisted
        // action remains the source of truth and sends only after its deadline.
        let relaunchedQueue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in RecordingActionService() },
            sendExecutor: { email, account, actionID in
                await sends.record(email: email, account: account, actionID: actionID)
            },
            now: { clock.value }
        )
        clock.value = deadline.addingTimeInterval(-1)
        await relaunchedQueue.drainReadyActions(account: testAccount)
        #expect(await sends.count == 0)

        clock.value = deadline
        await relaunchedQueue.drainReadyActions(account: testAccount)
        #expect(await sends.emails == [email])
        #expect(await sends.actionIDs == [receipt.actionID])
        #expect(try persistence.userAction(
            accountID: testAccount.id,
            actionID: receipt.actionID
        )?.status == .completed)
    }

    @Test func cancellingPendingSendReturnsExactPayloadAndPreventsDispatch() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = MutableActionClock(now: start)
        let sends = ScheduledSendRecorder()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in RecordingActionService() },
            sendExecutor: { email, account, actionID in
                await sends.record(email: email, account: account, actionID: actionID)
            },
            now: { clock.value }
        )
        let email = OutgoingEmail(
            to: ["friend@example.com"],
            cc: ["copy@example.com"],
            subject: "Undo me",
            bodyHTML: "<p>Draft content</p>"
        )
        let receipt = try await queue.enqueueSend(
            email,
            account: testAccount,
            executeAfter: start.addingTimeInterval(10),
            requestID: UUID()
        )

        let reopened = try await queue.cancelPendingSend(
            accountID: testAccount.id,
            actionID: receipt.actionID
        )
        clock.value = start.addingTimeInterval(20)
        await queue.drainReadyActions(account: testAccount)

        #expect(reopened == email)
        #expect(await sends.count == 0)
        #expect(try persistence.userAction(
            accountID: testAccount.id,
            actionID: receipt.actionID
        ) == nil)
    }

    @Test func correlatedReceiptReflectsPersistedOutcome() async throws {
        let requestID = try #require(UUID(uuidString: "12345678-1234-5678-9ABC-123456789ABC"))

        let completedPersistence = try MailPersistenceController(inMemory: true)
        try completedPersistence.upsertAccount(testAccount, makeActive: true)
        let completedQueue = NativeActionQueue(
            persistence: completedPersistence,
            serviceFactory: { _ in RecordingActionService() }
        )
        let completed: NativeQueuedActionReceipt = try await completedQueue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-completed",
            dedupeKey: "archive:thread-completed",
            payload: .init(threadID: "thread-completed", messageIDs: ["message-1"], until: nil),
            account: testAccount,
            requestID: requestID
        )
        #expect(completed.status == .completed)
        #expect(completed.inserted)
        #expect(completed.dedupeReason == .new)
        #expect(
            try completedPersistence.userAction(accountID: testAccount.id, actionID: completed.actionID)?
                .operationRequestID == requestID
        )

        let retryPersistence = try MailPersistenceController(inMemory: true)
        try retryPersistence.upsertAccount(testAccount, makeActive: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let retryQueue = NativeActionQueue(
            persistence: retryPersistence,
            serviceFactory: { _ in
                RecordingActionService(error: GmailServiceError.transportFailed("offline"))
            },
            now: { now }
        )
        let retrying: NativeQueuedActionReceipt = try await retryQueue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-retrying",
            dedupeKey: "archive:thread-retrying",
            payload: .init(threadID: "thread-retrying", messageIDs: ["message-2"], until: nil),
            account: testAccount,
            requestID: requestID
        )
        #expect(retrying.status == .retrying)
        #expect(retrying.inserted)

        let failedPersistence = try MailPersistenceController(inMemory: true)
        try failedPersistence.upsertAccount(testAccount, makeActive: true)
        let failedQueue = NativeActionQueue(
            persistence: failedPersistence,
            serviceFactory: { _ in
                RecordingActionService(
                    error: GmailServiceError.requestFailed(
                        GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400")
                    )
                )
            }
        )
        let failed: NativeQueuedActionReceipt = try await failedQueue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-failed",
            dedupeKey: "archive:thread-failed",
            payload: .init(threadID: "thread-failed", messageIDs: ["message-3"], until: nil),
            account: testAccount,
            requestID: requestID
        )
        #expect(failed.status == .failedPermanent)
        #expect(failed.inserted)
    }

    @Test func cancellationSchedulesBoundedRetryWithoutPersistingProse() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = MutableActionClock(now: start)
        let service = CancellationThenSuccessActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service },
            now: { clock.value }
        )
        let requestID = UUID()
        let receipt = try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-cancelled",
            dedupeKey: "archive:thread-cancelled",
            payload: .init(threadID: "thread-cancelled", messageIDs: ["message"], until: nil),
            account: testAccount,
            requestID: requestID
        )
        let retryingAction = try persistence.userAction(
            accountID: testAccount.id,
            actionID: receipt.actionID
        )
        let retrying = try #require(retryingAction)
        #expect(receipt.status == .retrying)
        #expect(retrying.tryCount == 1)
        #expect(retrying.executeAfter == start.addingTimeInterval(2))
        #expect(retrying.lastError == nil)
        #expect(retrying.operationRequestID == requestID)
        #expect(await service.callCount == 1)

        clock.value = start.addingTimeInterval(1)
        await queue.drainReadyActions(account: testAccount)
        #expect(await service.callCount == 1)

        clock.value = start.addingTimeInterval(2)
        await queue.drainReadyActions(account: testAccount)
        let completedAction = try persistence.userAction(
            accountID: testAccount.id,
            actionID: receipt.actionID
        )
        let completed = try #require(completedAction)
        #expect(completed.status == .completed)
        #expect(completed.actionID == receipt.actionID)
        #expect(await service.callCount == 2)
    }

    @Test(arguments: [0, 1_001])
    func corruptedBatchPayloadFailsPermanentlyWithoutRepeatedRemoteAttempts(count: Int) async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService(
            error: GmailServiceError.invalidBatchModifyMessageCount(count)
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )
        _ = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .archive,
            targetID: "corrupt-\(count)",
            dedupeKey: "archive:corrupt-\(count)",
            payload: .init(
                threadID: "corrupt-\(count)",
                messageIDs: (0..<count).map { "message-\($0)" },
                until: nil
            )
        )

        await queue.drainReadyActions(account: testAccount)
        await queue.drainReadyActions(account: testAccount)

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.failedPermanent.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "lastError") as? String == "invalidBatchModifyMessageCount")
        #expect(await service.callCount == 1)
    }

    @Test func activeSemanticActionPreservesWinnerCorrelationDuringActorReentrancy() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = GatedActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )
        let firstRequest = UUID()
        let secondRequest = UUID()
        let firstTask = Task {
            try await queue.enqueueAndRun(
                kind: .archive,
                targetID: "thread-race",
                dedupeKey: "archive:thread-race",
                payload: .init(threadID: "thread-race", messageIDs: ["winner"], until: nil),
                account: testAccount,
                requestID: firstRequest
            )
        }
        await service.waitUntilEntered()
        let second = try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-race",
            dedupeKey: "archive:thread-race",
            // Same press from the same local state (same messages); the canary thread ID proves
            // the winner's payload is not overwritten by the loser's.
            payload: .init(threadID: "thread-canary", messageIDs: ["winner"], until: nil),
            account: testAccount,
            requestID: secondRequest
        )
        let raceAction = try persistence.userAction(
            accountID: testAccount.id,
            actionID: second.actionID
        )
        let duringRace = try #require(raceAction)
        #expect(second.status == .running)
        #expect(second.inserted == false)
        #expect(second.dedupeReason == .activeSemanticAction)
        #expect(duringRace.operationRequestID == firstRequest)
        #expect(duringRace.payload.messageIDs == ["winner"])
        #expect(duringRace.payload.threadID == "thread-race")
        #expect(await service.callCount == 1)

        await service.release()
        let first = try await firstTask.value
        #expect(first.actionID == second.actionID)
        #expect(first.status == .completed)
        #expect(first.inserted)
        #expect(await service.callCount == 1)
    }

    @Test func differentActionsForOneAccountNeverDispatchConcurrentlyDuringActorReentrancy() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = FirstActionGatedService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )
        let first = Task {
            try await queue.enqueueAndRun(
                kind: .archive,
                targetID: "thread-ordered",
                dedupeKey: "archive:thread-ordered",
                payload: .init(threadID: "thread-ordered", messageIDs: ["first"], until: nil),
                account: testAccount
            )
        }
        await service.waitUntilFirstCallIsSuspended()
        let second = Task {
            try await queue.enqueueAndRun(
                kind: .markUnread,
                targetID: "thread-ordered",
                dedupeKey: "markUnread:thread-ordered",
                payload: .init(threadID: "thread-ordered", messageIDs: ["second"], until: nil),
                account: testAccount
            )
        }
        for _ in 0 ..< 1_000 {
            if await service.callCount > 1 { break }
            await Task.yield()
        }

        #expect(await service.callCount == 1)
        await service.releaseFirstCall()
        try await first.value
        try await second.value
        #expect(await service.messageIDCalls == [["first"], ["second"]])
    }

    @Test func correlatedActionSurvivesRestartAndCompletesSameRow() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-action-restart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("test.sqlite")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let requestID = UUID()
        let actionID: String
        let beforeRestart: NativeUserAction

        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(testAccount, makeActive: true)
            let queue = NativeActionQueue(
                persistence: persistence,
                serviceFactory: { _ in CancellationThenSuccessActionService() },
                now: { start }
            )
            let receipt = try await queue.enqueueAndRun(
                kind: .archive,
                targetID: "thread-restart",
                dedupeKey: "archive:thread-restart",
                payload: .init(threadID: "thread-restart", messageIDs: ["message"], until: nil),
                account: testAccount,
                requestID: requestID
            )
            #expect(receipt.status == .retrying)
            actionID = receipt.actionID
            let storedAction = try persistence.userAction(
                accountID: testAccount.id,
                actionID: actionID
            )
            beforeRestart = try #require(storedAction)
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let persistedAction = try reopened.userAction(accountID: testAccount.id, actionID: actionID)
        let persisted = try #require(persistedAction)
        #expect(persisted == beforeRestart)
        #expect(persisted.actionID == actionID)
        #expect(persisted.accountID == testAccount.id)
        #expect(persisted.kind == .archive)
        #expect(persisted.targetID == "thread-restart")
        #expect(persisted.dedupeKey == "archive:thread-restart")
        #expect(persisted.operationRequestID == requestID)
        #expect(persisted.status == .retrying)
        #expect(persisted.tryCount == 1)
        #expect(persisted.executeAfter == start.addingTimeInterval(2))
        #expect(
            persisted.payload
                == .init(threadID: "thread-restart", messageIDs: ["message"], until: nil)
        )

        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: reopened,
            serviceFactory: { _ in service },
            now: { start.addingTimeInterval(2) }
        )
        await queue.drainReadyActions(account: testAccount)
        let completedAction = try reopened.userAction(accountID: testAccount.id, actionID: actionID)
        let completed = try #require(completedAction)
        #expect(completed.status == .completed)
        #expect(completed.actionID == actionID)
        #expect(completed.operationRequestID == requestID)
        #expect(await service.callCount == 1)
    }

    @Test func identicalRequestAndSemanticKeyRemainIndependentAcrossAccounts() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = Account(id: "account-a", email: "a@example.com", displayName: nil, avatarColor: "gray")
        let accountB = Account(id: "account-b", email: "b@example.com", displayName: nil, avatarColor: "gray")
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        let requestID = UUID()
        let payloadA = NativeUserActionPayload(
            threadID: "shared-thread",
            messageIDs: ["account-a-message"],
            until: nil
        )
        let payloadB = NativeUserActionPayload(
            threadID: "shared-thread",
            messageIDs: ["account-b-message"],
            until: nil
        )

        let actionA = try persistence.enqueueOrReturnActiveAction(
            accountID: accountA.id,
            kind: .archive,
            targetID: "shared-thread",
            dedupeKey: "archive:shared-thread",
            payload: payloadA,
            operationRequestID: requestID
        )
        let actionB = try persistence.enqueueOrReturnActiveAction(
            accountID: accountB.id,
            kind: .archive,
            targetID: "shared-thread",
            dedupeKey: "archive:shared-thread",
            payload: payloadB,
            operationRequestID: requestID
        )

        #expect(actionA.inserted)
        #expect(actionB.inserted)
        #expect(actionA.action.actionID != actionB.action.actionID)
        #expect(actionA.action.accountID == accountA.id)
        #expect(actionB.action.accountID == accountB.id)
        #expect(actionA.action.payload == payloadA)
        #expect(actionB.action.payload == payloadB)
        #expect(actionA.action.operationRequestID == requestID)
        #expect(actionB.action.operationRequestID == requestID)
        #expect(
            try persistence.userAction(accountID: accountA.id, actionID: actionB.action.actionID)
                == nil
        )
        #expect(
            try persistence.userAction(accountID: accountB.id, actionID: actionA.action.actionID)
                == nil
        )
    }

    @Test func legacyNilCorrelationDecodesAndClaimsAfterSQLiteReopen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-legacy-action-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("test.sqlite")
        let actionID: String

        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(testAccount, makeActive: true)
            let legacy = try persistence.enqueueOrReturnActiveAction(
                accountID: testAccount.id,
                kind: .markRead,
                targetID: "legacy-thread",
                dedupeKey: "markRead:legacy-thread",
                payload: .init(
                    threadID: "legacy-thread",
                    messageIDs: ["legacy-message"],
                    until: nil
                ),
                operationRequestID: nil
            )
            actionID = legacy.action.actionID
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let decodedAction = try reopened.userAction(accountID: testAccount.id, actionID: actionID)
        let decoded = try #require(decodedAction)
        #expect(decoded.operationRequestID == nil)
        let claimed = try #require(
            reopened.claimReadyActions(now: Date(), limit: 1).first
        )
        #expect(claimed.actionID == actionID)
        #expect(claimed.operationRequestID == nil)
        #expect(claimed.status == .running)
    }

    @Test func everyHistoricalTerminalStatusPermitsFreshCorrelatedInsertion() throws {
        for historicalStatus in [
            ActionStatus.completed,
            .failedPermanent,
            .cancelled,
        ] {
            let persistence = try MailPersistenceController(inMemory: true)
            try persistence.upsertAccount(testAccount, makeActive: true)
            let historicalRequest = UUID()
            let freshRequest = UUID()
            let historicalPayload = NativeUserActionPayload(
                threadID: "history-thread",
                messageIDs: ["history-message"],
                until: nil
            )
            let freshPayload = NativeUserActionPayload(
                threadID: "history-thread",
                messageIDs: ["fresh-message"],
                until: nil
            )
            let historical = try persistence.enqueueOrReturnActiveAction(
                accountID: testAccount.id,
                kind: .archive,
                targetID: "history-thread",
                dedupeKey: "archive:history-thread",
                payload: historicalPayload,
                operationRequestID: historicalRequest
            )
            let running = try #require(
                persistence.claimReadyActions(now: Date(), limit: 1).first
            )
            switch historicalStatus {
            case .completed:
                try persistence.completeAction(running)
            case .failedPermanent:
                try persistence.failAction(running, error: "permanent")
            case .cancelled:
                try setActionStatus(.cancelled, actionID: running.actionID, in: persistence)
            case .pending, .running, .retrying:
                Issue.record("Expected a terminal historical action")
            }

            let fresh = try persistence.enqueueOrReturnActiveAction(
                accountID: testAccount.id,
                kind: .archive,
                targetID: "history-thread",
                dedupeKey: "archive:history-thread",
                payload: freshPayload,
                operationRequestID: freshRequest
            )
            let historicalAction = try persistence.userAction(
                accountID: testAccount.id,
                actionID: historical.action.actionID
            )
            let storedHistorical = try #require(historicalAction)
            let freshAction = try persistence.userAction(
                accountID: testAccount.id,
                actionID: fresh.action.actionID
            )
            let storedFresh = try #require(freshAction)

            #expect(fresh.inserted)
            #expect(fresh.action.actionID != historical.action.actionID)
            #expect(storedHistorical.status == historicalStatus)
            #expect(storedHistorical.operationRequestID == historicalRequest)
            #expect(storedHistorical.payload == historicalPayload)
            #expect(storedFresh.status == .pending)
            #expect(storedFresh.operationRequestID == freshRequest)
            #expect(storedFresh.payload == freshPayload)
        }
    }

    @Test func runningCorrelationSurvivesRestartRecoveryAsPending() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-running-restart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("test.sqlite")
        let requestID = UUID()
        let payload = NativeUserActionPayload(
            threadID: "thread-running",
            messageIDs: ["message-running"],
            until: nil
        )
        let actionID: String

        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(testAccount, makeActive: true)
            let insertion = try persistence.enqueueOrReturnActiveAction(
                accountID: testAccount.id,
                kind: .archive,
                targetID: "thread-running",
                dedupeKey: "archive:thread-running",
                payload: payload,
                operationRequestID: requestID
            )
            actionID = insertion.action.actionID
            let claimed = try #require(
                persistence.claimReadyActions(now: Date(), limit: 1).first
            )
            #expect(claimed.status == .running)
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        try reopened.resetRunningActionsToPending()
        let recoveredAction = try reopened.userAction(accountID: testAccount.id, actionID: actionID)
        let recovered = try #require(recoveredAction)
        #expect(recovered.status == .pending)
        #expect(recovered.actionID == actionID)
        #expect(recovered.payload == payload)
        #expect(recovered.operationRequestID == requestID)
    }

    @Test func enqueueDedupesOnlyActiveActions() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)

        let first = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )
        let duplicate = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )

        #expect(first == true)
        #expect(duplicate == false)
    }

    @Test func claimReadyActionsMarksRunningAndRetriesBecomeReadyLater() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )

        let claimed = try persistence.claimReadyActions(now: now, limit: 10)
        #expect(claimed.count == 1)
        #expect(claimed.first?.status == .running)

        let retryAfter = now.addingTimeInterval(30)
        try persistence.retryAction(try #require(claimed.first), after: retryAfter, error: "temporary")

        let tooSoon = try persistence.claimReadyActions(now: now.addingTimeInterval(29), limit: 10)
        #expect(tooSoon.isEmpty)

        let retried = try persistence.claimReadyActions(now: retryAfter, limit: 10)
        #expect(retried.count == 1)
        #expect(retried.first?.tryCount == 1)
        #expect(retried.first?.status == .running)
    }

    @Test func retryingActionKeepsALaterInversePendingForTheSameThread() throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .star,
            targetID: "thread-1",
            dedupeKey: "star:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )
        let first = try #require(persistence.claimReadyActions(now: now, limit: 10).first)
        let retryAfter = now.addingTimeInterval(30)
        try persistence.retryAction(first, after: retryAfter, error: "temporary")

        _ = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .unstar,
            targetID: "thread-1",
            dedupeKey: "unstar:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )

        #expect(try persistence.claimReadyActions(now: now, limit: 10).isEmpty)
        let retried = try #require(persistence.claimReadyActions(now: retryAfter, limit: 10).first)
        #expect(retried.actionID == first.actionID)
        #expect(retried.kind == .star)
        try persistence.completeAction(retried)

        let inverse = try #require(persistence.claimReadyActions(now: retryAfter, limit: 10).first)
        #expect(inverse.kind == .unstar)
    }

    @Test func archiveUsesBatchModifyAndCompletesAction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1", "msg-2"], until: nil),
            account: testAccount
        )

        let call = try #require(await service.calls.first)
        #expect(call.ids == ["msg-1", "msg-2"])
        #expect(call.addLabelIDs.isEmpty)
        #expect(call.removeLabelIDs == ["INBOX"])
        #expect(try actionStatus(in: persistence) == .completed)
    }

    @Test func markReadRemovesUnreadLabel() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .markRead,
            targetID: "thread-1",
            dedupeKey: "read:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let call = try #require(await service.calls.first)
        #expect(call.addLabelIDs.isEmpty)
        #expect(call.removeLabelIDs == ["UNREAD"])
        #expect(try actionStatus(in: persistence) == .completed)
    }

    @Test func markUnreadAddsUnreadLabel() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .markUnread,
            targetID: "thread-1",
            dedupeKey: "unread:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let call = try #require(await service.calls.first)
        #expect(call.addLabelIDs == ["UNREAD"])
        #expect(call.removeLabelIDs.isEmpty)
        #expect(try actionStatus(in: persistence) == .completed)
    }

    @Test func snoozeRemovesInboxAndPersistsSnoozedItem() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .snooze,
            targetID: "thread-1",
            dedupeKey: "snooze:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: 1_800_000_600),
            account: testAccount
        )

        let call = try #require(await service.calls.first)
        #expect(call.addLabelIDs.isEmpty)
        #expect(call.removeLabelIDs == ["INBOX"])
        #expect(try actionStatus(in: persistence) == .completed)
        #expect(try snoozedUntil(in: persistence, threadID: "thread-1") == Date(timeIntervalSince1970: 1_800_000_600))
    }

    @Test func transientFailureSchedulesRetry() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let retryAfter = Date(timeIntervalSince1970: 1_800_000_120)
        let service = RecordingActionService(
            error: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .retryAfter(retryAfter), statusCode: 503, summary: "status=503"))
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service },
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.retrying.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "executeAfter") as? Date == retryAfter)
    }

    @Test func serverFailureWithoutRetryAfterStillSchedulesRetry() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let service = RecordingActionService(
            error: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .retryAfter(nil), statusCode: 503, summary: "status=503"))
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service },
            now: { now }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.retrying.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "executeAfter") as? Date == now.addingTimeInterval(2))
        #expect(await service.callCount == 1)
    }

    @Test func transportFailureSchedulesRetry() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let service = RecordingActionService(
            error: GmailServiceError.transportFailed("offline")
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service },
            now: { now }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.retrying.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "executeAfter") as? Date == now.addingTimeInterval(2))
        let lastError = try #require(action.value(forKey: "lastError") as? String)
        #expect(lastError.contains("offline"))
    }

    @Test func permanentFailureMarksActionFailedPermanent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService(
            error: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .permanentFailure, statusCode: 400, summary: "status=400"))
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.failedPermanent.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "lastError") as? String == "Gmail request failed: status=400")
    }

    @Test func authFailureMarksActionFailedPermanent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService(
            error: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .authFailed, statusCode: 401, summary: "status=401"))
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.failedPermanent.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "lastError") as? String == "Gmail request failed: status=401")
    }

    @Test func clockMismatchMarksActionFailedPermanent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService(
            error: GmailServiceError.requestFailed(GmailRequestFailure(outcome: .clockMismatch, statusCode: 401, summary: "status=401"))
        )
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.failedPermanent.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(action.value(forKey: "lastError") as? String == "Gmail request failed: status=401")
    }

    @Test func unsnoozeAddsInboxAndRemovesPersistedSnooze() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSnoozedItem(
            accountID: testAccount.id,
            threadID: "thread-1",
            until: Date(timeIntervalSince1970: 1_800_000_600)
        )
        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        try await queue.enqueueAndRun(
            kind: .unsnooze,
            targetID: "thread-1",
            dedupeKey: "unsnooze:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil),
            account: testAccount
        )

        let call = try #require(await service.calls.first)
        #expect(call.addLabelIDs == ["INBOX"])
        #expect(call.removeLabelIDs.isEmpty)
        #expect(try actionStatus(in: persistence) == .completed)
        #expect(try snoozedUntil(in: persistence, threadID: "thread-1") == nil)
    }

    @Test func drainMarksLocalExecutionFailurePermanentInsteadOfLeavingRunning() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingActionService()
        let queue = NativeActionQueue(
            persistence: persistence,
            serviceFactory: { _ in service }
        )

        _ = try persistence.enqueueAction(
            accountID: testAccount.id,
            kind: .snooze,
            targetID: "thread-1",
            dedupeKey: "snooze:thread-1",
            payload: .init(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )

        await queue.drainReadyActions(account: testAccount)

        let action = try fetchAction(in: persistence)
        #expect(action.value(forKey: "status") as? String == ActionStatus.failedPermanent.rawValue)
        #expect(action.value(forKey: "tryCount") as? Int64 == 1)
        #expect(await service.callCount == 0)
        let lastError = try #require(action.value(forKey: "lastError") as? String)
        #expect(lastError.contains("Missing snooze timestamp"))
    }
}

private actor ScheduledSendRecorder {
    private(set) var emails: [OutgoingEmail] = []
    private(set) var accountIDs: [Account.ID] = []
    private(set) var actionIDs: [String] = []

    var count: Int { emails.count }

    func record(
        email: OutgoingEmail,
        account: Account,
        actionID: String
    ) -> SentMessageResult {
        emails.append(email)
        accountIDs.append(account.id)
        actionIDs.append(actionID)
        return SentMessageResult(
            gmailMessageID: "sent-\(emails.count)",
            threadID: email.threadID ?? "thread-\(emails.count)",
            date: Date(timeIntervalSince1970: 1_800_000_000),
            senderEmail: account.email,
            bodyHTML: email.bodyHTML,
            subject: email.subject,
            rfcMessageID: "<sent-\(emails.count)@example.test>"
        )
    }
}

private actor RecordingActionService: NativeGmailActionService {
    struct Call: Equatable, Sendable {
        let ids: [String]
        let addLabelIDs: [String]
        let removeLabelIDs: [String]
    }

    private(set) var calls: [Call] = []
    private let error: Error?

    var callCount: Int {
        calls.count
    }

    init(error: Error? = nil) {
        self.error = error
    }

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        calls.append(.init(ids: ids, addLabelIDs: addLabelIDs, removeLabelIDs: removeLabelIDs))
        if let error {
            throw error
        }
    }
}

private final class MutableActionClock: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Date

    init(now: Date) {
        storedValue = now
    }

    var value: Date {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }
}

private actor CancellationThenSuccessActionService: NativeGmailActionService {
    private(set) var callCount = 0

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        callCount += 1
        if callCount == 1 { throw CancellationError() }
    }
}

private actor GatedActionService: NativeGmailActionService {
    private(set) var callCount = 0
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        callCount += 1
        entered = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor FirstActionGatedService: NativeGmailActionService {
    private(set) var messageIDCalls: [[String]] = []
    private var firstCallContinuation: CheckedContinuation<Void, Never>?
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []

    var callCount: Int { messageIDCalls.count }

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async {
        messageIDCalls.append(ids)
        guard messageIDCalls.count == 1 else { return }
        for waiter in enteredWaiters { waiter.resume() }
        enteredWaiters.removeAll()
        await withCheckedContinuation { firstCallContinuation = $0 }
    }

    func waitUntilFirstCallIsSuspended() async {
        if firstCallContinuation != nil { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func releaseFirstCall() {
        firstCallContinuation?.resume()
        firstCallContinuation = nil
    }
}

private func fetchAction(in persistence: MailPersistenceController) throws -> NSManagedObject {
    let context = persistence.container.viewContext
    return try context.performAndWait {
        context.refreshAllObjects()
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.fetchLimit = 1
        return try #require(try context.fetch(request).first)
    }
}

private func setActionStatus(
    _ status: ActionStatus,
    actionID: String,
    in persistence: MailPersistenceController
) throws {
    let context = persistence.container.viewContext
    try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(format: "actionID == %@", actionID)
        request.fetchLimit = 1
        let action = try #require(try context.fetch(request).first)
        action.setValue(status.rawValue, forKey: "status")
        try context.save()
    }
}

private func actionStatus(in persistence: MailPersistenceController) throws -> ActionStatus {
    let action = try fetchAction(in: persistence)
    let rawValue = try #require(action.value(forKey: "status") as? String)
    return try #require(ActionStatus(rawValue: rawValue))
}

private func snoozedUntil(in persistence: MailPersistenceController, threadID: String) throws -> Date? {
    let context = persistence.container.viewContext
    return try context.performAndWait {
        context.refreshAllObjects()
        let request = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
        request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", testAccount.id, threadID)
        request.fetchLimit = 1
        return try context.fetch(request).first?.value(forKey: "snoozedUntil") as? Date
    }
}
