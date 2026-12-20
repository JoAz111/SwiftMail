// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Draft Autosave Coordinator Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct DraftAutosaveCoordinatorTests {
    @Test func lifecycleFlushStartsEveryLocalWriteWithoutWaitingOrStartingRemoteWork() async throws {
        let localGate = CountingAutosaveGate()
        let harness = AutosaveHarness(localGate: localGate)
        let first = await harness.open(accountID: "account-a", draftID: "draft-a")
        let second = await harness.open(accountID: "account-b", draftID: "draft-b")
        #expect(await harness.coordinator.stage(
            harness.snapshot(1, draftID: "draft-a", body: "first"),
            in: first
        ))
        #expect(await harness.coordinator.stage(
            harness.snapshot(1, draftID: "draft-b", body: "second"),
            in: second
        ))

        #expect(await harness.coordinator.requestLifecycleLocalFlush() == 2)
        #expect(await localGate.waitForStart(2))
        #expect(await harness.recorder.remoteStarts() == 0)

        await localGate.releaseOne()
        await localGate.releaseOne()
        #expect(await harness.waitForLocalCount(2))
    }

    @Test func accountDurabilitySurvivesUnmountAndClearsAfterLocalRecovery() async throws {
        let persistence = FailingOnceDraftPersistence()
        let events = AccountDurabilityEventRecorder()
        let coordinator = DraftAutosaveCoordinator(
            scheduler: ManualDraftAutosaveScheduler(),
            persistLocal: { key, snapshot in
                try await persistence.persist(key: key, snapshot: snapshot)
            },
            synchronizeRemote: { _, _ in },
            publishAccountDurability: { accountID, degraded in
                await events.record(accountID: accountID, degraded: degraded)
            }
        )
        guard case .opened(let session) = await coordinator.begin(
            accountID: "account-a",
            draftID: "draft-a",
            slot: .compose
        ) else {
            Issue.record("Expected an active autosave session")
            return
        }
        let snapshot = DraftAutosaveSnapshot(
            request: DraftSaveRequest(
                draftID: "draft-a",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["person@example.com"],
                cc: [],
                bcc: [],
                subject: "Subject",
                bodyHTML: "body"
            ),
            revision: 1
        )
        #expect(await coordinator.stage(snapshot, in: session))
        #expect(await coordinator.requestLifecycleLocalFlush() == 1)
        #expect(await events.waitForCount(1))
        #expect(await events.values() == [AccountDurabilityEvent(
            accountID: "account-a",
            degraded: true
        )])

        #expect(await coordinator.fence(session, reason: .accountSwitch))
        guard case .opened = await coordinator.begin(
            accountID: "account-a",
            draftID: "draft-a",
            slot: .compose,
            takeover: true
        ) else {
            Issue.record("Expected the account-switch fence to reopen")
            return
        }
        #expect(await coordinator.requestLifecycleLocalFlush() == 1)
        #expect(await events.waitForCount(2))
        #expect(await events.values() == [
            AccountDurabilityEvent(accountID: "account-a", degraded: true),
            AccountDurabilityEvent(accountID: "account-a", degraded: false),
        ])
    }

    @Test func localDeadlineIsFixedWhileRemoteDeadlineTrailsLatestEdit() async throws {
        let harness = AutosaveHarness()
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        await harness.advance(by: 400)
        #expect(await harness.coordinator.stage(harness.snapshot(2, body: "two"), in: session))

        await harness.advance(by: 99)
        #expect(await harness.recorder.localRevisions() == [])
        await harness.advance(by: 1)
        #expect(await harness.waitForLocalCount(1))
        #expect(await harness.waitForMeasurementCount(1))
        #expect(await harness.recorder.localRevisions() == [2])
        #expect(await harness.recorder.localMeasurements() == [DraftAutosaveLocalMeasurement(
            scheduledDeadlineMilliseconds: 500,
            startedAtMilliseconds: 500,
            completedAtMilliseconds: 500,
            succeeded: true
        )])
        #expect(await harness.recorder.localMeasurements().first?.wakeLatencyMilliseconds == 0)
        #expect(await harness.recorder.localMeasurements().first?.writeLatencyMilliseconds == 0)
        #expect(await harness.recorder.remoteRevisions() == [])

        await harness.advance(by: 1_899)
        #expect(await harness.recorder.remoteRevisions() == [])
        await harness.advance(by: 1)
        #expect(await harness.waitForRemoteStartCount(1))
        #expect(await harness.recorder.remoteRevisions() == [2])
    }

    @Test func repeatedEditsCoalesceToNewestSnapshot() async throws {
        let harness = AutosaveHarness()
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        for revision in 1 ... 8 {
            #expect(await harness.coordinator.stage(
                harness.snapshot(UInt64(revision), body: "body-\(revision)"),
                in: session
            ))
            await harness.advance(by: 50)
        }

        await harness.advance(by: 100)
        #expect(await harness.waitForLocalCount(1))
        #expect(await harness.recorder.localRevisions() == [8])
        await harness.advance(by: 1_900)
        #expect(await harness.waitForRemoteStartCount(1))
        #expect(await harness.recorder.remoteRevisions() == [8])
        #expect(await harness.recorder.remoteBodies() == ["body-8"])
    }

    @Test func flushAcknowledgesOnlyItsRequestedSequenceAfterLocalPersistenceCompletes() async throws {
        let localGate = CountingAutosaveGate()
        let harness = AutosaveHarness(localGate: localGate)
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        let firstFlush = Task { await harness.coordinator.flushLocal(session) }
        #expect(await localGate.waitForStart(1))

        #expect(await harness.coordinator.stage(harness.snapshot(2, body: "two"), in: session))
        let secondResults = LocalFlushResultRecorder()
        let secondFlush = Task {
            let result = await harness.coordinator.flushLocal(session)
            await secondResults.record(result)
            return result
        }
        await harness.drainTasks()
        #expect(await secondResults.values().isEmpty)

        await localGate.releaseOne()
        #expect(await firstFlush.value == .durable(sequence: 1))
        #expect(await localGate.waitForStart(2))
        await harness.drainTasks()
        #expect(await secondResults.values().isEmpty)

        await localGate.releaseOne()
        #expect(await secondFlush.value == .durable(sequence: 2))
        #expect(await secondResults.values() == [.durable(sequence: 2)])
        #expect(await harness.recorder.localRevisions() == [1, 2])
    }

    @Test func flushingAnActiveSessionWithoutAStagedSnapshotNeedsNoPersistence() async throws {
        let localGate = CountingAutosaveGate()
        let harness = AutosaveHarness(localGate: localGate)
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.flushLocal(session) == .noSnapshot)
        #expect(await localGate.startCount() == 0)
    }

    @Test func oneDraftNeverOverlapsRemoteDrains() async throws {
        let gate = AutosaveGate()
        let harness = AutosaveHarness(remoteGate: gate)
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(1))
        await harness.advance(by: 1_500)
        #expect(await harness.waitForRemoteStartCount(1))
        #expect(await harness.recorder.remoteStarts() == 1)

        #expect(await harness.coordinator.stage(harness.snapshot(2, body: "two"), in: session))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(2))
        await harness.advance(by: 1_500)
        await harness.drainTasks()
        #expect(await harness.recorder.remoteStarts() == 1)
        #expect(await harness.recorder.maximumRemoteConcurrency(for: session.key) == 1)

        await gate.releaseOne()
        #expect(await harness.waitForRemoteStartCount(2))
        #expect(await harness.recorder.remoteStarts() == 2)
        #expect(await harness.recorder.maximumRemoteConcurrency(for: session.key) == 1)

        await gate.releaseOne()
        await harness.drainTasks()
        #expect(await harness.recorder.remoteRevisions() == [1, 2])
    }

    @Test func differentDraftsProgressIndependently() async throws {
        let gate = AutosaveGate()
        let harness = AutosaveHarness(remoteGate: gate)
        let first = await harness.open(accountID: "account-a", draftID: "draft-a")
        let second = await harness.open(accountID: "account-a", draftID: "draft-b")

        #expect(await harness.coordinator.stage(harness.snapshot(1, draftID: "draft-a", body: "a"), in: first))
        #expect(await harness.coordinator.stage(harness.snapshot(1, draftID: "draft-b", body: "b"), in: second))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(2))
        await harness.advance(by: 1_500)
        #expect(await harness.waitForRemoteStartCount(2))

        #expect(await harness.recorder.remoteStarts() == 2)
        #expect(await harness.recorder.maximumTotalRemoteConcurrency() == 2)
        #expect(await harness.recorder.maximumRemoteConcurrency(for: first.key) == 1)
        #expect(await harness.recorder.maximumRemoteConcurrency(for: second.key) == 1)

        await gate.releaseAll()
        await harness.drainTasks()
    }

    @Test func takeoverAcceptsResetRevisionAndRejectsRetiredSession() async throws {
        let harness = AutosaveHarness()
        let original = await harness.open(accountID: "account-a", draftID: "draft-a")
        #expect(await harness.coordinator.stage(harness.snapshot(9, body: "old"), in: original))

        let replacementResult = await harness.coordinator.begin(
            accountID: "account-a",
            draftID: "draft-a",
            slot: .compose,
            takeover: true
        )
        guard case .opened(let replacement) = replacementResult else {
            Issue.record("Expected explicit takeover to open a replacement session")
            return
        }

        #expect(!(await harness.coordinator.stage(harness.snapshot(10, body: "stale"), in: original)))
        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "replacement"), in: replacement))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalBody("replacement"))
        #expect(await harness.recorder.localBodies().last == "replacement")
    }

    @Test func secondOrdinaryOpenReturnsExistingSession() async throws {
        let harness = AutosaveHarness()
        let original = await harness.open(accountID: "account-a", draftID: "draft-a")
        let second = await harness.coordinator.begin(
            accountID: "account-a",
            draftID: "draft-a",
            slot: .compose
        )

        #expect(second == .alreadyOpen(original))
    }

    @Test func terminalFenceRejectsStaleTimersCompletionsAndSubmissions() async throws {
        let gate = AutosaveGate()
        let harness = AutosaveHarness(remoteGate: gate)
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")
        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(1))
        await harness.advance(by: 1_500)
        #expect(await harness.waitForRemoteStartCount(1))
        #expect(await harness.recorder.remoteStarts() == 1)

        #expect(await harness.coordinator.fence(session, reason: .send))
        #expect(!(await harness.coordinator.stage(harness.snapshot(2, body: "stale"), in: session)))
        await gate.releaseAll()
        await harness.advance(by: 5_000)
        await harness.drainTasks(40)

        #expect(await harness.recorder.remoteStarts() == 1)
        #expect(await harness.coordinator.isTerminal(session.key))
        #expect(await harness.coordinator.begin(
            accountID: session.key.accountID,
            draftID: session.key.draftID,
            slot: .compose
        ) == .terminal)
    }

    @Test func sendPreparationRequiresRawTransportWhileRemoteAutosaveIsInFlight() async throws {
        let gate = AutosaveGate()
        let harness = AutosaveHarness(remoteGate: gate)
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")
        #expect(await harness.coordinator.stage(
            harness.snapshot(1, body: "autosave in flight"),
            in: session
        ))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(1))
        await harness.advance(by: 1_500)
        #expect(await harness.waitForRemoteStartCount(1))

        let allowsKnownDraftTransport = await harness.coordinator.prepareForSend(
            harness.snapshot(2, body: "click-time body").request,
            accountID: "account-a"
        )

        #expect(!allowsKnownDraftTransport)
        #expect(await harness.coordinator.isTerminal(session.key))
        #expect(await harness.coordinator.releaseSendFence(
            accountID: session.key.accountID,
            draftID: session.key.draftID
        ))
        #expect(await harness.coordinator.stage(
            harness.snapshot(2, body: "editable after definite rejection"),
            in: session
        ))

        await gate.releaseAll()
        await harness.drainTasks(40)
    }

    @Test func deleteFenceSupersedesSendFenceAndCannotBeReleased() async throws {
        let harness = AutosaveHarness()
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.fence(session, reason: .send))
        #expect(await harness.coordinator.fenceActiveDraft(session.key, reason: .delete))
        #expect(!(await harness.coordinator.releaseSendFence(
            accountID: session.key.accountID,
            draftID: session.key.draftID
        )))
        #expect(!(await harness.coordinator.stage(
            harness.snapshot(1, body: "must stay retired"),
            in: session
        )))
        #expect(await harness.coordinator.begin(
            accountID: session.key.accountID,
            draftID: session.key.draftID,
            slot: .compose
        ) == .terminal)
    }

    @Test func localStartRevalidatesANewerStageAfterTimingSuspends() async throws {
        let harness = GatedAutosaveHarness(gatedNowCalls: [2])
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")
        let first = harness.snapshot(1, body: "one")
        let second = harness.snapshot(2, body: "two")

        #expect(await harness.coordinator.stage(first, in: session))
        let flush = Task { await harness.coordinator.flushLocal(session) }
        #expect(await harness.scheduler.waitForNowCall(2))

        #expect(await harness.coordinator.stage(second, in: session))
        await harness.scheduler.releaseNowCall(2)
        #expect(await flush.value == .durable(sequence: 1))
        #expect(await harness.waitForLocalCount(1))
        #expect(await harness.recorder.localRevisions() == [2])
    }

    @Test func localStartCannotRestoreStateAfterATerminalFence() async throws {
        let harness = GatedAutosaveHarness(gatedNowCalls: [2])
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        await harness.advance(by: 500)
        #expect(await harness.scheduler.waitForNowCall(2))

        #expect(await harness.coordinator.fence(session, reason: .delete))
        await harness.scheduler.releaseNowCall(2)
        await harness.drainTasks()

        #expect(await harness.coordinator.isTerminal(session.key))
        #expect(await harness.recorder.localCount() == 0)
        #expect(!(await harness.coordinator.stage(harness.snapshot(2, body: "stale"), in: session)))
    }

    @Test func localStartCannotOverlapADirectOwnerAcquiredDuringTiming() async throws {
        let harness = GatedAutosaveHarness(gatedNowCalls: [2])
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")
        let directGate = CoordinatorOperationGate()

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        await harness.advance(by: 500)
        #expect(await harness.scheduler.waitForNowCall(2))

        let direct = Task {
            try await harness.coordinator.performDirectOperation(for: session.key) {
                await directGate.enterAndWait()
            }
        }
        #expect(await directGate.waitUntilEntered())
        await harness.scheduler.releaseNowCall(2)
        await harness.drainTasks()
        #expect(await harness.recorder.localCount() == 0)

        await directGate.release()
        try await direct.value
        #expect(await harness.waitForLocalCount(1))
        #expect(await harness.recorder.localRevisions() == [1])
    }

    @Test func localCompletionRevalidatesANewerStageAfterTimingSuspends() async throws {
        let harness = GatedAutosaveHarness(gatedNowCalls: [3])
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        let flush = Task { await harness.coordinator.flushLocal(session) }
        #expect(await harness.scheduler.waitForNowCall(3))
        #expect(await harness.recorder.localRevisions() == [1])

        #expect(await harness.coordinator.stage(harness.snapshot(2, body: "two"), in: session))
        await harness.scheduler.releaseNowCall(3)
        #expect(await flush.value == .durable(sequence: 1))
        await harness.advance(by: 500)

        #expect(await harness.waitForLocalCount(2))
        #expect(await harness.recorder.localRevisions() == [1, 2])
    }

    @Test func localCompletionCannotRestoreStateAfterATerminalFence() async throws {
        let harness = GatedAutosaveHarness(gatedNowCalls: [3])
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")

        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        let flush = Task { await harness.coordinator.flushLocal(session) }
        #expect(await harness.scheduler.waitForNowCall(3))

        #expect(await harness.coordinator.fence(session, reason: .send))
        await harness.scheduler.releaseNowCall(3)
        #expect(await flush.value == .durable(sequence: 1))
        await harness.drainTasks()

        #expect(await harness.coordinator.isTerminal(session.key))
        #expect(!(await harness.coordinator.stage(harness.snapshot(2, body: "stale"), in: session)))
    }

    @Test func cancelledDirectWaiterNeverExecutesAndDoesNotBlockItsFollower() async throws {
        let harness = AutosaveHarness()
        let key = DraftAutosaveKey(accountID: "account-a", draftID: "draft-a")
        let ownerGate = CoordinatorOperationGate()
        let recorder = DirectOperationRecorder()

        let owner = Task {
            try await harness.coordinator.performDirectOperation(for: key) {
                await recorder.record(.ownerStarted)
                await ownerGate.enterAndWait()
                return 1
            }
        }
        #expect(await ownerGate.waitUntilEntered())

        let cancelled = Task {
            await recorder.record(.cancelledAttempted)
            return try await harness.coordinator.performDirectOperation(for: key) {
                await recorder.record(.cancelledExecuted)
                return 2
            }
        }
        #expect(await recorder.waitFor(.cancelledAttempted))
        cancelled.cancel()

        let follower = Task {
            try await harness.coordinator.performDirectOperation(for: key) {
                await recorder.record(.followerExecuted)
                return 3
            }
        }
        await harness.drainTasks()
        await ownerGate.release()

        #expect(try await owner.value == 1)
        let cancellationWasTyped: Bool
        do {
            _ = try await cancelled.value
            cancellationWasTyped = false
        } catch is CancellationError {
            cancellationWasTyped = true
        } catch {
            cancellationWasTyped = false
        }
        #expect(cancellationWasTyped)
        #expect(try await follower.value == 3)
        #expect(await recorder.events() == [
            .ownerStarted,
            .cancelledAttempted,
            .followerExecuted,
        ])
    }

    @Test func nestedSameKeyDirectOperationReentersItsOwnerWithoutWaiting() async throws {
        let harness = AutosaveHarness()
        let key = DraftAutosaveKey(accountID: "account-a", draftID: "draft-a")
        let recorder = DirectOperationRecorder()

        let operation = Task {
            try await harness.coordinator.performDirectOperation(for: key) {
                await recorder.record(.nestedAttempted)
                let nested = try await harness.coordinator.performDirectOperation(for: key) {
                    await recorder.record(.nestedExecuted)
                    return 41
                }
                await recorder.record(.outerCompleted)
                return nested + 1
            }
        }

        let completed = await recorder.waitFor(.outerCompleted)
        if !completed {
            operation.cancel()
        }
        let result = try? await operation.value

        #expect(completed)
        #expect(result == 42)
        #expect(await recorder.events() == [
            .nestedAttempted,
            .nestedExecuted,
            .outerCompleted,
        ])
    }

    @Test func throwingNestedOwnerKeepsItsFollowerSerializedAndReleasesDepth() async throws {
        let harness = AutosaveHarness()
        let key = DraftAutosaveKey(accountID: "account-a", draftID: "draft-a")
        let outerGate = CoordinatorOperationGate()
        let recorder = DirectOperationRecorder()

        let outer = Task {
            try await harness.coordinator.performDirectOperation(for: key) {
                do {
                    _ = try await harness.coordinator.performDirectOperation(for: key) {
                        () async throws -> Int in
                        throw DirectOperationTestError.expected
                    }
                    Issue.record("Expected the nested owner to throw")
                } catch DirectOperationTestError.expected {
                    await recorder.record(.nestedFailureCaught)
                }
                await outerGate.enterAndWait()
                return 1
            }
        }
        #expect(await outerGate.waitUntilEntered())

        let follower = Task {
            try await harness.coordinator.performDirectOperation(for: key) {
                await recorder.record(.followerExecuted)
                return 2
            }
        }
        await harness.drainTasks()
        #expect(await recorder.events() == [.nestedFailureCaught])

        await outerGate.release()
        #expect(try await outer.value == 1)
        #expect(try await follower.value == 2)
        #expect(await recorder.events() == [
            .nestedFailureCaught,
            .followerExecuted,
        ])
    }

    @Test func heartbeatBoundsEachScanAndDefersAlreadyActiveKeysWithoutOverlap() async throws {
        let harness = AutosaveHarness()
        let rows = (0..<25).map { recoveryDraft(index: $0) }
        let source = DraftRecoveryBatchSource(rowsByAccount: ["account-a": rows])
        let gate = AutosaveGate()
        let recorder = DraftRecoveryRecorder(gate: gate)
        let load: DraftAutosaveCoordinator.LoadRecoveryBatch = { accountID, cursor, limit in
            try source.load(accountID: accountID, cursor: cursor, limit: limit)
        }
        let recover: DraftAutosaveCoordinator.RecoverDraft = { key in
            try await recorder.recover(key)
        }

        let first = await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-a",
            limit: 20,
            loadBatch: load,
            recover: recover
        )
        #expect(first == 20)
        #expect(await recorder.waitForStarts(20))

        let second = await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-a",
            limit: 20,
            loadBatch: load,
            recover: recover
        )
        #expect(second == 5)
        #expect(await recorder.waitForStarts(25))

        // The cursor wraps after exhaustion. Every still-active key coalesces
        // the repeated heartbeat instead of receiving another call later.
        let wrappedWhileActive = await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-a",
            limit: 20,
            loadBatch: load,
            recover: recover
        )
        #expect(wrappedWhileActive == 0)
        #expect(source.requestedLimits() == [20, 20, 20, 20])

        await gate.releaseAll()
        #expect(await recorder.waitForCompletions(25))
        await harness.drainTasks(200)
        #expect(await recorder.startedKeys().count == 25)
    }

    @Test func recoveryDemandQueuedBeforeFenceIsDiscardedForEveryFenceGeneration() async throws {
        let harness = AutosaveHarness()
        let recorder = DraftRecoveryRecorder()
        let recover: DraftAutosaveCoordinator.RecoverDraft = { key in
            try await recorder.recover(key)
        }

        for (index, fence) in RecoveryFenceFixture.allCases.enumerated() {
            let accountID = "account-\(index)"
            let draftID = "stale-recovery-\(index)"
            let session = await harness.open(accountID: accountID, draftID: draftID)
            let ownerGate = CoordinatorOperationGate()
            let owner = Task {
                try await harness.coordinator.performDirectOperation(for: session.key) {
                    await ownerGate.enterAndWait()
                }
            }
            #expect(await ownerGate.waitUntilEntered())

            #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
                accountID: accountID,
                loadBatch: { _, _, _ in [recoveryDraft(index: index, draftID: draftID)] },
                recover: recover
            ) == 0)

            switch fence {
            case .send:
                #expect(await harness.coordinator.fence(session, reason: .send))
            case .delete:
                #expect(await harness.coordinator.fence(session, reason: .delete))
            case .account:
                await harness.coordinator.fenceAccount(accountID)
            }
            await ownerGate.release()
            try await owner.value
        }

        await harness.drainTasks(200)
        #expect(await recorder.startedKeys().isEmpty)
    }

    @Test func terminalFencesAdmitOnlyTerminalRecoveryQueuedAfterFence() async throws {
        let harness = AutosaveHarness()
        let accountID = "account-terminal"
        let fixtures: [(draftID: String, fence: DraftAutosaveFenceReason, state: DraftSyncState)] = [
            ("send-dirty", .send, .dirty),
            ("delete-uncertain", .delete, .createUncertain),
            ("send-delete-pending", .send, .deletePending),
            ("send-tombstone", .send, .tombstoned),
            ("delete-tombstone", .delete, .tombstoned),
            ("delete-pending", .delete, .deletePending),
        ]
        for fixture in fixtures {
            let session = await harness.open(
                accountID: accountID,
                draftID: fixture.draftID
            )
            #expect(await harness.coordinator.fence(session, reason: fixture.fence))
        }
        let rows = fixtures.enumerated().map { index, fixture in
            recoveryDraft(
                index: index,
                draftID: fixture.draftID,
                syncState: fixture.state
            )
        }
        let recorder = DraftRecoveryRecorder()

        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            loadBatch: { _, _, _ in rows },
            recover: { key in try await recorder.recover(key) }
        ) == 3)
        #expect(await recorder.waitForCompletions(3))
        #expect(Set(await recorder.startedKeys()) == Set([
            DraftAutosaveKey(accountID: accountID, draftID: "send-tombstone"),
            DraftAutosaveKey(accountID: accountID, draftID: "delete-tombstone"),
            DraftAutosaveKey(accountID: accountID, draftID: "delete-pending"),
        ]))
    }

    @Test func terminalDemandAfterFenceReplacesStalePendingOrdinaryDemand() async throws {
        let harness = AutosaveHarness()
        let accountID = "account-transition"
        let draftID = "transition-draft"
        let session = await harness.open(accountID: accountID, draftID: draftID)
        let ownerGate = CoordinatorOperationGate()
        let owner = Task {
            try await harness.coordinator.performDirectOperation(for: session.key) {
                await ownerGate.enterAndWait()
            }
        }
        #expect(await ownerGate.waitUntilEntered())
        let recorder = DraftRecoveryRecorder()
        let recover: DraftAutosaveCoordinator.RecoverDraft = { key in
            try await recorder.recover(key)
        }

        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            loadBatch: { _, _, _ in [recoveryDraft(index: 0, draftID: draftID)] },
            recover: recover
        ) == 0)
        #expect(await harness.coordinator.fence(session, reason: .delete))
        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            loadBatch: { _, _, _ in [recoveryDraft(
                index: 0,
                draftID: draftID,
                syncState: .tombstoned
            )] },
            recover: recover
        ) == 0)

        await ownerGate.release()
        try await owner.value
        #expect(await recorder.waitForCompletions(1))
        #expect(await recorder.startedKeys() == [session.key])
    }

    @Test func terminalDemandAfterFenceQueuesBehindActiveOrdinaryRecovery() async throws {
        let harness = AutosaveHarness()
        let accountID = "account-active-transition"
        let draftID = "active-transition-draft"
        let session = await harness.open(accountID: accountID, draftID: draftID)
        let recoveryGate = AutosaveGate()
        let recorder = DraftRecoveryRecorder(gate: recoveryGate)
        let recover: DraftAutosaveCoordinator.RecoverDraft = { key in
            try await recorder.recover(key)
        }

        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            loadBatch: { _, _, _ in [recoveryDraft(index: 0, draftID: draftID)] },
            recover: recover
        ) == 0)
        #expect(await recorder.waitForStarts(1))

        #expect(await harness.coordinator.fence(session, reason: .delete))
        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            loadBatch: { _, _, _ in [recoveryDraft(
                index: 0,
                draftID: draftID,
                syncState: .tombstoned
            )] },
            recover: recover
        ) == 0)

        await recoveryGate.releaseAll()
        #expect(await recorder.waitForStarts(2))
        await recoveryGate.releaseAll()
        #expect(await recorder.waitForCompletions(2))
        #expect(await recorder.startedKeys() == [session.key, session.key])
    }

    @Test func heartbeatRecoveryConsumesPendingRemoteTimerWithoutSecondMutation() async throws {
        let harness = AutosaveHarness()
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")
        #expect(await harness.coordinator.stage(
            harness.snapshot(1, body: "one"),
            in: session
        ))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(1))

        let recoveryGate = AutosaveGate()
        let recorder = DraftRecoveryRecorder(gate: recoveryGate)
        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: session.key.accountID,
            loadBatch: { _, _, _ in [recoveryDraft(index: 0, draftID: session.key.draftID)] },
            recover: { key in try await recorder.recover(key) }
        ) == 0)
        #expect(await recorder.waitForStarts(1))
        await recoveryGate.releaseAll()
        #expect(await recorder.waitForCompletions(1))
        await harness.drainTasks(100)

        await harness.advance(by: 1_500)
        await harness.drainTasks(100)
        #expect(await harness.recorder.remoteStarts() == 0)
    }

    @Test func heartbeatDefersWhenANewerEditStagesBeforeRecoveryOwnership() async throws {
        let harness = GatedAutosaveHarness(gatedNowCalls: [5])
        let session = await harness.open(accountID: "account-a", draftID: "draft-a")
        #expect(await harness.coordinator.stage(harness.snapshot(1, body: "one"), in: session))
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(1))
        #expect(await harness.scheduler.waitForNowCall(4))

        let newerStage = Task {
            await harness.coordinator.stage(harness.snapshot(2, body: "two"), in: session)
        }
        #expect(await harness.scheduler.waitForNowCall(5))

        let selectionGate = RecoverySelectionStageGate()
        let releaseStage = Task.detached {
            await selectionGate.releaseStageAfterSelection(
                scheduler: harness.scheduler,
                nowCall: 5
            )
        }
        let recoveryGate = AutosaveGate()
        let recoveryRecorder = DraftRecoveryRecorder(gate: recoveryGate)
        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: session.key.accountID,
            loadBatch: { _, _, _ in
                selectionGate.selectAndWaitForStageRelease()
                return [recoveryDraft(index: 0, draftID: session.key.draftID)]
            },
            recover: { key in try await recoveryRecorder.recover(key) }
        ) == 0)
        #expect(await newerStage.value)
        await releaseStage.value
        await recoveryGate.releaseOne()
        await harness.drainTasks(100)

        #expect(await recoveryRecorder.startedKeys().isEmpty)
        await harness.advance(by: 500)
        #expect(await harness.waitForLocalCount(2))
        #expect(await harness.recorder.localBodies() == ["one", "two"])

        await harness.advance(by: 1_500)
        #expect(await harness.waitForRemoteStartCount(1))
        #expect(await harness.recorder.remoteBodies() == ["two"])
    }

    @Test func heartbeatCursorAdvancesPastPersistentFailureToTheRestOfTheBacklog() async throws {
        let harness = AutosaveHarness()
        let rows = (0..<22).map { recoveryDraft(index: $0) }
        let source = DraftRecoveryBatchSource(rowsByAccount: ["account-a": rows])
        let firstKey = DraftAutosaveKey(accountID: "account-a", draftID: rows[0].draftID)
        let recorder = DraftRecoveryRecorder(failingKeys: [firstKey])
        let load: DraftAutosaveCoordinator.LoadRecoveryBatch = { accountID, cursor, limit in
            try source.load(accountID: accountID, cursor: cursor, limit: limit)
        }
        let recover: DraftAutosaveCoordinator.RecoverDraft = { key in
            try await recorder.recover(key)
        }

        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-a",
            limit: 20,
            loadBatch: load,
            recover: recover
        ) == 20)
        #expect(await recorder.waitForCompletions(20))

        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-a",
            limit: 20,
            loadBatch: load,
            recover: recover
        ) == 2)
        #expect(await recorder.waitForCompletions(22))

        let starts = await recorder.startedKeys()
        #expect(starts.contains(DraftAutosaveKey(
            accountID: "account-a",
            draftID: rows[20].draftID
        )))
        #expect(starts.contains(DraftAutosaveKey(
            accountID: "account-a",
            draftID: rows[21].draftID
        )))
        #expect(source.requestedCursors().compactMap { $0?.draftID }.last == rows[19].draftID)
    }

    @Test func heartbeatRecoveryKeysRemainAccountIsolated() async throws {
        let harness = AutosaveHarness()
        let sharedDraftID = "shared-draft"
        let source = DraftRecoveryBatchSource(rowsByAccount: [
            "account-a": [recoveryDraft(index: 0, draftID: sharedDraftID)],
            "account-b": [recoveryDraft(index: 0, draftID: sharedDraftID)],
        ])
        let gate = AutosaveGate()
        let recorder = DraftRecoveryRecorder(gate: gate)
        let load: DraftAutosaveCoordinator.LoadRecoveryBatch = { accountID, cursor, limit in
            try source.load(accountID: accountID, cursor: cursor, limit: limit)
        }
        let recover: DraftAutosaveCoordinator.RecoverDraft = { key in
            try await recorder.recover(key)
        }

        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-a",
            limit: 20,
            loadBatch: load,
            recover: recover
        ) == 1)
        #expect(await harness.coordinator.scheduleRecoveryHeartbeat(
            accountID: "account-b",
            limit: 20,
            loadBatch: load,
            recover: recover
        ) == 1)
        #expect(await recorder.waitForStarts(2))
        #expect(Set(await recorder.startedKeys()) == Set([
            DraftAutosaveKey(accountID: "account-a", draftID: sharedDraftID),
            DraftAutosaveKey(accountID: "account-b", draftID: sharedDraftID),
        ]))

        await gate.releaseAll()
        #expect(await recorder.waitForCompletions(2))
    }
}

private struct AccountDurabilityEvent: Equatable, Sendable {
    let accountID: String
    let degraded: Bool
}

private actor AccountDurabilityEventRecorder {
    private var events: [AccountDurabilityEvent] = []

    func record(accountID: String, degraded: Bool) {
        events.append(AccountDurabilityEvent(accountID: accountID, degraded: degraded))
    }

    func waitForCount(_ expected: Int) async -> Bool {
        for _ in 0 ..< 100_000 {
            if events.count >= expected { return true }
            await Task.yield()
        }
        return false
    }

    func values() -> [AccountDurabilityEvent] { events }
}

private actor FailingOnceDraftPersistence {
    private var failed = false

    func persist(key _: DraftAutosaveKey, snapshot _: DraftAutosaveSnapshot) throws {
        if !failed {
            failed = true
            throw DirectOperationTestError.expected
        }
    }
}

private enum RecoveryFenceFixture: CaseIterable {
    case send
    case delete
    case account
}

private func recoveryDraft(
    index: Int,
    draftID: String? = nil,
    syncState: DraftSyncState = .dirty
) -> DraftRecord {
    let timestamp = Date(timeIntervalSince1970: TimeInterval(index))
    return DraftRecord(
        draftID: draftID ?? String(format: "draft-%03d", index),
        mode: .compose,
        threadID: nil,
        replyToRFCMessageID: nil,
        gmailDraftID: nil,
        to: [],
        cc: [],
        bcc: [],
        subject: "",
        bodyHTML: "",
        syncState: syncState,
        updatedAt: timestamp,
        createdAt: timestamp
    )
}

private final class DraftRecoveryBatchSource: @unchecked Sendable {
    private let lock = NSLock()
    private let rowsByAccount: [String: [DraftRecord]]
    private var requests: [(cursor: DraftRecoveryCursor?, limit: Int)] = []

    init(rowsByAccount: [String: [DraftRecord]]) {
        self.rowsByAccount = rowsByAccount
    }

    func load(
        accountID: String,
        cursor: DraftRecoveryCursor?,
        limit: Int
    ) throws -> [DraftRecord] {
        lock.withLock { requests.append((cursor, limit)) }
        let rows = rowsByAccount[accountID, default: []]
        let remaining: ArraySlice<DraftRecord>
        if let cursor,
           let index = rows.firstIndex(where: { DraftRecoveryCursor($0) == cursor }) {
            remaining = rows.suffix(from: rows.index(after: index))
        } else {
            remaining = rows[...]
        }
        return Array(remaining.prefix(limit))
    }

    func requestedLimits() -> [Int] {
        lock.withLock { requests.map(\.limit) }
    }

    func requestedCursors() -> [DraftRecoveryCursor?] {
        lock.withLock { requests.map(\.cursor) }
    }
}

private actor DraftRecoveryRecorder {
    private let gate: AutosaveGate?
    private let failingKeys: Set<DraftAutosaveKey>
    private var starts: [DraftAutosaveKey] = []
    private var completions = 0

    init(
        gate: AutosaveGate? = nil,
        failingKeys: Set<DraftAutosaveKey> = []
    ) {
        self.gate = gate
        self.failingKeys = failingKeys
    }

    func recover(_ key: DraftAutosaveKey) async throws {
        starts.append(key)
        defer { completions += 1 }
        if failingKeys.contains(key) {
            throw DirectOperationTestError.expected
        }
        if let gate { await gate.wait() }
    }

    func waitForStarts(_ count: Int) async -> Bool {
        for _ in 0..<100_000 {
            if starts.count >= count { return true }
            await Task.yield()
        }
        return false
    }

    func waitForCompletions(_ count: Int) async -> Bool {
        for _ in 0..<100_000 {
            if completions >= count { return true }
            await Task.yield()
        }
        return false
    }

    func startedKeys() -> [DraftAutosaveKey] { starts }
}

private struct AutosaveHarness {
    let scheduler = ManualDraftAutosaveScheduler()
    let recorder: DraftAutosaveRecorder
    let coordinator: DraftAutosaveCoordinator

    init(
        localGate: CountingAutosaveGate? = nil,
        remoteGate: AutosaveGate? = nil
    ) {
        let recorder = DraftAutosaveRecorder(localGate: localGate, remoteGate: remoteGate)
        self.recorder = recorder
        coordinator = DraftAutosaveCoordinator(
            scheduler: scheduler,
            persistLocal: { key, snapshot in
                try await recorder.persistLocal(key: key, snapshot: snapshot)
            },
            synchronizeRemote: { key, snapshot in
                try await recorder.synchronizeRemote(key: key, snapshot: snapshot)
            },
            publishLocalMeasurement: { measurement in
                await recorder.recordLocalMeasurement(measurement)
            }
        )
    }

    func open(accountID: String, draftID: String) async -> DraftAutosaveSession {
        let result = await coordinator.begin(
            accountID: accountID,
            draftID: draftID,
            slot: .compose
        )
        guard case .opened(let session) = result else {
            Issue.record("Expected a newly opened autosave session")
            fatalError("unreachable")
        }
        return session
    }

    func snapshot(
        _ revision: UInt64,
        draftID: String = "draft-a",
        body: String
    ) -> DraftAutosaveSnapshot {
        DraftAutosaveSnapshot(
            request: DraftSaveRequest(
                draftID: draftID,
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["person@example.com"],
                cc: [],
                bcc: [],
                subject: "Subject",
                bodyHTML: body
            ),
            revision: revision
        )
    }

    func advance(by milliseconds: Int64) async {
        await scheduler.advance(by: milliseconds)
        await drainTasks()
    }

    func drainTasks(_ count: Int = 20) async {
        for _ in 0 ..< count {
            await Task.yield()
        }
    }

    func waitForLocalCount(_ expected: Int) async -> Bool {
        await wait(for: .localCount(expected))
    }

    func waitForRemoteStartCount(_ expected: Int) async -> Bool {
        await wait(for: .remoteStartCount(expected))
    }

    func waitForLocalBody(_ expected: String) async -> Bool {
        await wait(for: .localBody(expected))
    }

    func waitForMeasurementCount(_ expected: Int) async -> Bool {
        await wait(for: .measurementCount(expected))
    }

    private func wait(for condition: DraftAutosaveRecorder.Condition) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await recorder.wait(for: condition)
            }
            group.addTask {
                for _ in 0 ..< 100_000 {
                    guard !Task.isCancelled else { return false }
                    await Task.yield()
                }
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }
}

private struct GatedAutosaveHarness {
    let scheduler: GatedNowDraftAutosaveScheduler
    let recorder: DraftAutosaveRecorder
    let coordinator: DraftAutosaveCoordinator

    init(gatedNowCalls: Set<Int>) {
        let scheduler = GatedNowDraftAutosaveScheduler(gatedNowCalls: gatedNowCalls)
        let recorder = DraftAutosaveRecorder(remoteGate: nil)
        self.scheduler = scheduler
        self.recorder = recorder
        coordinator = DraftAutosaveCoordinator(
            scheduler: scheduler,
            persistLocal: { key, snapshot in
                try await recorder.persistLocal(key: key, snapshot: snapshot)
            },
            synchronizeRemote: { key, snapshot in
                try await recorder.synchronizeRemote(key: key, snapshot: snapshot)
            }
        )
    }

    func open(accountID: String, draftID: String) async -> DraftAutosaveSession {
        let result = await coordinator.begin(
            accountID: accountID,
            draftID: draftID,
            slot: .compose
        )
        guard case .opened(let session) = result else {
            Issue.record("Expected a newly opened autosave session")
            fatalError("unreachable")
        }
        return session
    }

    func snapshot(_ revision: UInt64, body: String) -> DraftAutosaveSnapshot {
        DraftAutosaveSnapshot(
            request: DraftSaveRequest(
                draftID: "draft-a",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["person@example.com"],
                cc: [],
                bcc: [],
                subject: "Subject",
                bodyHTML: body
            ),
            revision: revision
        )
    }

    func advance(by milliseconds: Int64) async {
        await scheduler.advance(by: milliseconds)
        await drainTasks()
    }

    func drainTasks(_ count: Int = 40) async {
        for _ in 0 ..< count {
            await Task.yield()
        }
    }

    func waitForLocalCount(_ expected: Int) async -> Bool {
        for _ in 0 ..< 100_000 {
            if await recorder.localCount() >= expected { return true }
            await Task.yield()
        }
        return false
    }

    func waitForRemoteStartCount(_ expected: Int) async -> Bool {
        for _ in 0 ..< 100_000 {
            if await recorder.remoteStarts() >= expected { return true }
            await Task.yield()
        }
        return false
    }
}

private actor ManualDraftAutosaveScheduler: DraftAutosaveScheduling {
    private struct Waiter {
        let deadline: Int64
        let continuation: CheckedContinuation<Void, Never>
    }

    private var currentMilliseconds: Int64 = 0
    private var waiters: [UUID: Waiter] = [:]

    func nowMilliseconds() -> Int64 {
        currentMilliseconds
    }

    func sleep(untilMilliseconds deadline: Int64) async throws {
        if deadline <= currentMilliseconds {
            try Task.checkCancellation()
            return
        }
        let id = UUID()
        await withCheckedContinuation { continuation in
            waiters[id] = Waiter(deadline: deadline, continuation: continuation)
        }
        try Task.checkCancellation()
    }

    func advance(by milliseconds: Int64) {
        currentMilliseconds += milliseconds
        let ready = waiters.filter { $0.value.deadline <= currentMilliseconds }
        for id in ready.keys {
            waiters.removeValue(forKey: id)?.continuation.resume()
        }
    }
}

private actor GatedNowDraftAutosaveScheduler: DraftAutosaveScheduling {
    private struct SleepWaiter {
        let deadline: Int64
        let continuation: CheckedContinuation<Void, Never>
    }

    private let gatedNowCalls: Set<Int>
    private var currentMilliseconds: Int64 = 0
    private var nowCallCount = 0
    private var nowContinuations: [Int: CheckedContinuation<Void, Never>] = [:]
    private var sleepWaiters: [UUID: SleepWaiter] = [:]

    init(gatedNowCalls: Set<Int>) {
        self.gatedNowCalls = gatedNowCalls
    }

    func nowMilliseconds() async -> Int64 {
        nowCallCount += 1
        let call = nowCallCount
        if gatedNowCalls.contains(call) {
            await withCheckedContinuation { nowContinuations[call] = $0 }
        }
        return currentMilliseconds
    }

    func sleep(untilMilliseconds deadline: Int64) async throws {
        if deadline <= currentMilliseconds {
            try Task.checkCancellation()
            return
        }
        let id = UUID()
        await withCheckedContinuation { continuation in
            sleepWaiters[id] = SleepWaiter(deadline: deadline, continuation: continuation)
        }
        try Task.checkCancellation()
    }

    func waitForNowCall(_ expected: Int) async -> Bool {
        for _ in 0 ..< 100_000 {
            if nowCallCount >= expected { return true }
            await Task.yield()
        }
        return false
    }

    func releaseNowCall(_ call: Int) {
        nowContinuations.removeValue(forKey: call)?.resume()
    }

    func advance(by milliseconds: Int64) {
        currentMilliseconds += milliseconds
        let ready = sleepWaiters.filter { $0.value.deadline <= currentMilliseconds }
        for id in ready.keys {
            sleepWaiters.removeValue(forKey: id)?.continuation.resume()
        }
    }
}

private actor CoordinatorOperationGate {
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters.removeAll()
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilEntered() async -> Bool {
        if entered { return true }
        await withCheckedContinuation { enteredWaiters.append($0) }
        return true
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor DirectOperationRecorder {
    enum Event: Equatable, Sendable {
        case ownerStarted
        case cancelledAttempted
        case cancelledExecuted
        case followerExecuted
        case nestedAttempted
        case nestedExecuted
        case outerCompleted
        case nestedFailureCaught
    }

    private var recordedEvents: [Event] = []

    func record(_ event: Event) {
        recordedEvents.append(event)
    }

    func waitFor(_ event: Event) async -> Bool {
        for _ in 0 ..< 100_000 {
            if recordedEvents.contains(event) { return true }
            await Task.yield()
        }
        return false
    }

    func events() -> [Event] {
        recordedEvents
    }
}

private enum DirectOperationTestError: Error {
    case expected
}

private final class RecoverySelectionStageGate: @unchecked Sendable {
    private let selection = DispatchSemaphore(value: 0)
    private let stageReleased = DispatchSemaphore(value: 0)

    func releaseStageAfterSelection(
        scheduler: GatedNowDraftAutosaveScheduler,
        nowCall: Int
    ) async {
        waitForSelection()
        await scheduler.releaseNowCall(nowCall)
        stageReleased.signal()
    }

    func selectAndWaitForStageRelease() {
        selection.signal()
        stageReleased.wait()
    }

    private func waitForSelection() {
        selection.wait()
    }
}

private actor AutosaveGate {
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func releaseOne() {
        guard !waiters.isEmpty else {
            permits += 1
            return
        }
        waiters.removeFirst().resume()
    }

    func releaseAll() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private actor CountingAutosaveGate {
    private struct StartWaiter {
        let count: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var starts = 0
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var startWaiters: [StartWaiter] = []

    func enterAndWait() async {
        starts += 1
        let ready = startWaiters.filter { $0.count <= starts }
        startWaiters.removeAll { $0.count <= starts }
        ready.forEach { $0.continuation.resume(returning: true) }
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func waitForStart(_ count: Int) async -> Bool {
        if starts >= count { return true }
        return await withCheckedContinuation { continuation in
            startWaiters.append(StartWaiter(count: count, continuation: continuation))
        }
    }

    func releaseOne() {
        guard !waiters.isEmpty else {
            permits += 1
            return
        }
        waiters.removeFirst().resume()
    }

    func startCount() -> Int { starts }
}

private actor LocalFlushResultRecorder {
    private var recorded: [DraftAutosaveLocalFlushResult] = []

    func record(_ result: DraftAutosaveLocalFlushResult) {
        recorded.append(result)
    }

    func values() -> [DraftAutosaveLocalFlushResult] { recorded }
}

private actor DraftAutosaveRecorder {
    enum Condition: Sendable {
        case localCount(Int)
        case remoteStartCount(Int)
        case localBody(String)
        case measurementCount(Int)
    }

    private struct Waiter {
        let condition: Condition
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let localGate: CountingAutosaveGate?
    private let remoteGate: AutosaveGate?
    private var localSnapshots: [DraftAutosaveSnapshot] = []
    private var remoteSnapshots: [DraftAutosaveSnapshot] = []
    private var remoteStartCount = 0
    private var activeRemoteByKey: [DraftAutosaveKey: Int] = [:]
    private var maximumRemoteByKey: [DraftAutosaveKey: Int] = [:]
    private var totalActiveRemote = 0
    private var maximumTotalRemote = 0
    private var measurements: [DraftAutosaveLocalMeasurement] = []
    private var waiters: [UUID: Waiter] = [:]
    private var cancelledWaiterIDs: Set<UUID> = []

    init(
        localGate: CountingAutosaveGate? = nil,
        remoteGate: AutosaveGate?
    ) {
        self.localGate = localGate
        self.remoteGate = remoteGate
    }

    func persistLocal(key _: DraftAutosaveKey, snapshot: DraftAutosaveSnapshot) async throws {
        if let localGate {
            await localGate.enterAndWait()
        }
        localSnapshots.append(snapshot)
        resolveWaiters()
    }

    func synchronizeRemote(key: DraftAutosaveKey, snapshot: DraftAutosaveSnapshot) async throws {
        remoteStartCount += 1
        activeRemoteByKey[key, default: 0] += 1
        maximumRemoteByKey[key] = max(
            maximumRemoteByKey[key, default: 0],
            activeRemoteByKey[key, default: 0]
        )
        totalActiveRemote += 1
        maximumTotalRemote = max(maximumTotalRemote, totalActiveRemote)
        resolveWaiters()

        if let remoteGate {
            await remoteGate.wait()
        }

        remoteSnapshots.append(snapshot)
        activeRemoteByKey[key, default: 0] -= 1
        totalActiveRemote -= 1
    }

    func recordLocalMeasurement(_ measurement: DraftAutosaveLocalMeasurement) {
        measurements.append(measurement)
        resolveWaiters()
    }

    func wait(for condition: Condition) async -> Bool {
        if isSatisfied(condition) { return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if cancelledWaiterIDs.remove(id) != nil {
                    continuation.resume(returning: false)
                } else if isSatisfied(condition) {
                    continuation.resume(returning: true)
                } else {
                    waiters[id] = Waiter(condition: condition, continuation: continuation)
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: id)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.continuation.resume(returning: false)
        } else {
            cancelledWaiterIDs.insert(id)
        }
    }

    private func resolveWaiters() {
        let satisfiedIDs = waiters.compactMap { id, waiter in
            isSatisfied(waiter.condition) ? id : nil
        }
        for id in satisfiedIDs {
            waiters.removeValue(forKey: id)?.continuation.resume(returning: true)
        }
    }

    private func isSatisfied(_ condition: Condition) -> Bool {
        switch condition {
        case .localCount(let count):
            localSnapshots.count >= count
        case .remoteStartCount(let count):
            remoteStartCount >= count
        case .localBody(let body):
            localSnapshots.contains { $0.request.bodyHTML == body }
        case .measurementCount(let count):
            measurements.count >= count
        }
    }

    func localRevisions() -> [UInt64] { localSnapshots.map(\.revision) }
    func remoteRevisions() -> [UInt64] { remoteSnapshots.map(\.revision) }
    func localBodies() -> [String] { localSnapshots.map(\.request.bodyHTML) }
    func remoteBodies() -> [String] { remoteSnapshots.map(\.request.bodyHTML) }
    func localMeasurements() -> [DraftAutosaveLocalMeasurement] { measurements }
    func localCount() -> Int { localSnapshots.count }
    func remoteStarts() -> Int { remoteStartCount }
    func maximumRemoteConcurrency(for key: DraftAutosaveKey) -> Int { maximumRemoteByKey[key, default: 0] }
    func maximumTotalRemoteConcurrency() -> Int { maximumTotalRemote }
}
