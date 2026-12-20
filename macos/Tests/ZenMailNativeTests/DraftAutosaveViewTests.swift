// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Draft Autosave View Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Draft autosave view state")
struct DraftAutosaveViewTests {
    @Test func repliesToDifferentMessagesNeverResumeTheSameDraftSlot() {
        let first = DraftEditorSlot.reply(
            threadID: "thread-a",
            mode: .reply,
            targetMessageID: "message-1"
        )
        let second = DraftEditorSlot.reply(
            threadID: "thread-a",
            mode: .reply,
            targetMessageID: "message-2"
        )

        #expect(first != second)
    }

    @Test func composeMachineSeedIsEmptyUntilAPersistedFieldDiffers() {
        let signatureHTML = "<p>Signature</p>"
        let machineSeed = request(
            draftID: "compose-a",
            mode: .compose,
            bodyHTML: signatureHTML
        )
        let authored = request(
            draftID: "compose-a",
            mode: .compose,
            bodyHTML: "<p>Authored</p>\(signatureHTML)"
        )

        #expect(!ComposeDraftPersistenceCapture.hasPersistedUserContent(
            machineSeed,
            machineSeedBodyHTML: signatureHTML,
            bodyProvenance: .machineSeed
        ))
        #expect(ComposeDraftPersistenceCapture.hasPersistedUserContent(
            authored,
            machineSeedBodyHTML: signatureHTML,
            bodyProvenance: .machineSeed
        ))
    }

    @Test func composeAndReplyMutationsSubmitEveryEditableSnapshotField() {
        let attachment = OutgoingAttachment(
            id: "attachment",
            filename: "notes.txt",
            mimeType: "text/plain",
            byteCount: 5
        )
        let compose = ComposeDraftPersistenceCapture(
            accountID: "account-a",
            draftID: "compose-a"
        ).request(
            to: ["to@example.com"],
            cc: ["cc@example.com"],
            bcc: ["bcc@example.com"],
            subject: "Complete",
            bodyHTML: "<p>Compose</p>",
            attachments: [attachment]
        )
        let reply = ReplyDraftPersistenceCapture(
            draftID: "reply-a",
            mode: .replyAll,
            threadID: "thread-a",
            replyToRFCMessageID: "<reply@example.com>",
            subject: "Re: Complete"
        ).request(
            to: ["to@example.com"],
            cc: ["cc@example.com"],
            bcc: ["bcc@example.com"],
            bodyHTML: "<p>Reply</p>",
            attachments: [attachment]
        )

        var composeState = DraftEditorRevisionState(
            baseline: emptyRequest(draftID: "compose-a", mode: .compose),
            restorationPending: false
        )
        var replyState = DraftEditorRevisionState(
            baseline: emptyRequest(
                draftID: "reply-a",
                mode: .replyAll,
                threadID: "thread-a",
                replyToRFCMessageID: "<reply@example.com>",
                subject: "Re: Complete"
            ),
            restorationPending: false
        )

        let composeSnapshot = composeState.recordUserMutation(compose)
        let replySnapshot = replyState.recordUserMutation(reply)
        #expect(composeSnapshot == DraftAutosaveSnapshot(
            request: compose,
            revision: 1
        ))
        #expect(replySnapshot == DraftAutosaveSnapshot(
            request: reply,
            revision: 1
        ))
        #expect(compose.to == reply.to)
        #expect(compose.cc == reply.cc)
        #expect(compose.bcc == reply.bcc)
        #expect(compose.attachments == reply.attachments)
        #expect(compose.threadID == nil)
        #expect(reply.threadID == "thread-a")
        #expect(reply.replyToRFCMessageID == "<reply@example.com>")
    }

    @Test func restorationEstablishesABaselineWithoutStagingAnEdit() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        let restored = request(
            draftID: "draft-a",
            mode: .compose,
            to: ["restored@example.com"],
            subject: "Restored",
            bodyHTML: "<p>Restored</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: true
        )

        let accepted = state.acceptRestoration(restored)
        let unchanged = state.recordUserMutation(restored)
        #expect(accepted)
        #expect(state.revision == 0)
        #expect(state.latestSnapshot == nil)
        #expect(unchanged == nil)
    }

    @Test func aUserEditDefeatsALateRestore() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        let user = request(
            draftID: "draft-a",
            mode: .compose,
            subject: "User wins",
            bodyHTML: "<p>User wins</p>"
        )
        let restored = request(
            draftID: "draft-a",
            mode: .compose,
            subject: "Stale restore",
            bodyHTML: "<p>Stale restore</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: true
        )

        let userSnapshot = state.recordUserMutation(user)

        #expect(userSnapshot?.revision == 1)
        let accepted = state.acceptRestoration(restored)
        #expect(!accepted)
        #expect(state.latestSnapshot == userSnapshot)
    }

    @Test func aProgrammaticBaselineCannotEraseAnExistingUserRevision() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        let user = request(
            draftID: "draft-a",
            mode: .compose,
            bodyHTML: "<p>User content</p>"
        )
        let signatureReplacement = request(
            draftID: "draft-a",
            mode: .compose,
            bodyHTML: "<p>User content</p><p>New signature</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: false
        )

        let userSnapshot = state.recordUserMutation(user)
        state.establishProgrammaticBaseline(signatureReplacement)
        let replacementSnapshot = state.recordUserMutation(signatureReplacement)

        #expect(userSnapshot?.revision == 1)
        #expect(replacementSnapshot == DraftAutosaveSnapshot(
            request: signatureReplacement,
            revision: 2
        ))
        #expect(state.latestSnapshot == replacementSnapshot)
    }

    @Test func programmaticBaselineReportsWhetherTheEditorCanAdoptIt() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        let signature = request(
            draftID: "draft-a",
            mode: .compose,
            bodyHTML: "<p>Signature</p>"
        )
        let authored = request(
            draftID: "draft-a",
            mode: .compose,
            bodyHTML: "<p>Authored</p><p>Signature</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: false
        )

        let adopted = state.establishProgrammaticBaseline(signature)
        #expect(state.recordUserMutation(authored)?.revision == 1)
        let rejected = state.establishProgrammaticBaseline(initial)
        #expect(adopted)
        #expect(!rejected)
    }

    @Test func closeBeforeRestoreNeverDeletesTheDurableDraft() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: true
        )

        let close = state.close(isEmpty: true)

        #expect(!close.deleteDurableDraft)
        #expect(close.latestSnapshot == nil)
        let accepted = state.acceptRestoration(request(
            draftID: "draft-a",
            mode: .compose,
            subject: "Too late"
        ))
        #expect(!accepted)
    }

    @Test func restoreFailureCannotDeleteAnUntouchedDurableDraft() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: true
        )

        state.failRestoration()
        let close = state.close(isEmpty: true)

        #expect(!close.deleteDurableDraft)
    }

    @Test func aResolvedEmptyUntouchedEditorUsesTheDeletePath() {
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: true
        )
        let accepted = state.acceptRestoration(initial)
        #expect(accepted)

        let close = state.close(isEmpty: true)

        #expect(close.deleteDurableDraft)
    }

    @Test func restoredAttachmentsAreBaselineAndUserAddRemoveAdvancesSnapshots() {
        let restoredAttachment = attachment("restored")
        let addedAttachment = attachment("added")
        let initial = emptyRequest(draftID: "draft-a", mode: .compose)
        let restored = request(
            draftID: "draft-a",
            mode: .compose,
            attachments: [restoredAttachment]
        )
        let added = request(
            draftID: "draft-a",
            mode: .compose,
            attachments: [restoredAttachment, addedAttachment]
        )
        let removed = request(
            draftID: "draft-a",
            mode: .compose,
            attachments: [addedAttachment]
        )
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: true
        )

        let accepted = state.acceptRestoration(restored)
        let restorationSnapshot = state.latestSnapshot
        let addedSnapshot = state.recordUserMutation(added)
        let removedSnapshot = state.recordUserMutation(removed)
        #expect(accepted)
        #expect(restorationSnapshot == nil)
        #expect(addedSnapshot?.revision == 1)
        #expect(addedSnapshot?.request.attachments == [restoredAttachment, addedAttachment])
        #expect(removedSnapshot?.revision == 2)
        #expect(state.latestSnapshot?.request.attachments == [addedAttachment])
    }

    @Test func meaningfulUntouchedProgrammaticContentStagesARevisionZeroSnapshotOnClose() {
        let mailto = request(
            draftID: "compose-a",
            mode: .compose,
            to: ["person@example.com"],
            subject: "Prefilled",
            bodyHTML: "<p>Meaningful prefill</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: mailto,
            restorationPending: false
        )

        let close = state.close(isEmpty: false)

        #expect(close.latestSnapshot == DraftAutosaveSnapshot(
            request: mailto,
            revision: 0
        ))
        #expect(!close.deleteDurableDraft)
    }

    @Test func signatureOnlyUntouchedContentStillDeletesWithoutStaging() {
        let signatureOnly = request(
            draftID: "compose-a",
            mode: .compose,
            bodyHTML: "<p>Signature</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: signatureOnly,
            restorationPending: false
        )

        let close = state.close(isEmpty: true)

        #expect(close.latestSnapshot == nil)
        #expect(close.deleteDurableDraft)
    }

    @MainActor
    @Test func restoredHTMLOnlyComposeClosesWithAFullSnapshotAndNeverDeletes() async throws {
        let harness = DraftLifecycleOperationsHarness()
        let identity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "compose:restored",
            slot: .compose
        )
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await sessionTask.value)
        let restored = request(
            draftID: identity.draftID,
            mode: .compose,
            bodyHTML: "<p>Persisted body only</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: emptyRequest(draftID: identity.draftID, mode: .compose),
            restorationPending: true
        )
        let accepted = state.acceptRestoration(restored)
        #expect(accepted)
        let hasPersistedContent = ComposeDraftPersistenceCapture.hasPersistedUserContent(
            restored,
            machineSeedBodyHTML: restored.bodyHTML,
            bodyProvenance: .persisted
        )

        let plan = state.close(isEmpty: !hasPersistedContent)
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: plan,
            identity: identity,
            sessionTask: sessionTask,
            after: nil,
            operations: harness.operations
        )
        _ = await teardown.localBoundary.value
        await harness.deleteGate.release()
        await teardown.remoteCleanup?.value

        let expectedSnapshot = DraftAutosaveSnapshot(request: restored, revision: 0)
        #expect(plan.latestSnapshot == expectedSnapshot)
        #expect(!plan.deleteDurableDraft)
        #expect(await harness.recorder.stagedSnapshots() == [expectedSnapshot])
        #expect(await harness.recorder.retiredDraftIDs().isEmpty)
        #expect(await harness.recorder.deletedDraftIDs().isEmpty)
    }

    @MainActor
    @Test func successfulCloseReportsTheExactDurableSnapshotAndSequence() async throws {
        let harness = DraftLifecycleOperationsHarness()
        let identity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "compose:durable",
            slot: .compose
        )
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await sessionTask.value)
        let snapshot = DraftAutosaveSnapshot(
            request: request(
                draftID: identity.draftID,
                mode: .compose,
                bodyHTML: "<p>Durable</p>"
            ),
            revision: 0
        )

        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: DraftEditorClosePlan(
                latestSnapshot: snapshot,
                deleteDurableDraft: false
            ),
            identity: identity,
            sessionTask: sessionTask,
            after: nil,
            operations: harness.operations
        )

        #expect(await teardown.localBoundary.value == .durable(
            identity: identity,
            snapshot: snapshot,
            sequence: 1
        ))
        #expect(await DraftEditorLifecycleOrchestrator.restore(
            identity: identity,
            after: teardown.localBoundary,
            operations: harness.operations
        ).value == .persisted(.success(nil)))
    }

    @MainActor
    @Test func localFailureRetriesThenReopenRetainsSnapshotWithoutAwaitingRemoteCleanup() async throws {
        let recoveryIdentity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "compose:recovery",
            slot: .compose
        )
        let staleRequest = request(
            draftID: recoveryIdentity.draftID,
            mode: .compose,
            bodyHTML: "<p>Stale persisted body</p>"
        )
        let failingPersistence = ViewFailingDraftPersistence(staleRequest: staleRequest)
        let harness = DraftLifecycleOperationsHarness(
            failingPersistence: failingPersistence
        )

        let deletionIdentity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "compose:old-empty",
            slot: .compose
        )
        let deletionSessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: deletionIdentity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await deletionSessionTask.value)
        let deletionTeardown = DraftEditorLifecycleOrchestrator.close(
            plan: DraftEditorClosePlan(latestSnapshot: nil, deleteDurableDraft: true),
            identity: deletionIdentity,
            sessionTask: deletionSessionTask,
            after: nil,
            operations: harness.operations
        )
        #expect(await deletionTeardown.localBoundary.value == .retired(
            identity: deletionIdentity
        ))
        #expect(await harness.deleteGate.waitForStart())

        let recoverySessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: recoveryIdentity,
            takeover: true,
            after: deletionTeardown.localBoundary,
            operations: harness.operations
        )
        _ = try #require(await recoverySessionTask.value)
        let authoritativeSnapshot = DraftAutosaveSnapshot(
            request: request(
                draftID: recoveryIdentity.draftID,
                mode: .compose,
                bodyHTML: "<p>Authoritative in-memory body</p>"
            ),
            revision: 1
        )
        let recoveryTeardown = DraftEditorLifecycleOrchestrator.close(
            plan: DraftEditorClosePlan(
                latestSnapshot: authoritativeSnapshot,
                deleteDurableDraft: false
            ),
            identity: recoveryIdentity,
            sessionTask: recoverySessionTask,
            after: deletionTeardown.localBoundary,
            operations: harness.operations
        )
        #expect(await failingPersistence.waitForFirstAttempt())

        let reopenedSessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: recoveryIdentity,
            takeover: true,
            after: recoveryTeardown.localBoundary,
            operations: harness.operations
        )
        let restoreTask = DraftEditorLifecycleOrchestrator.restore(
            identity: recoveryIdentity,
            after: recoveryTeardown.localBoundary,
            operations: harness.operations
        )
        #expect(await harness.recorder.restoredDraftIDs().isEmpty)

        await failingPersistence.releaseFirstFailure()
        let boundary = await recoveryTeardown.localBoundary.value
        _ = try #require(await reopenedSessionTask.value)
        let restore = await restoreTask.value

        #expect(boundary == .recovery(
            identity: recoveryIdentity,
            snapshot: authoritativeSnapshot
        ))
        #expect(await failingPersistence.attemptCount() >= 2)
        #expect(restore == .retained(authoritativeSnapshot))
        #expect(await harness.recorder.restoredDraftIDs().isEmpty)
        #expect(!(await harness.recorder.retiredDraftIDs().contains(recoveryIdentity.draftID)))
        #expect(await harness.recorder.deletedDraftIDs() == [deletionIdentity.draftID])
        #expect(!(await harness.deleteGate.isReleased()))

        await harness.deleteGate.release()
        await deletionTeardown.remoteCleanup?.value
    }

    @MainActor
    @Test func composeDiscardFailurePreservesRetainedAttachmentStaging() async throws {
        try await assertDiscardFailurePreservesRetainedAttachmentStaging(
            identity: DraftEditorLifecycleIdentity(
                accountID: "account-a",
                draftID: "compose:discard-recovery",
                slot: .compose
            ),
            mode: .compose,
            threadID: nil,
            retainedAttachment: attachment("compose-retained")
        )
    }

    @MainActor
    @Test func replyDiscardFailurePreservesRetainedAttachmentStaging() async throws {
        try await assertDiscardFailurePreservesRetainedAttachmentStaging(
            identity: DraftEditorLifecycleIdentity(
                accountID: "account-a",
                draftID: "reply:discard-recovery",
                slot: .reply(threadID: "thread-a", mode: .reply, targetMessageID: nil)
            ),
            mode: .reply,
            threadID: "thread-a",
            retainedAttachment: attachment("reply-retained")
        )
    }

    @MainActor
    @Test func cancellationDuringSuspendedRetirementCannotAuthorizeRemoteDelete() async throws {
        let retirementGate = ViewRetirementGate()
        let harness = DraftLifecycleOperationsHarness(
            retirementGate: retirementGate,
            blockRemoteDelete: false
        )
        let identity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "compose:cancelled-retirement",
            slot: .compose
        )
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await sessionTask.value)
        let snapshot = DraftAutosaveSnapshot(
            request: request(
                draftID: identity.draftID,
                mode: .compose,
                bodyHTML: "<p>Recover after cancellation</p>",
                attachments: [attachment("cancelled-retirement")]
            ),
            revision: 1
        )
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: DraftEditorClosePlan(
                latestSnapshot: snapshot,
                deleteDurableDraft: true
            ),
            identity: identity,
            sessionTask: sessionTask,
            after: nil,
            operations: harness.operations
        )

        #expect(await retirementGate.waitForStart())
        teardown.localBoundary.cancel()
        await retirementGate.release()
        let boundary = await teardown.localBoundary.value
        await teardown.remoteCleanup?.value

        #expect(boundary == .recovery(identity: identity, snapshot: snapshot))
        #expect(await harness.recorder.deletedDraftIDs().isEmpty)
    }

    @Test func supersedingBeforeProgrammaticResetRejectsTheClearedSnapshot() {
        let initial = emptyRequest(draftID: "compose-a", mode: .compose)
        let authored = request(
            draftID: "compose-a",
            mode: .compose,
            to: ["person@example.com"],
            bodyHTML: "<p>Authored</p>"
        )
        var state = DraftEditorRevisionState(
            baseline: initial,
            restorationPending: false
        )
        #expect(state.recordUserMutation(authored)?.revision == 1)

        state.supersede()

        #expect(state.isClosed)
        #expect(state.recordUserMutation(initial) == nil)
        #expect(state.latestSnapshot?.request == authored)
    }

    @Test func replyDisclosureAloneIsNotPersistedUserContent() {
        let baseline = request(
            draftID: "reply-a",
            mode: .reply,
            threadID: "thread-a",
            replyToRFCMessageID: "<message@example.com>",
            to: ["person@example.com"],
            subject: "Re: Subject",
            bodyHTML: "<p>Signature</p>"
        )

        #expect(!ReplyDraftPersistenceCapture.hasPersistedUserContent(
            current: baseline,
            baseline: baseline
        ))
        #expect(ReplyDraftPersistenceCapture.hasPersistedUserContent(
            current: request(
                draftID: "reply-a",
                mode: .reply,
                threadID: "thread-a",
                replyToRFCMessageID: "<message@example.com>",
                to: ["person@example.com"],
                cc: ["copy@example.com"],
                subject: "Re: Subject",
                bodyHTML: "<p>Signature</p>"
            ),
            baseline: baseline
        ))
    }

    @MainActor
    @Test func emptyDiscardThenReopenUsesAFreshIdentityAndStagesWhileRemoteDeleteIsBlocked() async throws {
        let harness = DraftLifecycleOperationsHarness()
        let firstIdentity = DraftEditorLifecycleOrchestrator.freshIdentity(
            accountID: "account-a",
            slot: .compose,
            prefix: "compose",
            uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )
        let firstSessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: firstIdentity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await firstSessionTask.value)

        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: DraftEditorClosePlan(latestSnapshot: nil, deleteDurableDraft: true),
            identity: firstIdentity,
            sessionTask: firstSessionTask,
            after: nil,
            operations: harness.operations
        )
        _ = await teardown.localBoundary.value
        #expect(await harness.deleteGate.waitForStart())

        let secondIdentity = DraftEditorLifecycleOrchestrator.freshIdentity(
            accountID: "account-a",
            slot: .compose,
            prefix: "compose",
            uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        )
        let secondSessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: secondIdentity,
            takeover: true,
            after: teardown.localBoundary,
            operations: harness.operations
        )
        let secondSession = try #require(await secondSessionTask.value)
        let secondSnapshot = DraftAutosaveSnapshot(
            request: request(
                draftID: secondIdentity.draftID,
                mode: .compose,
                to: ["person@example.com"],
                bodyHTML: "<p>Second lifecycle</p>"
            ),
            revision: 1
        )

        #expect(firstIdentity.draftID != secondIdentity.draftID)
        #expect(await DraftEditorLifecycleOrchestrator.stage(
            secondSnapshot,
            in: secondSessionTask,
            operations: harness.operations
        ).value)
        #expect(secondSession.key.draftID == secondIdentity.draftID)
        #expect(await harness.recorder.beginDraftIDs() == [
            firstIdentity.draftID,
            secondIdentity.draftID,
        ])
        #expect(await harness.recorder.stagedSnapshots() == [secondSnapshot])
        #expect(await harness.recorder.deletedDraftIDs() == [firstIdentity.draftID])
        #expect(!(await harness.deleteGate.isReleased()))

        await harness.deleteGate.release()
        await teardown.remoteCleanup?.value
    }

    @MainActor
    @Test func takeoverAndRestoreWaitForLocalDurabilityButNotNetworkWork() async throws {
        let localGate = ViewLocalPersistenceGate()
        let harness = DraftLifecycleOperationsHarness(localGate: localGate)
        let firstIdentity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "reply:first",
            slot: .reply(threadID: "thread-a", mode: .reply, targetMessageID: nil)
        )
        let firstSessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: firstIdentity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await firstSessionTask.value)
        let firstSnapshot = DraftAutosaveSnapshot(
            request: request(
                draftID: firstIdentity.draftID,
                mode: .reply,
                threadID: "thread-a",
                bodyHTML: "<p>First mode</p>"
            ),
            revision: 1
        )
        #expect(await DraftEditorLifecycleOrchestrator.stage(
            firstSnapshot,
            in: firstSessionTask,
            operations: harness.operations
        ).value)
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: DraftEditorClosePlan(
                latestSnapshot: firstSnapshot,
                deleteDurableDraft: false
            ),
            identity: firstIdentity,
            sessionTask: firstSessionTask,
            after: nil,
            operations: harness.operations
        )
        #expect(await localGate.waitForStart())

        let replacementIdentity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "reply:replacement",
            slot: .reply(threadID: "thread-a", mode: .replyAll, targetMessageID: nil)
        )
        let replacementSessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: replacementIdentity,
            takeover: true,
            after: teardown.localBoundary,
            operations: harness.operations
        )
        let restoreTask = DraftEditorLifecycleOrchestrator.restore(
            identity: replacementIdentity,
            after: teardown.localBoundary,
            operations: harness.operations
        )
        await Task.yield()
        #expect(await harness.recorder.beginDraftIDs() == [
            firstIdentity.draftID,
            firstIdentity.draftID,
        ])
        #expect(await harness.recorder.restoredDraftIDs().isEmpty)

        await localGate.release()
        let replacementSession = try #require(await replacementSessionTask.value)
        _ = await restoreTask.value

        #expect(replacementSession.key == DraftAutosaveKey(
            accountID: replacementIdentity.accountID,
            draftID: replacementIdentity.draftID
        ))
        #expect(await harness.recorder.beginDraftIDs() == [
            firstIdentity.draftID,
            firstIdentity.draftID,
            replacementIdentity.draftID,
        ])
        #expect(await harness.recorder.restoredDraftIDs() == [replacementIdentity.draftID])
    }

    @MainActor
    @Test func attachmentRemovalStagesTheCompleteManifestWithoutDeletingTheDraft() async throws {
        let harness = DraftLifecycleOperationsHarness()
        let identity = DraftEditorLifecycleIdentity(
            accountID: "account-a",
            draftID: "compose:attachment",
            slot: .compose
        )
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await sessionTask.value)
        let existing = attachment("existing")
        var state = DraftEditorRevisionState(
            baseline: request(
                draftID: identity.draftID,
                mode: .compose,
                attachments: [existing]
            ),
            restorationPending: false
        )
        let removalCandidate = state.recordUserMutation(request(
            draftID: identity.draftID,
            mode: .compose,
            attachments: []
        ))
        let removal = try #require(removalCandidate)

        #expect(await DraftEditorLifecycleOrchestrator.stage(
            removal,
            in: sessionTask,
            operations: harness.operations
        ).value)
        #expect(await harness.recorder.stagedSnapshots() == [removal])
        #expect(await harness.recorder.deletedDraftIDs().isEmpty)
    }

    @MainActor
    private func assertDiscardFailurePreservesRetainedAttachmentStaging(
        identity: DraftEditorLifecycleIdentity,
        mode: DraftMode,
        threadID: String?,
        retainedAttachment: OutgoingAttachment
    ) async throws {
        let retainedRequest = request(
            draftID: identity.draftID,
            mode: mode,
            threadID: threadID,
            bodyHTML: "<p>Retained authoritative body</p>",
            attachments: [retainedAttachment]
        )
        let failingPersistence = ViewFailingDraftPersistence(staleRequest: retainedRequest)
        let harness = DraftLifecycleOperationsHarness(
            failingPersistence: failingPersistence
        )
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: nil,
            operations: harness.operations
        )
        _ = try #require(await sessionTask.value)
        var state = DraftEditorRevisionState(
            baseline: emptyRequest(
                draftID: identity.draftID,
                mode: mode,
                threadID: threadID
            ),
            restorationPending: false
        )
        let snapshotCandidate = state.recordUserMutation(retainedRequest)
        let snapshot = try #require(snapshotCandidate)
        #expect(await DraftEditorLifecycleOrchestrator.stage(
            snapshot,
            in: sessionTask,
            operations: harness.operations
        ).value)
        let plan = state.close(isEmpty: false, forceDelete: true)
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: plan,
            identity: identity,
            sessionTask: sessionTask,
            after: nil,
            operations: harness.operations
        )
        let cleanupTask = DraftEditorLifecycleOrchestrator.cleanupDiscardStaging(
            identity: identity,
            after: teardown.localBoundary
        ) {
            await harness.recorder.recordStagingCleanup(identity.draftID)
        }

        #expect(await failingPersistence.waitForFirstAttempt())
        #expect(await harness.recorder.stagingCleanupDraftIDs().isEmpty)
        await failingPersistence.releaseFirstFailure()
        let boundary = await teardown.localBoundary.value
        await cleanupTask.value
        await teardown.remoteCleanup?.value

        #expect(plan.latestSnapshot == nil)
        #expect(plan.deleteDurableDraft)
        #expect(boundary == .blocked(identity: identity))
        #expect(snapshot.request.attachments == [retainedAttachment])
        #expect(await harness.recorder.stagedSnapshots() == [snapshot])
        #expect(await harness.recorder.stagingCleanupDraftIDs().isEmpty)
        #expect(await harness.recorder.retiredDraftIDs().isEmpty)
        #expect(await harness.recorder.deletedDraftIDs().isEmpty)
    }
}

private actor DraftLifecycleOperationRecorder {
    private var begunDraftIDs: [String] = []
    private var staged: [DraftAutosaveSnapshot] = []
    private var restored: [String] = []
    private var retired: [String] = []
    private var deleted: [String] = []
    private var stagingCleanup: [String] = []

    func recordBegin(_ draftID: String) { begunDraftIDs.append(draftID) }
    func recordStage(_ snapshot: DraftAutosaveSnapshot) { staged.append(snapshot) }
    func recordRestore(_ draftID: String) { restored.append(draftID) }
    func recordRetire(_ draftID: String) { retired.append(draftID) }
    func recordDelete(_ draftID: String) { deleted.append(draftID) }
    func recordStagingCleanup(_ draftID: String) { stagingCleanup.append(draftID) }

    func beginDraftIDs() -> [String] { begunDraftIDs }
    func stagedSnapshots() -> [DraftAutosaveSnapshot] { staged }
    func restoredDraftIDs() -> [String] { restored }
    func retiredDraftIDs() -> [String] { retired }
    func deletedDraftIDs() -> [String] { deleted }
    func stagingCleanupDraftIDs() -> [String] { stagingCleanup }
}

private actor ViewLocalPersistenceGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        started = true
        startWaiters.forEach { $0.resume(returning: true) }
        startWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitForStart() async -> Bool {
        if started { return true }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor ViewRemoteDeleteGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        started = true
        startWaiters.forEach { $0.resume(returning: true) }
        startWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitForStart() async -> Bool {
        if started { return true }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func isReleased() -> Bool { released }
}

private actor ViewRetirementGate {
    private var started = false
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        started = true
        startWaiters.forEach { $0.resume(returning: true) }
        startWaiters.removeAll()
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitForStart() async -> Bool {
        if started { return true }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private enum ViewDraftPersistenceFailure: Error {
    case intentional
}

private actor ViewFailingDraftPersistence {
    private let staleDraft: DraftRecord
    private var attempts = 0
    private var firstAttemptStarted = false
    private var firstAttemptStartWaiters: [CheckedContinuation<Bool, Never>] = []
    private var firstAttemptRelease: CheckedContinuation<Void, Never>?

    init(staleRequest: DraftSaveRequest) {
        staleDraft = DraftRecord(
            draftID: staleRequest.draftID,
            mode: staleRequest.mode,
            threadID: staleRequest.threadID,
            replyToRFCMessageID: staleRequest.replyToRFCMessageID,
            gmailDraftID: "gmail-stale",
            to: staleRequest.to,
            cc: staleRequest.cc,
            bcc: staleRequest.bcc,
            subject: staleRequest.subject,
            bodyHTML: staleRequest.bodyHTML,
            syncState: .dirty,
            updatedAt: Date(timeIntervalSince1970: 1),
            attachments: staleRequest.attachments
        )
    }

    func persist(_ snapshot: DraftAutosaveSnapshot) async throws {
        _ = snapshot
        attempts += 1
        if attempts == 1 {
            firstAttemptStarted = true
            firstAttemptStartWaiters.forEach { $0.resume(returning: true) }
            firstAttemptStartWaiters.removeAll()
            await withCheckedContinuation { firstAttemptRelease = $0 }
        }
        throw ViewDraftPersistenceFailure.intentional
    }

    func waitForFirstAttempt() async -> Bool {
        if firstAttemptStarted { return true }
        return await withCheckedContinuation { firstAttemptStartWaiters.append($0) }
    }

    func releaseFirstFailure() {
        firstAttemptRelease?.resume()
        firstAttemptRelease = nil
    }

    func restore() -> MailDraftRestoreResult { .success(staleDraft) }
    func attemptCount() -> Int { attempts }
}

@MainActor
private final class DraftLifecycleOperationsHarness {
    let recorder = DraftLifecycleOperationRecorder()
    let deleteGate = ViewRemoteDeleteGate()
    private let coordinator: DraftAutosaveCoordinator
    private let failingPersistence: ViewFailingDraftPersistence?
    private let retirementGate: ViewRetirementGate?
    private let blockRemoteDelete: Bool

    init(
        localGate: ViewLocalPersistenceGate? = nil,
        failingPersistence: ViewFailingDraftPersistence? = nil,
        retirementGate: ViewRetirementGate? = nil,
        blockRemoteDelete: Bool = true
    ) {
        self.failingPersistence = failingPersistence
        self.retirementGate = retirementGate
        self.blockRemoteDelete = blockRemoteDelete
        coordinator = DraftAutosaveCoordinator(
            persistLocal: { _, snapshot in
                if let failingPersistence {
                    try await failingPersistence.persist(snapshot)
                    return
                }
                if let localGate {
                    await localGate.enterAndWait()
                }
            },
            synchronizeRemote: { _, _ in }
        )
    }

    var operations: DraftEditorLifecycleOperations {
        DraftEditorLifecycleOperations(
            begin: { [coordinator, recorder] accountID, draftID, slot, takeover in
                await recorder.recordBegin(draftID)
                return await coordinator.begin(
                    accountID: accountID,
                    draftID: draftID,
                    slot: slot,
                    takeover: takeover
                )
            },
            stage: { [coordinator, recorder] snapshot, session in
                let accepted = await coordinator.stage(snapshot, in: session)
                if accepted { await recorder.recordStage(snapshot) }
                return accepted
            },
            flush: { [coordinator] session in
                await coordinator.flushLocal(session)
            },
            restore: { [recorder, failingPersistence] draftID, _ in
                await recorder.recordRestore(draftID)
                if let failingPersistence {
                    return await failingPersistence.restore()
                }
                return .success(nil)
            },
            retire: { [coordinator, recorder, retirementGate] session, reason in
                if let retirementGate {
                    await retirementGate.enterAndWait()
                    return true
                }
                let fenceReason: DraftAutosaveFenceReason = reason == .delete ? .delete : .send
                let retired = await coordinator.fence(session, reason: fenceReason)
                if retired {
                    await recorder.recordRetire(session.key.draftID)
                }
                return retired
            },
            delete: { [recorder, deleteGate, blockRemoteDelete] draftID, _ in
                await recorder.recordDelete(draftID)
                if blockRemoteDelete {
                    await deleteGate.enterAndWait()
                }
            }
        )
    }
}

private func attachment(_ id: String) -> OutgoingAttachment {
    OutgoingAttachment(
        id: id,
        filename: "\(id).txt",
        mimeType: "text/plain",
        byteCount: 1
    )
}

private func emptyRequest(
    draftID: String,
    mode: DraftMode,
    threadID: String? = nil,
    replyToRFCMessageID: String? = nil,
    subject: String = ""
) -> DraftSaveRequest {
    request(
        draftID: draftID,
        mode: mode,
        threadID: threadID,
        replyToRFCMessageID: replyToRFCMessageID,
        subject: subject
    )
}

private func request(
    draftID: String,
    mode: DraftMode,
    threadID: String? = nil,
    replyToRFCMessageID: String? = nil,
    to: [String] = [],
    cc: [String] = [],
    bcc: [String] = [],
    subject: String = "",
    bodyHTML: String = "",
    attachments: [OutgoingAttachment] = []
) -> DraftSaveRequest {
    DraftSaveRequest(
        draftID: draftID,
        mode: mode,
        threadID: threadID,
        replyToRFCMessageID: replyToRFCMessageID,
        to: to,
        cc: cc,
        bcc: bcc,
        subject: subject,
        bodyHTML: bodyHTML,
        attachments: attachments
    )
}
