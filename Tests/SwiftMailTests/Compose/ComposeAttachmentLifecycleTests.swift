// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Testing
@testable import SwiftMail

@Suite(.serialized)
struct ComposeAttachmentLifecycleTests {
    @Test func forwardPersistenceCaptureKeepsItsDraftAndAccount() {
        let capture = ComposeDraftPersistenceCapture(accountID: "account-a", draftID: "forward:opaque")
        let request = capture.request(
            to: ["friend@example.com"], cc: [], bcc: [], subject: "Fwd: report",
            bodyHTML: "<p>forward</p>", attachments: []
        )

        #expect(capture.accountID == "account-a")
        #expect(request.draftID == "forward:opaque")
    }

    @Test func delayedCompletionMustMatchGenerationAccountAndDraft() {
        let expected = ComposeAttachmentCompletionContext(
            generation: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            accountID: "account-a",
            draftID: "forward:one"
        )

        #expect(expected.matches(expected))
        #expect(!expected.matches(.init(generation: UUID(), accountID: "account-a", draftID: "forward:one")))
        #expect(!expected.matches(.init(generation: expected.generation, accountID: "account-b", draftID: "forward:one")))
        #expect(!expected.matches(.init(generation: expected.generation, accountID: "account-a", draftID: "forward:two")))
    }

    @Test func preparedMergePreservesLocalAttachmentsAndHonorsRemoval() throws {
        let local = attachment("local")
        let prepared = attachment("prepared")

        let merged = try ComposeAttachmentMerge.merge(
            current: [local], additions: [prepared], removedIDs: [prepared.id]
        )

        #expect(merged == [local])
    }

    @MainActor
    @Test func forwardPreparationIsConsumedOnceSoRemovedFilesCannotReturnAtSend() async throws {
        let engine = ForwardLifecycleEngine()
        let store = makeTestMailStore(engine: engine)
        await store.load()
        store.openSelectedThread()
        try await waitUntil { !store.openedMessages.isEmpty }
        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)

        let first = try await store.consumePreparedAttachments(accountID: prefill.accountID!, draftID: prefill.draftID)
        let second = try await store.consumePreparedAttachments(accountID: prefill.accountID!, draftID: prefill.draftID)

        #expect(first.map(\.id) == ["staged-fast"])
        #expect(second.isEmpty)
    }

    @MainActor
    @Test func listForwardLoadsLatestMessageAndIncludesItsAttachment() async throws {
        let engine = ForwardLifecycleEngine()
        let store = makeTestMailStore(engine: engine)
        await store.load()
        #expect(store.openedThread == nil)

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        let prepared = try await store.consumePreparedAttachments(
            accountID: prefill.accountID!,
            draftID: prefill.draftID
        )

        #expect(engine.latestMessageCalls == ["test-account|thread"])
        #expect(engine.attachmentMetadataMessageIDs == ["source-message"])
        #expect(prepared.map(\.id) == ["staged-fast"])
    }

    @MainActor
    @Test func openedAndListForwardSelectTheSameSourceMessage() async throws {
        let listEngine = ForwardLifecycleEngine()
        let listStore = makeTestMailStore(engine: listEngine)
        await listStore.load()
        #expect(listStore.beginForward())
        let listPrefill = try #require(listStore.composePrefill)
        _ = try await listStore.consumePreparedAttachments(
            accountID: listPrefill.accountID!, draftID: listPrefill.draftID
        )

        let openedEngine = ForwardLifecycleEngine()
        let openedStore = makeTestMailStore(engine: openedEngine)
        await openedStore.load()
        openedStore.openSelectedThread()
        try await waitUntil { !openedStore.openedMessages.isEmpty }
        #expect(openedStore.beginForward())
        let openedPrefill = try #require(openedStore.composePrefill)
        _ = try await openedStore.consumePreparedAttachments(
            accountID: openedPrefill.accountID!, draftID: openedPrefill.draftID
        )

        #expect(listEngine.attachmentMetadataMessageIDs == ["source-message"])
        #expect(openedEngine.attachmentMetadataMessageIDs == ["source-message"])
    }

    @MainActor
    @Test func openedForwardStillResolvesTheExplicitAccountsDeterministicLatestMessage() async throws {
        let engine = ForwardLifecycleEngine(latestMessageID: "deterministic-latest")
        let store = makeTestMailStore(engine: engine)
        await store.load()
        store.openSelectedThread()
        try await waitUntil { !store.openedMessages.isEmpty }
        #expect(store.openedMessages.map(\.id) == ["source-message"])

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        let prepared = try await store.consumePreparedForward(
            accountID: prefill.accountID!, draftID: prefill.draftID
        )

        #expect(engine.latestMessageCalls == ["test-account|thread"])
        #expect(engine.attachmentMetadataMessageIDs == ["deterministic-latest"])
        #expect(prepared.quotedHTML.contains("latest body"))
    }

    @MainActor
    @Test func beginForwardPublishesPrefillBeforeAsynchronousHTMLPreparationCompletes() async throws {
        let engine = ForwardLifecycleEngine()
        let gate = ForwardHTMLPreparationGate()
        let store = MailStore(
            engine: engine,
            operations: TestMailOperationUIOperations(engine: engine),
            visibleAccountID: "test-account",
            forwardHTMLPreparer: { html in
                await gate.prepare(html)
            }
        )
        await store.load()

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        #expect(prefill.bodyHTML.contains("wrote:"))
        await gate.waitUntilStarted()
        #expect(store.composePrefill == prefill)

        await gate.release()
        _ = try await store.consumePreparedAttachments(
            accountID: prefill.accountID!, draftID: prefill.draftID
        )
    }

    @MainActor
    @Test func forwardIncludesOnlyTrimmedNamedNonInlineAttachments() async throws {
        let engine = ForwardLifecycleEngine(attachmentMetadata: [
            messageAttachment("named", filename: " report.pdf "),
            messageAttachment("inline", filename: "logo.png", inline: true),
            messageAttachment("empty", filename: ""),
            messageAttachment("blank", filename: "  \n "),
        ])
        let store = makeTestMailStore(engine: engine)
        await store.load()

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        let prepared = try await store.consumePreparedAttachments(
            accountID: prefill.accountID!, draftID: prefill.draftID
        )

        #expect(engine.attachmentDataIDs == ["named"])
        #expect(prepared.map(\.filename) == ["report.pdf"])
    }

    @MainActor
    @Test func forwardUsesExplicitEngineStagingBoundaryForCacheReuse() async throws {
        let engine = ForwardLifecycleEngine()
        let store = makeTestMailStore(engine: engine)
        await store.load()

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        _ = try await store.consumePreparedAttachments(
            accountID: prefill.accountID!, draftID: prefill.draftID
        )

        #expect(engine.forwardedAttachmentCalls == [
            "test-account|\(prefill.draftID)|source-message|fast",
        ])
    }

    @MainActor
    @Test func oversizedForwardMetadataRejectsBeforeAnyByteFetchOrStage() async throws {
        let engine = ForwardLifecycleEngine(attachmentMetadata: [
            messageAttachment("a", sizeBytes: 25_000_000),
            messageAttachment("b", sizeBytes: 1),
        ])
        let store = makeTestMailStore(engine: engine)
        await store.load()

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        await #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(actualBytes: 25_000_001)) {
            _ = try await store.consumePreparedAttachments(
                accountID: prefill.accountID!, draftID: prefill.draftID
            )
        }

        #expect(engine.attachmentDataIDs.isEmpty)
        #expect(engine.staged.isEmpty)
    }

    @MainActor
    @Test func exactForwardMetadataLimitProceedsToBytesAndStaging() async throws {
        let engine = ForwardLifecycleEngine(attachmentMetadata: [
            messageAttachment("a", sizeBytes: 12_500_000),
            messageAttachment("b", sizeBytes: 12_500_000),
        ])
        let store = makeTestMailStore(engine: engine)
        await store.load()

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        let prepared = try await store.consumePreparedAttachments(
            accountID: prefill.accountID!, draftID: prefill.draftID
        )

        #expect(engine.attachmentDataIDs == ["a", "b"])
        #expect(prepared.count == 2)
    }

    @MainActor
    @Test func stagedForwardByteCountsAreRevalidatedAndFullyCleaned() async throws {
        let engine = ForwardLifecycleEngine(
            attachmentMetadata: [
                messageAttachment("a", sizeBytes: 1),
                messageAttachment("b", sizeBytes: 1),
            ],
            stagedByteCountsByFilename: [
                "a.bin": 25_000_000,
                "b.bin": 1,
            ]
        )
        let store = makeTestMailStore(engine: engine)
        await store.load()

        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        await #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(actualBytes: 25_000_001)) {
            _ = try await store.consumePreparedAttachments(
                accountID: prefill.accountID!, draftID: prefill.draftID
            )
        }

        #expect(engine.attachmentDataIDs == ["a", "b"])
        #expect(engine.discarded.map(\.filename) == ["a.bin", "b.bin"])
    }

    @MainActor
    @Test func corruptForwardMetadataRejectsNegativeAndOverflowBeforeBytes() async throws {
        for metadata in [
            [messageAttachment("negative", sizeBytes: -1)],
            [messageAttachment("maximum", sizeBytes: .max), messageAttachment("overflow", sizeBytes: 1)],
        ] {
            let engine = ForwardLifecycleEngine(attachmentMetadata: metadata)
            let store = makeTestMailStore(engine: engine)
            await store.load()
            #expect(store.beginForward())
            let prefill = try #require(store.composePrefill)

            await #expect(throws: OutgoingAttachmentError.corrupt) {
                _ = try await store.consumePreparedAttachments(
                    accountID: prefill.accountID!, draftID: prefill.draftID
                )
            }
            #expect(engine.attachmentDataIDs.isEmpty)
            #expect(engine.staged.isEmpty)
        }
    }

    @MainActor
    @Test func cancellationConsumesTaskAndCleansAlreadyStagedForwardResults() async throws {
        let engine = ForwardLifecycleEngine(includeSlowAttachment: true)
        let store = makeTestMailStore(engine: engine)
        await store.load()
        store.openSelectedThread()
        try await waitUntil { !store.openedMessages.isEmpty }
        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        let consumer = Task {
            try await store.consumePreparedAttachments(
                accountID: prefill.accountID!,
                draftID: prefill.draftID
            )
        }
        try await waitUntil { engine.staged.map(\.id).contains("staged-fast") }

        await store.cancelAttachmentPreparation(accountID: prefill.accountID!, draftID: prefill.draftID)

        #expect(engine.discarded.map(\.id) == ["staged-fast"])
        await #expect(throws: CancellationError.self) { _ = try await consumer.value }
        #expect(try await store.consumePreparedAttachments(accountID: prefill.accountID!, draftID: prefill.draftID).isEmpty)
    }

    @MainActor
    @Test func cancellingCompletedUnconsumedPreparationDiscardsItsAttachmentsInScope() async throws {
        let engine = ForwardLifecycleEngine()
        let store = makeTestMailStore(engine: engine)
        await store.load()
        #expect(store.beginForward())
        let prefill = try #require(store.composePrefill)
        try await waitUntil { engine.staged.map(\.id) == ["staged-fast"] }
        // The preparation has no remaining suspension after staging. Give its
        // task a turn to publish the successful result without consuming it.
        await Task.yield()

        await store.cancelAttachmentPreparation(
            accountID: prefill.accountID!,
            draftID: prefill.draftID
        )

        #expect(engine.discarded.map(\.id) == ["staged-fast"])
        #expect(engine.discardedScopes == ["test-account|\(prefill.draftID)|staged-fast"])
        #expect(try await store.consumePreparedAttachments(
            accountID: prefill.accountID!,
            draftID: prefill.draftID
        ).isEmpty)
    }

    @MainActor
    @Test func scopedStagingDiscardRunsEvenWhenNoDraftWasPersisted() async throws {
        let engine = ForwardLifecycleEngine()
        let store = makeTestMailStore(engine: engine)

        await store.discardOutgoingDraftStaging(accountID: "test-account", draftID: "forward:unsaved")

        #expect(engine.discardedDraftScopes == ["test-account|forward:unsaved"])
    }

    @Test func durableRemovalPersistsManifestBeforeDeletingBytes() async {
        let events = OrderedEvents()

        let removed = await OutgoingAttachmentRemovalTransaction.run(
            persistManifestRemoval: {
                await events.append("persist")
                return true
            },
            deleteStagedBytes: {
                await events.append("delete")
            }
        )

        #expect(removed)
        #expect(await events.values == ["persist", "delete"])
    }

    @Test func failedManifestPersistenceNeverDeletesBytes() async {
        let events = OrderedEvents()

        let removed = await OutgoingAttachmentRemovalTransaction.run(
            persistManifestRemoval: {
                await events.append("persist-failed")
                return false
            },
            deleteStagedBytes: {
                await events.append("delete")
            }
        )

        #expect(!removed)
        #expect(await events.values == ["persist-failed"])
    }

    @MainActor
    @Test func pickerBatchRollsBackEveryFileWhenAggregateLimitFails() async throws {
        let engine = ForwardLifecycleEngine()
        let store = makeTestMailStore(engine: engine)
        let existing = attachment("existing", bytes: 24_999_999)
        let urls = [URL(fileURLWithPath: "/tmp/one"), URL(fileURLWithPath: "/tmp/two")]

        await #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(actualBytes: 25_000_001)) {
            _ = try await store.stageOutgoingFiles(
                urls,
                existing: [existing],
                accountID: "test-account",
                draftID: "compose:new"
            )
        }

        #expect(engine.discarded.map(\.id) == ["file-one", "file-two"])
    }

    @MainActor
    @Test func immediateForwardSendWaitsForPreparationBeforeSnapshot() async {
        let gate = LifecycleGate()
        var visible = [attachment("local")]
        let preparation = Task { @MainActor in
            await gate.wait()
            visible.append(attachment("forwarded"))
        }

        let snapshotTask = Task { @MainActor in
            await ComposeAttachmentSendSnapshot.capture(
                after: preparation,
                attachments: { visible }
            )
        }
        await Task.yield()
        #expect(!snapshotTask.isCancelled)
        await gate.open()

        #expect(await snapshotTask.value.map(\.id) == ["local", "forwarded"])
    }

    @Test func sendCaptureFreezesAllNonAttachmentFieldsAtClick() {
        var subject = "clicked subject"
        var bodyHTML = "<p>clicked body</p>"
        let selectedIdentity = SendAsIdentity(
            email: "billing@example.com",
            displayName: "Billing",
            signatureHTML: "<p>Billing team</p>",
            isPrimary: false
        )
        let context = ComposeAttachmentCompletionContext(
            generation: UUID(), accountID: "account", draftID: "forward:draft"
        )
        let capture = ComposeSendCapture(
            context: context,
            to: ["to@example.com"],
            cc: ["cc@example.com"],
            bcc: ["bcc@example.com"],
            subject: subject,
            bodyHTML: bodyHTML,
            fromIdentity: selectedIdentity
        )
        subject = "reset subject"
        bodyHTML = ""

        let email = capture.email(attachments: [attachment("forwarded")])

        #expect(email.to == ["to@example.com"])
        #expect(email.cc == ["cc@example.com"])
        #expect(email.bcc == ["bcc@example.com"])
        #expect(email.subject == "clicked subject")
        #expect(email.bodyHTML == "<p>clicked body</p>")
        #expect(email.draftID == "forward:draft")
        #expect(email.fromIdentity == selectedIdentity)
    }

    @Test func forwardSendConcatenatesPreparedQuoteWithoutTransformingCapturedUserHTML() {
        let context = ComposeAttachmentCompletionContext(
            generation: UUID(), accountID: "account", draftID: "forward:draft"
        )
        let userHTML = "<p>typed</p><img src=\"cid:user-authored\"><p>signature</p>"
        let capture = ComposeSendCapture(
            context: context,
            to: ["to@example.com"],
            cc: [],
            bcc: [],
            subject: "Fwd: subject",
            bodyHTML: userHTML
        )
        let prepared = ComposeForwardBodyState(
            userHTML: "stale live value",
            quotedHTML: "<blockquote>explicit latest without inline image</blockquote>",
            plainTextPreview: "explicit latest"
        )

        let email = capture.email(forwardBody: prepared, attachments: [])

        #expect(email.bodyHTML == userHTML + "<blockquote>explicit latest without inline image</blockquote>")
        #expect(email.bodyHTML.contains("cid:user-authored"))
    }

    @MainActor
    @Test func staleSendCompletionCannotResetOrCloseAReopenedComposeGeneration() async {
        let gate = LifecycleGate()
        let old = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "old")
        let newer = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "new")
        var current: ComposeAttachmentCompletionContext? = old
        var overlayOpen = true
        var subject = "old subject"

        let completion = Task { @MainActor in
            await gate.wait()
            ComposeSendOwnership.applyIfCurrent(captured: old, current: current, overlayOpen: overlayOpen) {
                subject = ""
                overlayOpen = false
            }
        }
        current = newer
        subject = "new subject"
        await gate.open()
        await completion.value

        #expect(overlayOpen)
        #expect(subject == "new subject")
    }

    @MainActor
    @Test func staleAttachmentFailureCannotRestoreFilesOrErrorIntoNewPresentation() {
        let old = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "draft")
        let newer = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "draft")
        let current: ComposeAttachmentCompletionContext? = newer
        var attachments = [attachment("new")]
        var sendError = "new error"

        let applied = ComposeSendOwnership.applyIfCurrent(
            captured: old,
            current: current,
            overlayOpen: true
        ) {
            attachments = [attachment("old")]
            sendError = "old failure"
        }

        #expect(!applied)
        #expect(attachments.map(\.id) == ["new"])
        #expect(sendError == "new error")
    }

    @MainActor
    @Test func staleReplySendSuccessCannotMutateAReopenedReply() async {
        let gate = LifecycleGate()
        let old = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "reply")
        let newer = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "reply")
        var current: ComposeAttachmentCompletionContext? = old
        var body = "old body"
        var error = "old error"
        var isSending = true
        var cardVisible = true
        var focusRestores = 0

        let completion = Task { @MainActor in
            await SendPresentationCompletion.run(
                captured: old,
                operation: { await gate.wait() },
                current: { cardVisible ? current : nil },
                onSuccess: {
                    body = ""
                    cardVisible = false
                },
                onFailure: { _ in
                    error = "failure"
                    focusRestores += 1
                },
                onFinish: { isSending = false }
            )
        }
        current = newer
        body = "new body"
        error = "new error"
        isSending = false
        await gate.open()
        await completion.value

        #expect(body == "new body")
        #expect(error == "new error")
        #expect(!isSending)
        #expect(cardVisible)
        #expect(focusRestores == 0)
    }

    @MainActor
    @Test func staleReplySendFailureCannotMutateOrFocusAReopenedReply() async {
        let gate = LifecycleGate()
        let old = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "reply")
        let newer = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "reply")
        var current: ComposeAttachmentCompletionContext? = old
        var body = "old body"
        var error: String? = nil
        var isSending = true
        var cardVisible = true
        var focusRestores = 0

        let completion = Task { @MainActor in
            await SendPresentationCompletion.run(
                captured: old,
                operation: {
                    await gate.wait()
                    throw LifecycleTestError.sendFailed
                },
                current: { cardVisible ? current : nil },
                onSuccess: {
                    body = ""
                    cardVisible = false
                },
                onFailure: { _ in
                    error = "old failure"
                    focusRestores += 1
                },
                onFinish: { isSending = false }
            )
        }
        current = newer
        body = "new body"
        error = "new error"
        isSending = false
        await gate.open()
        await completion.value

        #expect(body == "new body")
        #expect(error == "new error")
        #expect(!isSending)
        #expect(cardVisible)
        #expect(focusRestores == 0)
    }

    @MainActor
    @Test func oldComposeSendOwnerDoesNotBlockANewPresentationGeneration() {
        let store = makeTestMailStore(engine: ForwardLifecycleEngine())
        let old = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "compose:new")
        let newer = ComposeAttachmentCompletionContext(generation: UUID(), accountID: "account", draftID: "compose:new")

        #expect(store.beginComposeSend(old))
        #expect(store.beginComposeSend(newer))
        store.finishComposeSend(old)
        #expect(store.composeSendOwner == newer)
        store.finishComposeSend(newer)
        #expect(store.composeSendOwner == nil)
    }

    @MainActor
    @Test func sendInteractionLockReleasesAndCanRestoreTheFocusedBodyEditor() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let editor = FocusableEditorView(frame: window.contentView!.bounds)
        window.contentView = editor
        #expect(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)

        #expect(ComposeEditorFocus.endEditing(editor))
        #expect(window.firstResponder !== editor)

        #expect(ComposeEditorFocus.restoreEditing(editor))
        #expect(window.firstResponder === editor)
    }

    @Test func composeForwardPersistenceUsesTheCanonicalBodyAndRemovalHasNoLegacyWrite() throws {
        let compose = try viewSource("Mail/Compose/ComposeView.swift")
        let autosave = try declarationBlock(
            startingWith: "private var composeDraftRequest:",
            in: compose
        )
        let removal = try declarationBlock(startingWith: "private func removeAttachment", in: compose)

        #expect(autosave.contains("bodyHTML: currentDraftBodyHTML"))
        #expect(!removal.contains("persistOutgoingAttachmentRemoval"))
        #expect(!removal.contains("saveDraft"))
        #expect(!removal.contains("discardOutgoingAttachment"))
    }

    @Test func composeAndReplyContinuouslyObserveOneCompleteDraftRequest() throws {
        let compose = try viewSource("Mail/Compose/ComposeView.swift")
        let reply = try viewSource("Mail/Reader/ReadingPaneView.swift")

        #expect(compose.contains(".onChange(of: composeDraftRequest)"))
        #expect(reply.contains(".onChange(of: replyDraftRequest)"))

        let composeRequest = try declarationBlock(
            startingWith: "private var composeDraftRequest:",
            in: compose
        )
        let replyRequest = try declarationBlock(
            startingWith: "private var replyDraftRequest:",
            in: reply
        )
        for request in [composeRequest, replyRequest] {
            #expect(request.contains("to:"))
            #expect(request.contains("cc:"))
            #expect(request.contains("bcc:"))
            #expect(request.contains("subject:"))
            #expect(request.contains("bodyHTML:"))
            #expect(request.contains("attachments:"))
        }
    }

    @Test func composeAndReplyWireTheBehaviorTestedLifecycleOrchestrator() throws {
        let compose = try viewSource("Mail/Compose/ComposeView.swift")
        let reply = try viewSource("Mail/Reader/ReadingPaneView.swift")

        for source in [compose, reply] {
            #expect(source.contains("DraftEditorLifecycleOrchestrator.begin"))
            #expect(source.contains("DraftEditorLifecycleOrchestrator.stage"))
            #expect(source.contains("DraftEditorLifecycleOrchestrator.close"))
            #expect(source.contains("DraftEditorLifecycleOrchestrator.restore"))
        }
        #expect(compose.contains("DraftEditorLifecycleOrchestrator.freshIdentity"))
        #expect(reply.contains("DraftEditorLifecycleOrchestrator.freshIdentity"))
    }

    @Test func successfulSendSupersedesLifecycleBeforeProgrammaticFieldReset() throws {
        let composeSend = try declarationBlock(
            startingWith: "private func send(allowingEmptySubject:",
            in: viewSource("Mail/Compose/ComposeView.swift")
        )
        let replySend = try declarationBlock(
            startingWith: "private func send()",
            in: viewSource("Mail/Reader/ReadingPaneView.swift")
        )

        let composeSupersede = try #require(composeSend.range(of: "supersedeComposeDraftLifecycle()"))
        let composeReset = try #require(composeSend.range(of: "resetFields()"))
        #expect(composeSupersede.lowerBound < composeReset.lowerBound)
        let replySupersede = try #require(replySend.range(of: "supersedeReplyDraftLifecycle()"))
        let replyReset = try #require(replySend.range(of: "bodyHTML = \"\""))
        #expect(replySupersede.lowerBound < replyReset.lowerBound)
    }

    @Test func replyEmptinessIgnoresDisclosureOnlyState() throws {
        let reply = try viewSource("Mail/Reader/ReadingPaneView.swift")
        let content = try declarationBlock(
            startingWith: "private var hasReplyUserContent:",
            in: reply
        )

        #expect(content.contains("ReplyDraftPersistenceCapture.hasPersistedUserContent"))
        #expect(!content.contains("showCcBcc"))
    }

    @Test func preparedForwardRestorationYieldsToAnExistingUserEdit() throws {
        let compose = try viewSource("Mail/Compose/ComposeView.swift")
        let restore = try declarationBlock(
            startingWith: "private func loadPreparedAttachments()",
            in: compose
        )

        let editGuard = try #require(restore.range(
            of: "guard draftRevisionState.canAcceptRestoration else"
        ))
        let merge = try #require(restore.range(
            of: "ComposeAttachmentBatchApplication.apply"
        ))
        #expect(editGuard.lowerBound < merge.lowerBound)
        #expect(restore.contains("discardOutgoingAttachments(\n                    prepared.attachments"))
    }

    @Test func onlyTheMatchingLocalDurabilityFailureShowsTheEditorWarning() throws {
        let sources = try [viewSource("Mail/Compose/ComposeView.swift"), viewSource("Mail/Reader/ReadingPaneView.swift")]
        for source in sources {
            #expect(source.contains("draftNotSaved ? \"Draft not saved\" : sendError"))
            #expect(source.contains("draftSession == session"))
            #expect(source.contains("case .localSaveFailed:"))
            #expect(source.contains("case .localSaveRecovered:"))
        }
    }

    @Test func composeForwardSendUsesTheNonTransformingUserQuoteBoundary() throws {
        let send = try declarationBlock(
            startingWith: "private func send(allowingEmptySubject:",
            in: viewSource("Mail/Compose/ComposeView.swift")
        )

        #expect(send.contains("capture.email(forwardBody: forwardBody"))
        #expect(!send.contains("prepareForwardHTML"))
    }

    @Test func replyDraftKeepsQuoteMachineOwnedAndExpandsSanitizedHTML() throws {
        let reply = try viewSource("Mail/Reader/ReadingPaneView.swift")
        let draftRequest = try declarationBlock(
            startingWith: "private var replyDraftRequest:",
            in: reply
        )
        let send = try declarationBlock(startingWith: "private func send()", in: reply)

        #expect(reply.contains("quotedMessageDisclosure"))
        #expect(reply.contains("ReplyQuoteHTMLView("))
        #expect(reply.contains("EmailHTMLDocument.makeRenderedQuote("))
        #expect(reply.contains("store.openedInlineImageResources[targetMessageID]"))
        #expect(reply.contains("surface: .replyQuote"))
        #expect(!reply.contains("Quoted message preview unavailable"))
        #expect(!reply.contains("Text(context.quotedPreviewText)"))
        #expect(!reply.contains("quotedPreviewText"))
        #expect(!reply.contains(".lineLimit(4)"))
        #expect(draftRequest.contains("bodyHTML: bodyHTML"))
        #expect(!draftRequest.contains("quotedHTML"))
        #expect(send.contains("ReplyBuilder.outgoingHTML(userHTML: bodyHTML, context: context)"))
        #expect(!send.contains("bodyHTML + context.quotedHTML"))
    }

    @Test func composeAndReplyAttachmentFailuresUsePresentationOwnership() throws {
        let compose = try declarationBlock(
            startingWith: "private func ingest(_ urls: [URL])",
            in: viewSource("Mail/Compose/ComposeView.swift")
        )
        let reply = try declarationBlock(
            startingWith: "private func ingest(_ urls: [URL])",
            in: viewSource("Mail/Reader/ReadingPaneView.swift")
        )

        for ingest in [compose, reply] {
            #expect(ingest.contains("ComposeSendOwnership.applyIfCurrent"))
            #expect(ingest.contains("sendError = \"Attachment failed:"))
        }
    }

    @Test func composeAndReplyFocusRestorationIsPresentationOwned() throws {
        let compose = try viewSource("Mail/Compose/ComposeView.swift")
        let composeFocus = try declarationBlock(startingWith: "private func focusBodyEditor()", in: compose)
        #expect(composeFocus.contains("ComposeSendOwnership.applyIfCurrent"))
        #expect(composeFocus.contains("editorFocus.requestFocus"))
        #expect(!composeFocus.contains("asyncAfter"))
        #expect(!composeFocus.contains("makeFirstResponder"))

        let readingPane = try viewSource("Mail/Reader/ReadingPaneView.swift")
        let replyFocus = try declarationBlock(startingWith: "private func focusBodyEditor()", in: readingPane)
        #expect(replyFocus.contains("ComposeSendOwnership.applyIfCurrent"))
        #expect(replyFocus.contains("editorFocus.requestFocus"))
        #expect(!replyFocus.contains("asyncAfter"))
        #expect(!replyFocus.contains("makeFirstResponder"))

        let replySend = try declarationBlock(startingWith: "private func send()", in: readingPane)
        #expect(replySend.contains("SendPresentationCompletion.run"))
        #expect(replySend.contains("ComposeEditorFocus.endEditing(bodyEditor?.webView)"))
        #expect(replySend.contains("ComposeEditorFocus.restoreEditing(bodyEditor?.webView)"))
        #expect(!replySend.contains("focusBodyEditor()"))
    }

    @Test func tutorialComposeOwnsARealAccountAndFocusesTheBodyEditor() throws {
        let compose = try viewSource("Mail/Compose/ComposeView.swift")
        let seed = try declarationBlock(startingWith: "private func seedComposeFields()", in: compose)
        let tutorialBranch = try #require(seed.range(of: "if store.isTutorialMode"))
        let prefillBranch = try #require(seed.range(of: "if let prefill = store.composePrefill"))
        let tutorialSeed = seed[tutorialBranch.lowerBound..<prefillBranch.lowerBound]

        #expect(tutorialSeed.contains("composeAccountID = store.composeAccountID"))
        #expect(tutorialSeed.contains("to = \"friend@example.com\""))
        #expect(tutorialSeed.contains("focusBodyEditor()"))
    }

    @Test func tutorialOffersSkipAndKeyboardCompletion() throws {
        let onboarding = try viewSource("Onboarding/OnboardingView.swift")
        let zenCelebration = try viewSource("Mail/Reader/Focus/ZenModeView.swift")
        let celebration = try declarationBlock(
            startingWith: "private var tutorialCelebration: some View",
            in: zenCelebration
        )

        #expect(onboarding.contains("Button(\"Skip tutorial\")"))
        #expect(celebration.contains("Press Esc to continue."))
    }

    @Test func canonicalForwardReplacementPreservesUserAuthoredHTMLWithoutMarkers() {
        var body = ComposeForwardBodyState(
            userHTML: "<p>signature</p>",
            quotedHTML: "<blockquote>ambient opened message</blockquote>",
            plainTextPreview: "ambient opened message"
        )
        body.userHTML = "<p>typed before preparation</p><p>signature</p>"

        body.replaceMachineQuote(
            html: "<blockquote>explicit latest message</blockquote>",
            plainTextPreview: "explicit latest message"
        )

        #expect(body.userHTML.contains("typed before preparation"))
        #expect(body.outgoingHTML.contains("typed before preparation"))
        #expect(body.outgoingHTML.contains("explicit latest message"))
        #expect(!body.outgoingHTML.contains("ambient opened message"))
        #expect(!body.outgoingHTML.contains("data-zen"))
    }

    @Test func overlappingBatchThatCrossesLimitIsRejectedAndFullyCleaned() async throws {
        let base = attachment("base", bytes: 24_000_000)
        let first = attachment("first", bytes: 500_000)
        let second = attachment("second", bytes: 600_000)
        let afterFirst = try ComposeAttachmentMerge.merge(current: [base], additions: [first])
        let discarded = OrderedAttachmentIDs()

        await #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(actualBytes: 25_100_000)) {
            _ = try await ComposeAttachmentBatchApplication.apply(
                current: afterFirst,
                additions: [second],
                discardAdditions: { await discarded.append(contentsOf: $0.map(\.id)) }
            )
        }

        #expect(await discarded.values == ["second"])
        #expect(afterFirst.map(\.id) == ["base", "first"])
    }
}

@MainActor
private final class FocusableEditorView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private func viewSource(_ filename: String) throws -> String {
    let testsURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let sourceURL = testsURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/SwiftMail")
        .appendingPathComponent(filename)
    return try String(contentsOf: sourceURL, encoding: .utf8)
}

private func declarationBlock(startingWith marker: String, in source: String) throws -> String {
    let markerRange = try #require(source.range(of: marker))
    let openingBrace = try #require(source[markerRange.upperBound...].firstIndex(of: "{"))
    var depth = 0
    var index = openingBrace
    while index < source.endIndex {
        switch source[index] {
        case "{": depth += 1
        case "}":
            depth -= 1
            if depth == 0 { return String(source[markerRange.lowerBound...index]) }
        default: break
        }
        index = source.index(after: index)
    }
    throw CocoaError(.fileReadCorruptFile)
}

private func attachment(_ id: String, bytes: Int64 = 1) -> OutgoingAttachment {
    OutgoingAttachment(id: id, filename: "\(id).bin", mimeType: "application/octet-stream", byteCount: bytes)
}

private func messageAttachment(
    _ id: String,
    filename: String? = nil,
    sizeBytes: Int64 = 1,
    inline: Bool = false
) -> MessageAttachment {
    MessageAttachment(
        id: id,
        messageID: "source-message",
        filename: filename ?? "\(id).bin",
        mimeType: "application/octet-stream",
        sizeBytes: sizeBytes,
        inline: inline
    )
}

private func waitUntil(
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    for _ in 0 ..< 200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Timed out waiting for attachment lifecycle state")
}

private final class ForwardLifecycleEngine: SwiftMailEngine, @unchecked Sendable {
    nonisolated(unsafe) var staged: [OutgoingAttachment] = []
    nonisolated(unsafe) var discarded: [OutgoingAttachment] = []
    nonisolated(unsafe) var discardedScopes: [String] = []
    nonisolated(unsafe) var discardedDraftScopes: [String] = []
    nonisolated(unsafe) var latestMessageCalls: [String] = []
    nonisolated(unsafe) var attachmentMetadataMessageIDs: [String] = []
    nonisolated(unsafe) var attachmentDataIDs: [String] = []
    nonisolated(unsafe) var forwardedAttachmentCalls: [String] = []
    let includeSlowAttachment: Bool
    let attachmentMetadata: [MessageAttachment]?
    let stagedByteCountsByFilename: [String: Int64]
    let latestMessageID: String

    init(
        includeSlowAttachment: Bool = false,
        attachmentMetadata: [MessageAttachment]? = nil,
        stagedByteCountsByFilename: [String: Int64] = [:],
        latestMessageID: String = "source-message"
    ) {
        self.includeSlowAttachment = includeSlowAttachment
        self.attachmentMetadata = attachmentMetadata
        self.stagedByteCountsByFilename = stagedByteCountsByFilename
        self.latestMessageID = latestMessageID
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        [MailThread(
            id: "thread", sender: "Ada", senderEmail: "ada@example.com", subject: "Report",
            snippet: "", dateLabel: "", categories: [], avatarText: "A", isUnread: false,
            bodyPreview: "", bodyHTML: "<p>body</p>"
        )]
    }
    func messages(threadID: String) async throws -> [MailMessage] {
        [MailMessage(
            id: "source-message", threadID: threadID, senderName: "Ada", senderEmail: "ada@example.com",
            subject: "Report", timestamp: 0, bodyHTML: "<p>body</p>", bodyText: nil
        )]
    }
    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage? {
        latestMessageCalls.append("\(accountID)|\(threadID)")
        return MailMessage(
            id: latestMessageID, threadID: threadID, senderName: "Ada", senderEmail: "ada@example.com",
            subject: "Report", timestamp: 1, bodyHTML: "<p>latest body</p>", bodyText: nil,
            gmailMessageID: latestMessageID
        )
    }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] {
        attachmentMetadataMessageIDs.append(messageID)
        if let attachmentMetadata { return attachmentMetadata }
        var result = [MessageAttachment(
            id: "fast", messageID: messageID, filename: "fast.txt", mimeType: "text/plain", sizeBytes: 1
        )]
        if includeSlowAttachment {
            result.append(MessageAttachment(
                id: "slow", messageID: messageID, filename: "slow.txt", mimeType: "text/plain", sizeBytes: 1
            ))
        }
        return result
    }

    func attachmentData(messageID: String, attachmentID: String, accountID: String) async throws -> Data {
        attachmentDataIDs.append(attachmentID)
        if attachmentID == "slow" {
            try await Task.sleep(for: .seconds(30))
        }
        return Data(attachmentID.utf8)
    }

    func stageOutgoingAttachment(
        data: Data, filename: String, mimeType: String, accountID: String, draftID: String
    ) async throws -> OutgoingAttachment {
        let value = OutgoingAttachment(
            id: "staged-\(filename.replacingOccurrences(of: ".txt", with: ""))",
            filename: filename,
            mimeType: mimeType,
            byteCount: stagedByteCountsByFilename[filename] ?? Int64(data.count)
        )
        staged.append(value)
        return value
    }

    func stageOutgoingAttachment(
        fileURL: URL, filename: String, mimeType: String, accountID: String, draftID: String
    ) async throws -> OutgoingAttachment {
        let value = OutgoingAttachment(
            id: "file-\(filename)",
            filename: filename,
            mimeType: mimeType,
            byteCount: 1
        )
        staged.append(value)
        return value
    }

    func stageForwardedAttachment(
        _ attachment: MessageAttachment,
        filename: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        forwardedAttachmentCalls.append(
            "\(accountID)|\(draftID)|\(attachment.messageID)|\(attachment.id)"
        )
        let data = try await attachmentData(
            messageID: attachment.messageID,
            attachmentID: attachment.id,
            accountID: accountID
        )
        return try await stageOutgoingAttachment(
            data: data,
            filename: filename,
            mimeType: attachment.mimeType,
            accountID: accountID,
            draftID: draftID
        )
    }

    func discardStagedOutgoingAttachment(
        _ attachment: OutgoingAttachment, accountID: String, draftID: String
    ) async throws {
        discarded.append(attachment)
        discardedScopes.append("\(accountID)|\(draftID)|\(attachment.id)")
    }

    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws {
        discardedDraftScopes.append("\(accountID)|\(draftID)")
    }
}

private enum LifecycleTestError: Error {
    case sendFailed
}

private actor OrderedEvents {
    private(set) var values: [String] = []
    func append(_ value: String) { values.append(value) }
}

private actor OrderedAttachmentIDs {
    private(set) var values: [String] = []
    func append(contentsOf ids: [String]) { values.append(contentsOf: ids) }
}

private actor LifecycleGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

private actor ForwardHTMLPreparationGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func prepare(_ html: String) async -> String {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        return html
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
