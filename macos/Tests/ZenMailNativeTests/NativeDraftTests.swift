// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Draft Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeDraftTests {
    @Test func draftRecordFixtureKeepsCreatedAtCompatibilityDefault() {
        let record = DraftRecord(
            draftID: "fixture", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, gmailDraftID: nil,
            to: [], cc: [], bcc: [], subject: "", bodyHTML: "",
            syncState: .dirty, updatedAt: Date(timeIntervalSince1970: 10)
        )

        #expect(record.createdAt == Date(timeIntervalSince1970: 0))
    }

    @Test func gmailCreatedDraftWithoutALocalDraftRecordRestoresIntoTheEditor() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(MailSyncThreadSnapshot(
            accountID: testAccount.id,
            threadID: "external-draft-thread",
            historyID: "101",
            subject: "Saved in Gmail",
            snippet: "Continue this body",
            labels: ["DRAFT"],
            categories: [],
            unread: false,
            starred: false,
            archived: false,
            lastMessageAt: Date(timeIntervalSince1970: 1_718_107_200),
            messages: [MailSyncMessageSnapshot(
                gmailMessageID: "external-draft-message",
                threadID: "external-draft-thread",
                rfcMessageID: nil,
                inReplyTo: nil,
                references: [],
                senderName: nil,
                senderEmail: testAccount.email,
                recipients: [
                    MessageRecipient(name: "Friend", email: "friend@example.com", kind: "to"),
                    MessageRecipient(name: nil, email: "copy@example.com", kind: "cc"),
                ],
                date: Date(timeIntervalSince1970: 1_718_107_200),
                subject: "Saved in Gmail",
                bodyPreview: "Continue this body",
                bodyHTML: "<p>Continue this body</p>",
                bodyText: "Continue this body",
                sanitizedHTML: "<p>Continue this body</p>",
                labels: ["DRAFT"]
            )],
            attachments: []
        ))
        let service = try GmailCreatedDraftService()
        let attachmentRoot = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-gmail-draft-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: attachmentRoot) }
        let outgoingAttachmentStore = OutgoingAttachmentStagingStore(rootURL: attachmentRoot)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("gmail-created-restore"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            outgoingAttachmentStore: outgoingAttachmentStore
        )

        #expect(try persistence.draft(
            accountID: testAccount.id,
            threadID: "external-draft-thread"
        ) == nil, "Gmail-created drafts have no ZenMail Draft row before their first edit")

        let restored = try #require(try await engine.draft(
            threadID: "external-draft-thread",
            accountID: testAccount.id
        ))

        #expect(restored.gmailDraftID == "external-draft-id")
        #expect(restored.threadID == "external-draft-thread")
        #expect(restored.to == ["friend@example.com"])
        #expect(restored.cc == ["copy@example.com"])
        #expect(restored.subject == "Saved in Gmail")
        #expect(restored.bodyHTML.contains("Continue this body"))
        let attachment = try #require(restored.attachments.first)
        #expect(attachment.filename == "notes.txt")
        #expect(try outgoingAttachmentStore.data(
            for: attachment,
            accountID: testAccount.id,
            draftID: restored.draftID
        ) == Data("attachment bytes".utf8))
        #expect(try persistence.draft(
            accountID: testAccount.id,
            threadID: "external-draft-thread"
        )?.gmailDraftID == "external-draft-id", "The imported identity must make later autosaves update, never duplicate, the Gmail draft")
    }

    @Test func autosaveStagingDefersAllGmailWorkUntilTheRemoteDeadline() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let scheduler = NativeDraftManualAutosaveScheduler()
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("autosave-deadline"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            draftAutosaveScheduler: scheduler
        )
        let session = try await openedDraftSession(
            engine: engine,
            accountID: testAccount.id,
            draftID: "autosave-deadline"
        )
        let snapshot = DraftAutosaveSnapshot(
            request: draftAutosaveRequest(
                draftID: session.key.draftID,
                subject: "Deadline",
                bodyHTML: "<p>Current</p>"
            ),
            revision: 1
        )

        #expect(await engine.stageDraftAutosave(snapshot, in: session))
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: session.key.draftID
        ) == nil)
        #expect(await service.calls.isEmpty)

        await scheduler.advance(by: 500)
        #expect(await waitForDraftTestCondition {
            (try? persistence.draft(
                accountID: testAccount.id,
                draftID: session.key.draftID
            ))?.bodyHTML == snapshot.request.bodyHTML
        })
        #expect(await service.calls.isEmpty)

        await scheduler.advance(by: 1_499)
        await drainNativeDraftTasks()
        #expect(await service.calls.isEmpty)

        await scheduler.advance(by: 1)
        #expect(await waitForDraftTestCondition { await service.calls.count == 1 })
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func autosaveLocalCheckpointKeepsTheFirstDeadlineDuringContinuousTyping() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let scheduler = NativeDraftManualAutosaveScheduler()
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("autosave-local-fixed"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            draftAutosaveScheduler: scheduler
        )
        let session = try await openedDraftSession(
            engine: engine,
            accountID: testAccount.id,
            draftID: "autosave-local-fixed"
        )

        #expect(await engine.stageDraftAutosave(
            DraftAutosaveSnapshot(
                request: draftAutosaveRequest(
                    draftID: session.key.draftID,
                    subject: "First",
                    bodyHTML: "<p>First</p>"
                ),
                revision: 1
            ),
            in: session
        ))
        await scheduler.advance(by: 400)
        #expect(await engine.stageDraftAutosave(
            DraftAutosaveSnapshot(
                request: draftAutosaveRequest(
                    draftID: session.key.draftID,
                    subject: "Newest",
                    bodyHTML: "<p>Newest</p>"
                ),
                revision: 2
            ),
            in: session
        ))

        await scheduler.advance(by: 99)
        await drainNativeDraftTasks()
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: session.key.draftID
        ) == nil)

        await scheduler.advance(by: 1)
        #expect(await waitForDraftTestCondition {
            (try? persistence.draft(
                accountID: testAccount.id,
                draftID: session.key.draftID
            ))?.subject == "Newest"
        })
        #expect(await service.calls.isEmpty)
    }

    @Test func localAutosaveFailureRetainsTheCompleteSnapshotAndPublishesOnlyTypedStatus() async throws {
        let scheduler = NativeDraftManualAutosaveScheduler()
        let writer = RecoveringDraftLocalWriter()
        let coordinator = DraftAutosaveCoordinator(
            scheduler: scheduler,
            persistLocal: { key, snapshot in
                try await writer.persist(key: key, snapshot: snapshot)
            },
            synchronizeRemote: { _, _ in }
        )
        guard case .opened(let session) = await coordinator.begin(
            accountID: "account-private",
            draftID: "draft-private",
            slot: .compose
        ) else {
            Issue.record("Expected an autosave session")
            return
        }
        let statuses = DraftAutosaveStatusRecorder()
        let stream = await coordinator.observeStatus(for: session)
        let observation = Task {
            for await status in stream {
                await statuses.record(status)
            }
        }
        defer { observation.cancel() }
        let snapshot = DraftAutosaveSnapshot(
            request: DraftSaveRequest(
                draftID: session.key.draftID,
                mode: .compose,
                threadID: "thread-private",
                replyToRFCMessageID: "<private@example.com>",
                to: ["recipient@example.com"],
                cc: ["copy@example.com"],
                bcc: ["blind@example.com"],
                subject: "Private subject",
                bodyHTML: "<p>Private body</p>",
                attachments: [OutgoingAttachment(
                    id: "attachment-private",
                    filename: "private.pdf",
                    mimeType: "application/pdf",
                    byteCount: 42
                )]
            ),
            revision: 7
        )

        #expect(await coordinator.stage(snapshot, in: session))
        await scheduler.advance(by: 500)
        #expect(await statuses.waitForCount(1))
        #expect(await statuses.values() == [.localSaveFailed])
        #expect(await writer.snapshots() == [snapshot])

        #expect(await coordinator.flushLocal(session) == .durable(sequence: 1))
        #expect(await statuses.waitForCount(2))
        #expect(await statuses.values() == [.localSaveFailed, .localSaveRecovered])
        #expect(await writer.snapshots() == [snapshot, snapshot])
    }

    @Test func prepareSendQueuesTheExactSnapshotBehindAnInFlightLocalCheckpoint() async throws {
        let scheduler = NativeDraftManualAutosaveScheduler()
        let writer = GatedDraftLocalWriter()
        let coordinator = DraftAutosaveCoordinator(
            scheduler: scheduler,
            persistLocal: { _, snapshot in
                await writer.persist(snapshot)
            },
            synchronizeRemote: { _, _ in }
        )
        guard case .opened(let session) = await coordinator.begin(
            accountID: "account-send",
            draftID: "draft-send",
            slot: .compose
        ) else {
            Issue.record("Expected an autosave session")
            return
        }
        let first = DraftAutosaveSnapshot(
            request: draftAutosaveRequest(
                draftID: session.key.draftID,
                subject: "First",
                bodyHTML: "<p>First</p>"
            ),
            revision: 1
        )
        let clickTime = DraftAutosaveSnapshot(
            request: draftAutosaveRequest(
                draftID: session.key.draftID,
                subject: "Click time",
                bodyHTML: "<p>Click time</p>"
            ),
            revision: 2
        )

        #expect(await coordinator.stage(first, in: session))
        await scheduler.advance(by: 500)
        #expect(await writer.waitForCount(1))

        #expect(await coordinator.prepareForSend(clickTime, in: session))
        #expect(await coordinator.isTerminal(session.key))
        #expect(await writer.snapshots() == [first])

        await writer.releaseFirst()
        #expect(await writer.waitForCount(2))
        #expect(await writer.snapshots() == [first, clickTime])
    }

    @Test func directDraftMutationWaitsForSameKeyAutosaveWhileCollidingAccountProgresses() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let secondAccount = Account(
            id: "draft-account-b",
            email: "other@example.com",
            displayName: nil,
            avatarColor: "#606068"
        )
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertAccount(secondAccount, makeActive: false)
        let scheduler = NativeDraftManualAutosaveScheduler()
        let firstGate = DraftServiceGate()
        let firstService = DraftGmailServiceStub(gate: firstGate)
        let secondService = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("autosave-direct-gate"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { account in
                account.id == testAccount.id ? firstService : secondService
            },
            draftAutosaveScheduler: scheduler
        )
        let sharedDraftID = "colliding-draft-id"
        let session = try await openedDraftSession(
            engine: engine,
            accountID: testAccount.id,
            draftID: sharedDraftID
        )
        let autosaveRequest = draftAutosaveRequest(
            draftID: sharedDraftID,
            subject: "Autosave",
            bodyHTML: "<p>Autosave</p>"
        )
        #expect(await engine.stageDraftAutosave(
            DraftAutosaveSnapshot(request: autosaveRequest, revision: 1),
            in: session
        ))
        await scheduler.advance(by: 500)
        #expect(await waitForDraftTestCondition {
            (try? persistence.draft(
                accountID: testAccount.id,
                draftID: sharedDraftID
            )) != nil
        })
        await scheduler.advance(by: 1_500)
        await firstGate.waitUntilEntered()

        let sameKeyCompletion = DraftMutationCompletionProbe()
        let sameKeyUpdate = Task {
            let result = try await engine.updateDraft(
                draftAutosaveRequest(
                    draftID: sharedDraftID,
                    subject: "Direct",
                    bodyHTML: "<p>Direct</p>"
                ),
                accountID: testAccount.id,
                requestID: UUID()
            )
            await sameKeyCompletion.complete()
            return result
        }
        await drainNativeDraftTasks()
        #expect(!(await sameKeyCompletion.isComplete()))
        #expect(await firstService.calls == ["createDraft:nil"])

        let secondResult = try await engine.createDraft(
            draftAutosaveRequest(
                draftID: sharedDraftID,
                subject: "Other account",
                bodyHTML: "<p>Other account</p>"
            ),
            accountID: secondAccount.id,
            requestID: UUID()
        )
        #expect(secondResult.syncState == .synced)
        #expect(await secondService.calls == ["createDraft:nil"])
        #expect(!(await sameKeyCompletion.isComplete()))

        await firstGate.release()
        #expect(await waitForDraftTestCondition { await firstService.calls.count == 2 })
        #expect(!(await sameKeyCompletion.isComplete()))
        await firstGate.release()
        _ = try await sameKeyUpdate.value
        #expect(await sameKeyCompletion.isComplete())
        #expect(await firstService.calls == [
            "createDraft:nil",
            "updateDraft:gmail-draft-1:nil",
        ])
    }

    @Test func explicitCreatePersistsReturnedDraftIDForSuppliedAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub(responseThreadID: "gmail-thread-1")
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-create"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let requestID = UUID()
        let request = DraftSaveRequest(
            draftID: "explicit-create",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["friend@example.com"],
            cc: [],
            bcc: [],
            subject: "Subject",
            bodyHTML: "<p>Body</p>"
        )

        let saved = try await engine.createDraft(
            request,
            accountID: testAccount.id,
            requestID: requestID
        )

        #expect(saved.draftID == request.draftID)
        #expect(saved.gmailDraftID == "gmail-draft-1")
        #expect(saved.threadID == "gmail-thread-1")
        #expect(saved.syncState == .synced)
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func explicitCreateFailureBecomesUncertainAndNeverCreatesAgain() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub(createError: .syncFailed)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-create-uncertain"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let requestID = UUID()
        let request = DraftSaveRequest(
            draftID: "uncertain",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: [], cc: [], bcc: [], subject: "Keep", bodyHTML: "<p>Keep</p>"
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: requestID)
        }
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: requestID)
        }

        let saved = try #require(try persistence.draft(accountID: testAccount.id, draftID: request.draftID))
        #expect(saved.syncState == .createUncertain)
        #expect(saved.subject == "Keep")
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func ambientCreateReservesBeforeDispatchAndCrashRecoveryReconcilesWithoutAnotherCreate() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-autosave-create-crash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let persistence = try MailPersistenceController(storeURL: storeURL)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let createGate = DraftServiceGate()
        let service = ReconciliationDraftService(
            createGate: createGate,
            includeAcceptedCreateInLookup: true
        )
        let originalEngine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("ambient-create-crash"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = draftAutosaveRequest(
            draftID: "ambient-create-crash",
            subject: "Crash safe",
            bodyHTML: "<p>Crash safe</p>"
        )
        let originalSave = Task { try await originalEngine.saveDraft(request) }

        await createGate.waitUntilEntered()
        let reserved = try #require(
            try persistence.draft(accountID: testAccount.id, draftID: request.draftID)
        )
        #expect(reserved.syncState == .creating)
        #expect(!reserved.requiresRemoteCreate)
        #expect(try fetchDraftFlag(
            persistence: persistence,
            draftID: request.draftID,
            key: "pendingOperationRequestID"
        ) as? String != nil)

        try persistence.recoverInterruptedMailOperations()
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .createUncertain)

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let recoveredEngine = NativeZenMailEngine(
            persistence: reopened,
            tokenStore: makeDraftTestTokenStore("ambient-create-reconcile"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let recovered: DraftRecord?
        do {
            recovered = try await recoveredEngine.createDraft(
                request,
                accountID: testAccount.id,
                requestID: UUID()
            )
        } catch {
            Issue.record("Interrupted create must reconcile instead of creating again: \(type(of: error))")
            recovered = nil
        }

        await createGate.release()
        _ = try? await originalSave.value
        #expect(recovered?.syncState == .synced)
        #expect(recovered?.gmailDraftID == "gmail-accepted")
        #expect(await service.createCallCount() == 1)
        #expect(await service.updateDraftIDs() == ["gmail-accepted"])
    }

    @Test func uncertainCreateReconciliationPaginatesFetchesExactMatchesDeletesDuplicatesThenUpdates() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let requestID = UUID()
        let original = DraftSaveRequest(
            draftID: "paged-reconciliation", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
            subject: "Original", bodyHTML: "<p>Original</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: original,
            requestID: requestID
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: original.draftID,
            requestID: requestID
        )
        let service = ReconciliationDraftService(
            pages: [
                "<first>": (ids: ["gmail-z", "gmail-false"], nextPageToken: "page-2"),
                "page-2": (ids: ["gmail-b", "gmail-a"], nextPageToken: nil),
            ],
            exactDraftIDs: ["gmail-z", "gmail-b", "gmail-a"]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("paged-reconciliation"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let newest = DraftSaveRequest(
            draftID: original.draftID, mode: original.mode, threadID: nil,
            replyToRFCMessageID: nil, to: original.to, cc: [], bcc: [],
            subject: "Newest", bodyHTML: "<p>Newest durable content</p>"
        )

        let reconciled: DraftRecord?
        do {
            reconciled = try await engine.createDraft(
                newest,
                accountID: testAccount.id,
                requestID: UUID()
            )
        } catch {
            Issue.record("Complete reconciliation must recover the existing Gmail draft: \(type(of: error))")
            reconciled = nil
        }

        let stableMessageID = DraftLifecycleMessageID.make(
            accountID: testAccount.id,
            draftID: original.draftID,
            createdAt: try #require(try persistence.draft(
                accountID: testAccount.id,
                draftID: original.draftID
            )).createdAt
        )
        #expect(await service.listRequests() == [
            DraftLookupRequest(rfcMessageID: stableMessageID, pageToken: nil),
            DraftLookupRequest(rfcMessageID: stableMessageID, pageToken: "page-2"),
        ])
        #expect(await service.fetchDraftIDs() == [
            "gmail-a", "gmail-b", "gmail-false", "gmail-z",
        ])
        #expect(await service.deletedDraftIDs() == ["gmail-b", "gmail-z"])
        #expect(await service.updateDraftIDs() == ["gmail-a"])
        #expect(await service.lastUpdatedMIME()?.contains("Newest durable content") == true)
        #expect(reconciled?.gmailDraftID == "gmail-a")
        #expect(reconciled?.syncState == .synced)
        #expect(reconciled?.subject == "Newest")
    }

    @Test func uncertainCreateNeedsTwoCompleteNoMatchesSeparatedByInjectedGrace() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let clock = DraftTestDateClock(Date(timeIntervalSince1970: 1_000))
        let requestID = UUID()
        let request = draftAutosaveRequest(
            draftID: "two-pass-no-match",
            subject: "Two pass",
            bodyHTML: "<p>Two pass</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: request,
            requestID: requestID,
            now: clock.now()
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: requestID,
            now: clock.now()
        )
        let service = ReconciliationDraftService()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("two-pass-no-match"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            now: { clock.now() }
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }
        clock.advance(by: 29.999)
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }
        #expect(await service.createCallCount() == 0)

        clock.advance(by: 0.001)
        let created: DraftRecord
        do {
            created = try await engine.createDraft(
                request,
                accountID: testAccount.id,
                requestID: UUID()
            )
        } catch {
            let durable = try? persistence.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )
            let durableState = durable?.syncState.rawValue ?? "missing"
            let durableGmailID = durable?.gmailDraftID ?? "nil"
            let createCount = await service.createCallCount()
            let lookupCount = await service.listRequests().count
            let updateIDs = await service.updateDraftIDs()
            let diagnostic = [
                "eligible create and complete cleanup must succeed",
                "error=\(String(describing: error))",
                "state=\(durableState)",
                "gmail=\(durableGmailID)",
                "creates=\(createCount)",
                "lookups=\(lookupCount)",
                "updates=\(String(describing: updateIDs))",
            ].joined(separator: " ")
            Issue.record("\(diagnostic)")
            return
        }

        #expect(created.syncState == .synced)
        #expect(await service.createCallCount() == 1)
        // Three decision passes plus the required one post-create duplicate cleanup pass.
        #expect(await service.listRequests().count == 4)
    }

    @Test func noMatchGraceStartsAfterSlowLookupAndNewerDurableEdit() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let clock = DraftTestDateClock(Date(timeIntervalSince1970: 1_500))
        let originalRequestID = UUID()
        let original = draftAutosaveRequest(
            draftID: "slow-no-match-grace",
            subject: "Original",
            bodyHTML: "<p>Original</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: original,
            requestID: originalRequestID,
            now: clock.now()
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: original.draftID,
            requestID: originalRequestID,
            now: clock.now()
        )
        let lookupGate = DraftServiceGate()
        let service = ReconciliationDraftService(firstListGate: lookupGate)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("slow-no-match-grace"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            now: { clock.now() }
        )

        let firstLookup = Task {
            try await engine.createDraft(
                original,
                accountID: testAccount.id,
                requestID: UUID()
            )
        }
        await lookupGate.waitUntilEntered()
        clock.advance(by: 30)
        let newest = draftAutosaveRequest(
            draftID: original.draftID,
            subject: "Newest",
            bodyHTML: "<p>Newest durable edit</p>"
        )
        let staged = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: newest,
            now: clock.now()
        )
        clock.advance(by: 10)
        await lookupGate.release()
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await firstLookup.value
        }

        clock.advance(by: 29.999)
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(
                newest,
                accountID: testAccount.id,
                requestID: UUID()
            )
        }
        #expect(await service.createCallCount() == 0)
        let waiting = try #require(try persistence.draft(
            accountID: testAccount.id,
            draftID: original.draftID
        ))
        #expect(waiting.subject == "Newest")
        #expect(waiting.updatedAt >= staged.updatedAt)

        clock.advance(by: 0.001)
        let created = try await engine.createDraft(
            newest,
            accountID: testAccount.id,
            requestID: UUID()
        )
        #expect(created.gmailDraftID == "gmail-created")
        #expect(await service.createCallCount() == 1)
    }

    @Test func resumedEligibleExplicitCreateStillRunsDelayedDuplicateCleanup() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let clock = DraftTestDateClock(Date(timeIntervalSince1970: 2_000))
        let originalRequestID = UUID()
        let request = draftAutosaveRequest(
            draftID: "eligible-create-resume",
            subject: "Resume safely",
            bodyHTML: "<p>Resume safely</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: request,
            requestID: originalRequestID,
            now: clock.now()
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: originalRequestID,
            now: clock.now()
        )
        _ = try persistence.recordDraftCreateNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: clock.now(),
            graceInterval: 30
        )
        clock.advance(by: 30)
        let eligible = try persistence.recordDraftCreateNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: clock.now(),
            graceInterval: 30
        )
        guard case .createEligible = eligible else {
            Issue.record("second complete no-match must persist create eligibility")
            return
        }

        let resumedRequestID = UUID()
        let claim = MailOperationClaimRequest(
            accountID: testAccount.id,
            requestID: resumedRequestID,
            operationID: "createDraft",
            inputFingerprint: "eligible-create-resume",
            resourceKind: "draft",
            recoveryDraftID: request.draftID,
            audit: MailOperationAuditMetadata(
                accountHash: "account",
                resourceHashes: [],
                actorKind: "user",
                actorSessionHash: nil,
                risk: .draftWrite
            )
        )
        #expect(persistence.claimMailOperation(claim) == .won)
        let service = ReconciliationDraftService()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("eligible-create-resume"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            now: { clock.now() }
        )

        let created = try await engine.createDraft(
            request,
            accountID: testAccount.id,
            requestID: resumedRequestID
        )

        #expect(created.gmailDraftID == "gmail-created")
        #expect(await service.createCallCount() == 1)
        #expect(await service.listRequests().count == 1)
    }

    @Test func ambientPostCreateCleanupObligationSurvivesFailureAndRestart() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-create-cleanup-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let persistence = try MailPersistenceController(storeURL: storeURL)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "ambient-cleanup-restart",
            subject: "Cleanup later",
            bodyHTML: "<p>Cleanup later</p>"
        )
        let originalRequestID = UUID()
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: request,
            requestID: originalRequestID,
            now: Date(timeIntervalSince1970: 3_000)
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: originalRequestID,
            now: Date(timeIntervalSince1970: 3_000)
        )
        _ = try persistence.recordDraftCreateNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: Date(timeIntervalSince1970: 3_000),
            graceInterval: 30
        )
        _ = try persistence.recordDraftCreateNoMatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            now: Date(timeIntervalSince1970: 3_030),
            graceInterval: 30
        )

        let cleanupGate = DraftServiceGate()
        let failingService = ReconciliationDraftService(
            pages: [
                "<first>": (
                    ids: ["gmail-created", "gmail-delayed"],
                    nextPageToken: nil
                ),
            ],
            exactDraftIDs: ["gmail-created", "gmail-delayed"],
            firstListGate: cleanupGate,
            failingDeleteDraftID: "gmail-delayed"
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("ambient-cleanup-obligation"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in failingService }
        )
        let save = Task { try await engine.saveDraft(request) }

        await cleanupGate.waitUntilEntered()
        let beforeCleanup = try #require(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ))
        #expect(beforeCleanup.gmailDraftID == "gmail-created")
        #expect(beforeCleanup.syncState == .createUncertain)
        await cleanupGate.release()
        let afterFailure = try await save.value
        #expect(afterFailure.syncState == .createUncertain)
        #expect(afterFailure.gmailDraftID == "gmail-created")

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let recoveryService = ReconciliationDraftService(
            pages: [
                "<first>": (
                    ids: ["gmail-created", "gmail-delayed"],
                    nextPageToken: nil
                ),
            ],
            exactDraftIDs: ["gmail-created", "gmail-delayed"]
        )
        let recoveredEngine = NativeZenMailEngine(
            persistence: reopened,
            tokenStore: makeDraftTestTokenStore("ambient-cleanup-restart"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in recoveryService }
        )

        #expect(await recoveredEngine.scheduleDraftRecoveryHeartbeat(
            accountID: testAccount.id
        ) == 1)
        for _ in 0..<100_000 {
            if try reopened.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )?.syncState == .synced {
                break
            }
            await Task.yield()
        }
        let recovered = try #require(try reopened.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ))
        #expect(recovered.syncState == .synced)
        #expect(recovered.gmailDraftID == "gmail-created")
        #expect(await recoveryService.deletedDraftIDs() == ["gmail-delayed"])
        #expect(await recoveryService.updateDraftIDs() == ["gmail-created"])
        #expect(await failingService.createCallCount() == 1)
        #expect(await recoveryService.createCallCount() == 0)
    }

    @Test func knownIDPostCreateFetchFailureSurvivesSQLiteRestartAndRecovers() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-known-id-fetch-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let request = draftAutosaveRequest(
            draftID: "known-id-fetch-restart",
            subject: "Fetch later",
            bodyHTML: "<p>Fetch later</p>"
        )
        let failingService = ReconciliationDraftService(
            pages: [
                "<first>": (
                    ids: ["gmail-created", "gmail-delayed"],
                    nextPageToken: nil
                ),
            ],
            exactDraftIDs: ["gmail-created", "gmail-delayed"],
            failingFetchDraftID: "gmail-created"
        )
        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(testAccount, makeActive: true)
            try makeDraftEligibleForPostCreateCleanup(
                persistence: persistence,
                request: request,
                now: Date(timeIntervalSince1970: 5_000)
            )
            let engine = NativeZenMailEngine(
                persistence: persistence,
                tokenStore: makeDraftTestTokenStore("known-id-fetch-failure"),
                oauthClient: draftUnusedOAuthClient(),
                gmailServiceFactory: { _ in failingService }
            )

            let afterFailure = try await engine.saveDraft(request)
            #expect(afterFailure.syncState == .createUncertain)
            #expect(afterFailure.gmailDraftID == "gmail-created")
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let obligated = try #require(try reopened.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ))
        #expect(obligated.syncState == .createUncertain)
        #expect(obligated.gmailDraftID == "gmail-created")
        let recoveryService = ReconciliationDraftService(
            pages: [
                "<first>": (
                    ids: ["gmail-created", "gmail-delayed"],
                    nextPageToken: nil
                ),
            ],
            exactDraftIDs: ["gmail-created", "gmail-delayed"]
        )
        let recoveredEngine = NativeZenMailEngine(
            persistence: reopened,
            tokenStore: makeDraftTestTokenStore("known-id-fetch-recovery"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in recoveryService }
        )

        #expect(await recoveredEngine.scheduleDraftRecoveryHeartbeat(
            accountID: testAccount.id
        ) == 1)
        #expect(await waitForDraftTestCondition {
            (try? reopened.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )?.syncState) == .synced
        })
        #expect(await failingService.fetchDraftIDs() == ["gmail-created"])
        #expect(await failingService.createCallCount() == 1)
        #expect(await recoveryService.createCallCount() == 0)
        #expect(await recoveryService.deletedDraftIDs() == ["gmail-delayed"])
        #expect(await recoveryService.updateDraftIDs() == ["gmail-created"])
    }

    @Test func knownIDPostCreateExactMatchCapSurvivesSQLiteRestartAndRecovers() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zenmail-known-id-cap-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("mail.sqlite")
        let request = draftAutosaveRequest(
            draftID: "known-id-cap-restart",
            subject: "Cap later",
            bodyHTML: "<p>Cap later</p>"
        )
        let cappedService = ReconciliationDraftService(pages: [
            "<first>": (
                ids: (0..<2_000).map { "candidate-\($0)" },
                nextPageToken: nil
            ),
        ])
        do {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(testAccount, makeActive: true)
            try makeDraftEligibleForPostCreateCleanup(
                persistence: persistence,
                request: request,
                now: Date(timeIntervalSince1970: 6_000)
            )
            let engine = NativeZenMailEngine(
                persistence: persistence,
                tokenStore: makeDraftTestTokenStore("known-id-cap-failure"),
                oauthClient: draftUnusedOAuthClient(),
                gmailServiceFactory: { _ in cappedService }
            )

            let afterCap = try await engine.saveDraft(request)
            #expect(afterCap.syncState == .createUncertain)
            #expect(afterCap.gmailDraftID == "gmail-created")
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let obligated = try #require(try reopened.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ))
        #expect(obligated.syncState == .createUncertain)
        #expect(obligated.gmailDraftID == "gmail-created")
        let recoveryService = ReconciliationDraftService(
            pages: [
                "<first>": (
                    ids: ["gmail-created", "gmail-delayed"],
                    nextPageToken: nil
                ),
            ],
            exactDraftIDs: ["gmail-created", "gmail-delayed"]
        )
        let recoveredEngine = NativeZenMailEngine(
            persistence: reopened,
            tokenStore: makeDraftTestTokenStore("known-id-cap-recovery"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in recoveryService }
        )

        #expect(await recoveredEngine.scheduleDraftRecoveryHeartbeat(
            accountID: testAccount.id
        ) == 1)
        #expect(await waitForDraftTestCondition {
            (try? reopened.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )?.syncState) == .synced
        })
        #expect(await cappedService.fetchDraftIDs().isEmpty)
        #expect(await cappedService.createCallCount() == 1)
        #expect(await recoveryService.createCallCount() == 0)
        #expect(await recoveryService.deletedDraftIDs() == ["gmail-delayed"])
        #expect(await recoveryService.updateDraftIDs() == ["gmail-created"])
    }

    @Test func uncertainCreatePageFailurePreservesUncertaintyWithoutCreating() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let requestID = UUID()
        let request = draftAutosaveRequest(
            draftID: "page-failure",
            subject: "Still uncertain",
            bodyHTML: "<p>Still uncertain</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: request,
            requestID: requestID
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: requestID
        )
        let service = ReconciliationDraftService(
            pages: ["<first>": (ids: ["candidate"], nextPageToken: "page-2")],
            failingListPageKey: "page-2"
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("page-failure"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }

        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .createUncertain)
        #expect(await service.listRequests().map(\.pageToken) == [nil, "page-2"])
        #expect(await service.createCallCount() == 0)
    }

    @Test func uncertainCreateTwoThousandCandidateCapPreservesUncertainty() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let requestID = UUID()
        let request = draftAutosaveRequest(
            draftID: "match-cap",
            subject: "Bounded lookup",
            bodyHTML: "<p>Bounded lookup</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: request,
            requestID: requestID
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: requestID
        )
        let service = ReconciliationDraftService(pages: [
            "<first>": (
                ids: (0..<2_000).map { "candidate-\($0)" },
                nextPageToken: nil
            ),
        ])
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("match-cap"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }

        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .createUncertain)
        #expect(await service.fetchDraftIDs().isEmpty)
        #expect(await service.createCallCount() == 0)
    }

    @Test func reconciliationCompletionKeepsANewerDurableEditDirtyAndPreservesItsTimestamp() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let clock = DraftTestDateClock(Date(timeIntervalSince1970: 4_000))
        let requestID = UUID()
        let original = draftAutosaveRequest(
            draftID: "newer-edit-race",
            subject: "Original",
            bodyHTML: "<p>Original</p>"
        )
        _ = try persistence.prepareDraftCreate(
            accountID: testAccount.id,
            request: original,
            requestID: requestID,
            now: clock.now()
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: original.draftID,
            requestID: requestID,
            now: clock.now()
        )
        let updateGate = DraftServiceGate()
        let service = ReconciliationDraftService(
            pages: ["<first>": (ids: ["gmail-retained"], nextPageToken: nil)],
            exactDraftIDs: ["gmail-retained"],
            updateGate: updateGate
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("newer-edit-race"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            now: { clock.now() }
        )
        let recovery = Task {
            try await engine.createDraft(
                original,
                accountID: testAccount.id,
                requestID: UUID()
            )
        }

        await updateGate.waitUntilEntered()
        clock.advance(by: 60)
        let newest = draftAutosaveRequest(
            draftID: original.draftID,
            subject: "Newest",
            bodyHTML: "<p>Newest local edit</p>"
        )
        let staged = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: newest,
            now: clock.now()
        )
        await updateGate.release()
        _ = try await recovery.value

        let durable = try #require(try persistence.draft(
            accountID: testAccount.id,
            draftID: original.draftID
        ))
        #expect(durable.gmailDraftID == "gmail-retained")
        #expect(durable.syncState == .dirty)
        #expect(durable.subject == "Newest")
        #expect(durable.bodyHTML == "<p>Newest local edit</p>")
        #expect(durable.updatedAt == staged.updatedAt)
    }

    @Test func engineHeartbeatQueuesDraftRecoveryWithoutWaitingForGmail() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "heartbeat-dirty",
            subject: "Recover me",
            bodyHTML: "<p>Recover me</p>"
        )
        _ = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request
        )
        let gate = DraftServiceGate()
        let service = ReconciliationDraftService(createGate: gate)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("heartbeat-dirty"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let scheduled = await engine.scheduleDraftRecoveryHeartbeat(accountID: testAccount.id)
        #expect(scheduled == 1)
        await gate.waitUntilEntered()
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .creating)

        // A repeated heartbeat wraps its cursor but recognizes the active key.
        #expect(await engine.scheduleDraftRecoveryHeartbeat(accountID: testAccount.id) == 0)
        await gate.release()
        for _ in 0..<100_000 {
            if try persistence.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )?.syncState == .synced {
                break
            }
            await Task.yield()
        }

        let recovered = try #require(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ))
        #expect(recovered.syncState == .synced)
        #expect(recovered.gmailDraftID == "gmail-created")
        #expect(await service.createCallCount() == 1)
    }

    @Test(arguments: [DraftAutosaveRetirementReason.send, .delete])
    func fenceAfterRecoveryPreparePreventsOrdinaryGmailDispatch(
        reason: DraftAutosaveRetirementReason
    ) async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "heartbeat-post-prepare-fence",
            subject: "Do not dispatch",
            bodyHTML: "<p>Do not dispatch</p>"
        )
        _ = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request
        )
        let service = ReconciliationDraftService()
        let factory = GatedDraftServiceFactory(service: service)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("heartbeat-post-prepare-fence"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { account in factory.makeService(for: account) }
        )

        #expect(await engine.scheduleDraftRecoveryHeartbeat(accountID: testAccount.id) == 1)
        await factory.waitUntilEntered()
        let begin = await engine.beginDraftAutosave(
            accountID: testAccount.id,
            draftID: request.draftID,
            slot: .compose
        )
        guard case .opened(let session) = begin else {
            Issue.record("the post-prepare fence requires a new coordinator session")
            return
        }
        #expect(await engine.retireDraftAutosave(session, reason: reason))
        factory.release()

        for _ in 0..<100_000 {
            let createCount = await service.createCallCount()
            let listRequests = await service.listRequests()
            let updateDraftIDs = await service.updateDraftIDs()
            let deletedDraftIDs = await service.deletedDraftIDs()
            if createCount > 0
                || !listRequests.isEmpty
                || !updateDraftIDs.isEmpty
                || !deletedDraftIDs.isEmpty {
                break
            }
            await Task.yield()
        }
        #expect(await service.createCallCount() == 0)
        #expect(await service.listRequests().isEmpty)
        #expect(await service.updateDraftIDs().isEmpty)
        #expect(await service.deletedDraftIDs().isEmpty)
    }

    @Test func heartbeatDemandRunsAfterActiveCreateFails() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "heartbeat-active-failure",
            subject: "Recover after failure",
            bodyHTML: "<p>Recover after failure</p>"
        )
        let createGate = DraftServiceGate()
        let service = ReconciliationDraftService(
            createGate: createGate,
            includeAcceptedCreateInLookup: true,
            createFailuresRemaining: 1
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("heartbeat-active-failure"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let activeSave = Task { try await engine.saveDraft(request) }
        await createGate.waitUntilEntered()
        #expect(await engine.scheduleDraftRecoveryHeartbeat(
            accountID: testAccount.id
        ) == 0)
        await createGate.release()
        _ = try await activeSave.value

        for _ in 0..<100_000 {
            if try persistence.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )?.syncState == .synced {
                break
            }
            await Task.yield()
        }
        let recovered = try #require(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ))
        #expect(recovered.syncState == .synced)
        #expect(recovered.gmailDraftID == "gmail-accepted")
        #expect(await service.createCallCount() == 1)
        #expect(await service.listRequests().count == 1)
        #expect(await service.updateDraftIDs() == ["gmail-accepted"])
    }

    @Test func heartbeatCompletesStableMessageIDCleanupForTombstone() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "heartbeat-tombstone",
            subject: "Delete everywhere",
            bodyHTML: "<p>Delete everywhere</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: request.draftID,
            gmailDraftID: "gmail-known"
        )
        try persistence.tombstoneDraft(
            accountID: testAccount.id,
            draftID: request.draftID
        )
        let service = ReconciliationDraftService(
            pages: [
                "<first>": (ids: ["gmail-delayed"], nextPageToken: nil),
            ],
            exactDraftIDs: ["gmail-delayed"]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("heartbeat-tombstone"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        #expect(await engine.scheduleDraftRecoveryHeartbeat(
            accountID: testAccount.id
        ) == 1)
        for _ in 0..<20_000 {
            if try persistence.draftRecoveryBatch(
                accountID: testAccount.id,
                limit: 20
            ).isEmpty {
                break
            }
            await Task.yield()
        }

        #expect(try persistence.draftRecoveryBatch(
            accountID: testAccount.id,
            limit: 20
        ).isEmpty)
        #expect(await service.listRequests().count == 1)
        #expect(Set(await service.deletedDraftIDs()) == Set([
            "gmail-known",
            "gmail-delayed",
        ]))
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func deleteTombstonesBeforeWaitingForACompleteRemoteLookup() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "delete-before-lookup",
            subject: "Delete now",
            bodyHTML: "<p>Delete now</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: request.draftID,
            gmailDraftID: "gmail-known"
        )
        let lookupGate = DraftServiceGate()
        let service = ReconciliationDraftService(firstListGate: lookupGate)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("delete-before-lookup"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let deletion = Task {
            try await engine.deleteDraft(
                id: request.draftID,
                accountID: testAccount.id,
                requestID: UUID()
            )
        }
        await lookupGate.waitUntilEntered()

        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .tombstoned)

        await lookupGate.release()
        #expect(try await deletion.value == .remoteDeleted)
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(await service.deletedDraftIDs() == ["gmail-known"])
    }

    @Test func deleteWaitsBehindAnAcceptedCreateOnlyAfterTheLocalTombstone() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "delete-overlapping-create",
            subject: "Overlap",
            bodyHTML: "<p>Overlap</p>"
        )
        let createGate = DraftServiceGate()
        let service = ReconciliationDraftService(createGate: createGate)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("delete-overlapping-create"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let creation = Task { try await engine.saveDraft(request) }
        await createGate.waitUntilEntered()
        let deletion = Task {
            try await engine.deleteDraft(
                id: request.draftID,
                accountID: testAccount.id,
                requestID: UUID()
            )
        }
        for _ in 0..<100_000 {
            if try persistence.draftForRecovery(
                accountID: testAccount.id,
                draftID: request.draftID
            )?.syncState == .tombstoned {
                break
            }
            await Task.yield()
        }
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)

        await createGate.release()
        _ = try await creation.value
        #expect(try await deletion.value == .localTombstoned)
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(await service.deletedDraftIDs() == ["gmail-created"])
    }

    @Test func terminalCleanupFindsResponseLostCreateAcrossEveryLookupPage() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "delete-response-lost",
            subject: "Lost response",
            bodyHTML: "<p>Lost response</p>"
        )
        _ = try persistence.stageDraftSnapshot(
            accountID: testAccount.id,
            request: request
        )
        let createRequestID = UUID()
        _ = try persistence.reserveDraftRemoteCreate(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: createRequestID
        )
        _ = try persistence.markDraftCreateUncertain(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: createRequestID
        )
        _ = try persistence.prepareDraftDelete(
            accountID: testAccount.id,
            draftID: request.draftID,
            requestID: UUID()
        )
        let service = ReconciliationDraftService(
            pages: [
                "<first>": (ids: ["not-exact"], nextPageToken: "page-2"),
                "page-2": (ids: ["gmail-lost"], nextPageToken: nil),
            ],
            exactDraftIDs: ["gmail-lost"]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("delete-response-lost"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        #expect(await engine.scheduleDraftRecoveryHeartbeat(accountID: testAccount.id) == 1)
        for _ in 0..<100_000 {
            if (try? persistence.draftForRecovery(
                accountID: testAccount.id,
                draftID: request.draftID
            )) == nil {
                break
            }
            await Task.yield()
        }

        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(await service.listRequests().map(\.pageToken) == [nil, "page-2"])
        #expect(await service.fetchDraftIDs() == ["gmail-lost", "not-exact"])
        #expect(await service.deletedDraftIDs() == ["gmail-lost"])
    }

    @Test func terminalLookupPageFailureRetainsTheTombstoneForRetry() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "delete-page-failure",
            subject: "Retry cleanup",
            bodyHTML: "<p>Retry cleanup</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        try persistence.tombstoneDraft(
            accountID: testAccount.id,
            draftID: request.draftID
        )
        let service = ReconciliationDraftService(failingListPageKey: "<first>")
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("delete-page-failure"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        #expect(await engine.scheduleDraftRecoveryHeartbeat(accountID: testAccount.id) == 1)
        for _ in 0..<10_000 { await Task.yield() }

        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .tombstoned)
        #expect(await service.deletedDraftIDs().isEmpty)
    }

    @Test func heartbeatReplaysDeletePendingReceiptAndRemovesTerminalRow() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = draftAutosaveRequest(
            draftID: "heartbeat-delete-pending",
            subject: "Delete pending",
            bodyHTML: "<p>Delete pending</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: request.draftID,
            gmailDraftID: "gmail-delete"
        )
        let claim = MailOperationClaimRequest(
            accountID: testAccount.id,
            requestID: UUID(),
            operationID: "deleteDraft",
            inputFingerprint: "heartbeat-delete-pending",
            resourceKind: "draft",
            recoveryDraftID: request.draftID,
            audit: MailOperationAuditMetadata(
                accountHash: "account",
                resourceHashes: [],
                actorKind: "user",
                actorSessionHash: nil,
                risk: .destructive
            )
        )
        #expect(persistence.claimMailOperation(claim) == .won)
        #expect(persistence.persistMailOperationApproval(
            for: claim,
            draftID: request.draftID,
            outcome: .approved
        ) == .preparedNativeDraft)
        try persistence.recoverInterruptedMailOperations()
        let service = ReconciliationDraftService(
            pages: [
                "<first>": (ids: ["gmail-delayed-delete"], nextPageToken: nil),
            ],
            exactDraftIDs: ["gmail-delayed-delete"]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("heartbeat-delete-pending"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        #expect(await engine.scheduleDraftRecoveryHeartbeat(
            accountID: testAccount.id
        ) == 1)
        for _ in 0..<20_000 {
            if try persistence.draftRecoveryBatch(
                accountID: testAccount.id,
                limit: 20
            ).isEmpty {
                break
            }
            await Task.yield()
        }

        #expect(try persistence.draftRecoveryBatch(
            accountID: testAccount.id,
            limit: 20
        ).isEmpty)
        #expect(Set(await service.deletedDraftIDs()) == Set([
            "gmail-delete",
            "gmail-delayed-delete",
        ]))
        guard case .terminalReplay(let data) = persistence.claimMailOperation(claim) else {
            Issue.record("recovered delete must leave a replayable terminal receipt")
            return
        }
        let envelope = try JSONDecoder().decode(MailOperationEnvelope.self, from: data)
        #expect(envelope.operationID == "deleteDraft")
        #expect(envelope.requestID == claim.requestID)
        guard case .success(_, .deleteDraft(let disposition)) = envelope.outcome else {
            Issue.record("recovered delete receipt must replay success")
            return
        }
        #expect(disposition == .remoteDeleted)
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func preDispatchAttachmentFailureRollsCreatingBackToDirtyAndRetrySucceeds() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-create-rollback-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "retryable" })
        let attachment = OutgoingAttachment(
            id: "retryable", filename: "file.txt", mimeType: "text/plain", byteCount: 7
        )
        let request = DraftSaveRequest(
            draftID: "retryable-create", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Retry", bodyHTML: "<p>Retry</p>", attachments: [attachment]
        )
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("create-rollback"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            outgoingAttachmentStore: staging
        )

        await #expect(throws: OutgoingAttachmentError.unavailable) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID)?.syncState == .dirty)
        #expect(await service.calls.isEmpty)

        _ = try staging.stage(
            Data("payload".utf8), filename: attachment.filename, mimeType: attachment.mimeType,
            accountID: testAccount.id, draftID: request.draftID
        )
        let retried = try await engine.saveDraft(request)

        #expect(retried.syncState == .synced)
        #expect(retried.gmailDraftID == "gmail-draft-1")
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func dispatchedRemoteCreateFailureRemainsUncertainAndKeepsStaging() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-create-uncertain-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "uncertain-file" })
        let attachment = try staging.stage(
            Data("payload".utf8), filename: "file.txt", mimeType: "text/plain",
            accountID: testAccount.id, draftID: "uncertain-with-file"
        )
        let request = DraftSaveRequest(
            draftID: "uncertain-with-file", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Keep", bodyHTML: "<p>Keep</p>", attachments: [attachment]
        )
        let service = DraftGmailServiceStub(createError: .syncFailed)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("create-uncertain-file"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            outgoingAttachmentStore: staging
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(request, accountID: testAccount.id, requestID: UUID())
        }

        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID)?.syncState == .createUncertain)
        #expect(try staging.data(for: attachment, accountID: testAccount.id, draftID: request.draftID) == Data("payload".utf8))
        #expect(await service.calls == ["createDraft:nil"])
    }

    @MainActor
    @Test func mailStoreRetryAfterAttachmentPreflightFailureCreatesExactlyOneRemoteDraft() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-ui-create-retry-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "ui-retry" })
        let attachment = OutgoingAttachment(
            id: "ui-retry", filename: "file.txt", mimeType: "text/plain", byteCount: 7
        )
        let request = DraftSaveRequest(
            draftID: "ui-create-retry", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Retry", bodyHTML: "<p>Retry</p>", attachments: [attachment]
        )
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("ui-create-retry"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service },
            outgoingAttachmentStore: staging
        )
        let approvals = RequestScopedMailOperationApprovalStore()
        let executor = MailOperationExecutor(
            engine: engine,
            persistence: persistence,
            approvalStore: approvals,
            auditHasher: DraftUIAuditHasher()
        )
        let store = MailStore(
            engine: engine,
            operations: MailOperationUIRuntimeExecutor(executor: executor, approvalStore: approvals)
        )
        store.handleActiveAccountChange(id: testAccount.id, email: testAccount.email)

        guard case .executorFailure = await store.saveDraft(request).value else {
            Issue.record("missing attachment bytes must fail the first create operation")
            return
        }
        _ = try staging.stage(
            Data("payload".utf8), filename: attachment.filename, mimeType: attachment.mimeType,
            accountID: testAccount.id, draftID: request.draftID
        )

        guard case .success = await store.saveDraft(request).value else {
            Issue.record("retryable create must succeed through the production UI operation path")
            return
        }

        #expect(await service.calls == ["createDraft:nil"])
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID)?.syncState == .synced)
    }

    @MainActor
    @Test func mailStoreSaveOfOrdinaryDirtyDraftDoesNotCreateDuplicateRemoteDraft() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let request = DraftSaveRequest(
            draftID: "ordinary-dirty", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Local", bodyHTML: "<p>Local</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("ordinary-dirty"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let approvals = RequestScopedMailOperationApprovalStore()
        let executor = MailOperationExecutor(
            engine: engine,
            persistence: persistence,
            approvalStore: approvals,
            auditHasher: DraftUIAuditHasher()
        )
        let store = MailStore(
            engine: engine,
            operations: MailOperationUIRuntimeExecutor(executor: executor, approvalStore: approvals)
        )
        store.handleActiveAccountChange(id: testAccount.id, email: testAccount.email)

        guard case .success = await store.saveDraft(request).value else {
            Issue.record("ordinary dirty draft must remain an update")
            return
        }

        #expect(await service.calls.isEmpty)
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID)?.syncState == .dirty)
    }

    @Test func explicitUpdateOfLocalDraftSavesWithoutCreatingRemoteDraft() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-update-local"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let initial = DraftSaveRequest(
            draftID: "local-update", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: initial, syncState: .dirty)
        let changed = DraftSaveRequest(
            draftID: initial.draftID, mode: initial.mode, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )

        let saved = try await engine.updateDraft(
            changed,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(saved.subject == "New")
        #expect(saved.syncState == .dirty)
        #expect(saved.gmailDraftID == nil)
        #expect(await service.calls.isEmpty)
    }

    @Test func explicitDeleteOfDefinitelyLocalDraftTombstonesWithoutHTTP() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-delete-local"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = DraftSaveRequest(
            draftID: "local-delete", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Delete", bodyHTML: "<p>Delete</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)

        let result = try await engine.deleteDraft(
            id: request.draftID,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(result == .localTombstoned)
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID) == nil)
        #expect(await service.calls.isEmpty)
    }

    @Test func explicitDeleteReconcilesSyncedDraftWithoutKnownGmailID() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("delete-inconsistent-local"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = DraftSaveRequest(
            draftID: "synced-without-gmail", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Preserve", bodyHTML: "<p>Preserve</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: request, syncState: .synced
        )

        let result = try await engine.deleteDraft(
            id: request.draftID,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(result == .localTombstoned)
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(await service.calls.isEmpty)
    }

    @Test func explicitUpdateOfGmailDraftPersistsReturnedContainerID() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-update-remote"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let initial = DraftSaveRequest(
            draftID: "remote-update", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: initial, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: initial.draftID,
            gmailDraftID: "gmail-old"
        )
        let changed = DraftSaveRequest(
            draftID: initial.draftID, mode: initial.mode, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )

        let saved = try await engine.updateDraft(
            changed,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(saved.subject == "New")
        #expect(saved.syncState == .synced)
        #expect(saved.gmailDraftID == "gmail-old")
        #expect(await service.calls == ["updateDraft:gmail-old:nil"])
    }

    @Test func explicitUpdateFailureKeepsNewLocalContentAndOldDraftID() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub(updateError: .transportFailed("test"))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-update-failure"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let initial = DraftSaveRequest(
            draftID: "remote-failure", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: initial, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id, draftID: initial.draftID, gmailDraftID: "gmail-old"
        )
        let changed = DraftSaveRequest(
            draftID: initial.draftID, mode: initial.mode, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )

        let saved = try await engine.updateDraft(
            changed,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(saved.subject == "New")
        #expect(saved.bodyHTML == "<p>New</p>")
        #expect(saved.syncState == .dirty)
        #expect(saved.gmailDraftID == "gmail-old")
        #expect(await service.calls == ["updateDraft:gmail-old:nil"])
    }

    @Test func explicitUpdateCancellationKeepsNewLocalContentAndOldDraftID() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub(cancelUpdate: true)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-update-cancel"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let initial = DraftSaveRequest(
            draftID: "cancel-update", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: initial, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id, draftID: initial.draftID, gmailDraftID: "gmail-old"
        )
        let changed = DraftSaveRequest(
            draftID: initial.draftID, mode: initial.mode, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )

        let saved = try await engine.updateDraft(
            changed,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(saved.subject == "New")
        #expect(saved.syncState == .dirty)
        #expect(saved.gmailDraftID == "gmail-old")
    }

    @Test func explicitDeleteOfGmailDraftCallsDeleteAfterDurablePendingTransition() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-delete-remote"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = DraftSaveRequest(
            draftID: "remote-delete", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Delete", bodyHTML: "<p>Delete</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id, draftID: request.draftID, gmailDraftID: "gmail-delete"
        )

        let result = try await engine.deleteDraft(
            id: request.draftID,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(result == .remoteDeleted)
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(await service.calls == ["deleteDraft:gmail-delete"])
    }

    @Test func explicitDeleteMapsOnlyTyped404ToRemoteAlreadyAbsent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let failure = GmailRequestFailure(outcome: .permanentFailure, statusCode: 404, summary: "redacted")
        let service = DraftGmailServiceStub(deleteError: .requestFailed(failure))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-delete-404"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = DraftSaveRequest(
            draftID: "delete-404", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Delete", bodyHTML: "<p>Delete</p>"
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id, draftID: request.draftID, gmailDraftID: "gmail-404"
        )

        let result = try await engine.deleteDraft(
            id: request.draftID,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(result == .remoteAlreadyAbsent)
    }

    @Test func ambientSaveOverCreateUncertainUpdatesLocallyWithoutCreatingAgain() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub(createError: .syncFailed)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("ambient-uncertain"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let requestID = UUID()
        let initial = DraftSaveRequest(
            draftID: "ambient-uncertain", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(initial, accountID: testAccount.id, requestID: requestID)
        }
        let changed = DraftSaveRequest(
            draftID: initial.draftID, mode: initial.mode, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )

        let saved = try await engine.saveDraft(changed)

        #expect(saved.subject == "New")
        #expect(saved.syncState == .createUncertain)
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func explicitCreateIgnoresWrongActiveAccountAndCollidingDraftID() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = testAccount
        let accountB = Account(
            id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#BBBBBB"
        )
        try persistence.upsertAccount(accountA, makeActive: false)
        try persistence.upsertAccount(accountB, makeActive: true)
        let collision = DraftSaveRequest(
            draftID: "collision", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "B", bodyHTML: "<p>B</p>"
        )
        _ = try persistence.upsertDraft(accountID: accountB.id, request: collision, syncState: .dirty)
        let serviceA = DraftGmailServiceStub()
        let serviceB = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-account-collision"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { account in account.id == accountA.id ? serviceA : serviceB }
        )
        let createA = DraftSaveRequest(
            draftID: collision.draftID, mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "A", bodyHTML: "<p>A</p>"
        )

        let saved = try await engine.createDraft(
            createA,
            accountID: accountA.id,
            requestID: UUID()
        )

        #expect(saved.subject == "A")
        #expect(try persistence.draft(accountID: accountB.id, draftID: collision.draftID)?.subject == "B")
        #expect(await serviceA.calls == ["createDraft:nil"])
        #expect(await serviceB.calls.isEmpty)
        #expect(try persistence.activeAccountID() == accountB.id)
    }

    @Test func explicitUpdateAndDeleteIgnoreWrongActiveCollidingAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = testAccount
        let accountB = Account(
            id: "acct-B-update-delete", email: "b@example.com",
            displayName: nil, avatarColor: "#BBBBBB"
        )
        try persistence.upsertAccount(accountA, makeActive: false)
        try persistence.upsertAccount(accountB, makeActive: true)
        let originalA = DraftSaveRequest(
            draftID: "update-delete-collision", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "A-old", bodyHTML: "<p>A-old</p>"
        )
        let originalB = DraftSaveRequest(
            draftID: originalA.draftID, mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "B-preserve", bodyHTML: "<p>B-preserve</p>"
        )
        _ = try persistence.upsertDraft(accountID: accountA.id, request: originalA, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: accountA.id, draftID: originalA.draftID, gmailDraftID: "gmail-A"
        )
        _ = try persistence.upsertDraft(accountID: accountB.id, request: originalB, syncState: .dirty)
        _ = try persistence.markDraftSynced(
            accountID: accountB.id, draftID: originalB.draftID, gmailDraftID: "gmail-B"
        )
        let serviceA = DraftGmailServiceStub()
        let serviceB = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("explicit-update-delete-collision"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { account in account.id == accountA.id ? serviceA : serviceB }
        )
        let changedA = DraftSaveRequest(
            draftID: originalA.draftID, mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "A-new", bodyHTML: "<p>A-new</p>"
        )

        _ = try await engine.updateDraft(changedA, accountID: accountA.id, requestID: UUID())
        _ = try await engine.deleteDraft(
            id: changedA.draftID, accountID: accountA.id, requestID: UUID()
        )

        let preservedB = try #require(
            try persistence.draft(accountID: accountB.id, draftID: originalB.draftID)
        )
        #expect(preservedB.subject == "B-preserve")
        #expect(preservedB.gmailDraftID == "gmail-B")
        #expect(preservedB.syncState == .synced)
        #expect(await serviceA.calls == [
            "updateDraft:gmail-A:nil",
            "deleteDraft:gmail-A",
        ])
        #expect(await serviceB.calls.isEmpty)
        #expect(try persistence.activeAccountID() == accountB.id)
    }

    @Test func explicitCreatePreconditionsPreserveExistingAndResurrectOnlyClearedTombstone() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("create-preconditions"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        func request(_ id: String, _ subject: String) -> DraftSaveRequest {
            DraftSaveRequest(
                draftID: id, mode: .compose, threadID: nil,
                replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
                subject: subject, bodyHTML: "<p>\(subject)</p>"
            )
        }
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: request("live", "Original"), syncState: .dirty
        )
        await #expect(throws: ZenMailExplicitOperationError.alreadyExists) {
            try await engine.createDraft(request("live", "Overwrite"), accountID: testAccount.id, requestID: UUID())
        }
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: request("gmail-tomb", "Remote"), syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id, draftID: "gmail-tomb", gmailDraftID: "gmail-owned"
        )
        try persistence.tombstoneDraft(accountID: testAccount.id, draftID: "gmail-tomb")
        await #expect(throws: ZenMailExplicitOperationError.alreadyExists) {
            try await engine.createDraft(request("gmail-tomb", "Overwrite"), accountID: testAccount.id, requestID: UUID())
        }
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: request("cleared", "Old"), syncState: .dirty
        )
        try persistence.tombstoneDraft(accountID: testAccount.id, draftID: "cleared")
        let resurrected = try await engine.createDraft(
            request("cleared", "Resurrected"), accountID: testAccount.id, requestID: UUID()
        )

        #expect(try persistence.draft(accountID: testAccount.id, draftID: "live")?.subject == "Original")
        #expect(resurrected.subject == "Resurrected")
        #expect(resurrected.syncState == .synced)
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func explicitCreateRejectsDeletePendingAsReconciliationRequired() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("create-delete-pending"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = DraftSaveRequest(
            draftID: "delete-pending-create", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Preserve", bodyHTML: "<p>Preserve</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: request, syncState: .dirty
        )
        let stored = persistence.newBackgroundContext()
        try stored.performAndWait {
            let fetch = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            fetch.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@",
                testAccount.id,
                request.draftID
            )
            let draft = try #require(try stored.fetch(fetch).first)
            draft.setValue("deletePending", forKey: "syncState")
            draft.setValue(UUID().uuidString, forKey: "pendingOperationRequestID")
            draft.setValue("dirty", forKey: "preDeleteSyncState")
            try stored.save()
        }

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.createDraft(
                request,
                accountID: testAccount.id,
                requestID: UUID()
            )
        }
        #expect(await service.calls.isEmpty)
        #expect(try persistence.draft(
            accountID: testAccount.id, draftID: request.draftID
        )?.subject == "Preserve")
    }

    @Test func explicitUpdateRejectsButDeleteTerminalizesCreateUncertain() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("recovery-preconditions"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let request = DraftSaveRequest(
            draftID: "recovery", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Preserve", bodyHTML: "<p>Preserve</p>"
        )
        let context = persistence.newBackgroundContext()
        try context.performAndWait {
            let draft = NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
            draft.setValue(testAccount.id, forKey: "accountID")
            draft.setValue(request.draftID, forKey: "draftID")
            draft.setValue(request.mode.rawValue, forKey: "mode")
            draft.setValue(request.subject, forKey: "subject")
            draft.setValue(request.bodyHTML, forKey: "bodyHTML")
            draft.setValue("createUncertain", forKey: "syncState")
            draft.setValue(false, forKey: "tombstoned")
            draft.setValue(UUID().uuidString, forKey: "pendingOperationRequestID")
            draft.setValue(Date(), forKey: "createdAt")
            draft.setValue(Date(), forKey: "updatedAt")
            try context.save()
        }
        await #expect(throws: ZenMailExplicitOperationError.resourceNotFound) {
            try await engine.updateDraft(
                DraftSaveRequest(
                    draftID: "missing", mode: .compose, threadID: nil,
                    replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
                    subject: "Missing", bodyHTML: ""
                ),
                accountID: testAccount.id,
                requestID: UUID()
            )
        }
        let tombstoned = DraftSaveRequest(
            draftID: "tombstoned", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Gone", bodyHTML: ""
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: tombstoned, syncState: .dirty
        )
        try persistence.tombstoneDraft(accountID: testAccount.id, draftID: tombstoned.draftID)
        await #expect(throws: ZenMailExplicitOperationError.resourceNotFound) {
            try await engine.updateDraft(tombstoned, accountID: testAccount.id, requestID: UUID())
        }
        await #expect(throws: ZenMailExplicitOperationError.resourceNotFound) {
            try await engine.deleteDraft(
                id: tombstoned.draftID, accountID: testAccount.id, requestID: UUID()
            )
        }
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.updateDraft(request, accountID: testAccount.id, requestID: UUID())
        }
        await #expect(throws: NativeDraftDeletionError.transient) {
            try await engine.deleteDraft(id: request.draftID, accountID: testAccount.id, requestID: UUID())
        }
        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .tombstoned)
        #expect(await service.calls.isEmpty)
    }

    @Test func explicitDraftMutationsPersistRecoveryStateBeforeEachHTTPCall() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storeURL = directory.appendingPathComponent("live-controller.sqlite")
        let persistence = try MailPersistenceController(storeURL: storeURL)
        try persistence.upsertAccount(testAccount, makeActive: true)

        let createGate = DraftServiceGate()
        let createService = DraftGmailServiceStub(gate: createGate)
        let createEngine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("barrier-create"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in createService }
        )
        let createID = UUID()
        let createRequest = DraftSaveRequest(
            draftID: "barrier-create", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Create", bodyHTML: "<p>Create</p>"
        )
        try await createEngine.start()
        let createTask = Task {
            try await createEngine.createDraft(
                createRequest, accountID: testAccount.id, requestID: createID
            )
        }
        await createGate.waitUntilEntered()
        let creating = try #require(
            try persistence.draft(accountID: testAccount.id, draftID: createRequest.draftID)
        )
        #expect(creating.syncState == .creating)
        #expect(creating.subject == "Create")
        #expect(try fetchDraftFlag(
            persistence: persistence, draftID: createRequest.draftID,
            key: "pendingOperationRequestID"
        ) as? String == createID.uuidString)
        try await createEngine.start()
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: createRequest.draftID
        )?.syncState == .creating)
        let liveSecondController = try MailPersistenceController(storeURL: storeURL)
        #expect(try liveSecondController.draft(
            accountID: testAccount.id,
            draftID: createRequest.draftID
        )?.syncState == .creating)
        createTask.cancel()
        await createGate.release()
        #expect(try await createTask.value.syncState == .synced)

        let updateRequest = DraftSaveRequest(
            draftID: "barrier-update", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Old", bodyHTML: "<p>Old</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: updateRequest, syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: updateRequest.draftID,
            gmailDraftID: "gmail-update"
        )
        let updateGate = DraftServiceGate()
        let updateService = DraftGmailServiceStub(gate: updateGate)
        let updateEngine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("barrier-update"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in updateService }
        )
        let changed = DraftSaveRequest(
            draftID: updateRequest.draftID, mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "New", bodyHTML: "<p>New</p>"
        )
        let updateTask = Task {
            try await updateEngine.updateDraft(
                changed, accountID: testAccount.id, requestID: UUID()
            )
        }
        await updateGate.waitUntilEntered()
        let dirty = try #require(
            try persistence.draft(accountID: testAccount.id, draftID: updateRequest.draftID)
        )
        #expect(dirty.syncState == .dirty)
        #expect(dirty.subject == "New")
        #expect(dirty.gmailDraftID == "gmail-update")
        updateTask.cancel()
        await updateGate.release()
        #expect(try await updateTask.value.syncState == .synced)

        let deleteGate = DraftServiceGate()
        let deleteService = DraftGmailServiceStub(gate: deleteGate)
        let deleteEngine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("barrier-delete"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in deleteService }
        )
        let deleteID = UUID()
        let deleteClaim = MailOperationClaimRequest(
            accountID: testAccount.id,
            requestID: deleteID,
            operationID: "deleteDraft",
            inputFingerprint: "live-delete",
            resourceKind: "draft",
            recoveryDraftID: updateRequest.draftID,
            audit: MailOperationAuditMetadata(
                accountHash: "account",
                resourceHashes: [],
                actorKind: "agent",
                actorSessionHash: nil,
                risk: .destructive
            )
        )
        #expect(persistence.claimMailOperation(deleteClaim) == .won)
        try await deleteEngine.start()
        let deleteTask = Task {
            try await deleteEngine.deleteDraft(
                id: updateRequest.draftID,
                accountID: testAccount.id,
                requestID: deleteID
            )
        }
        await deleteGate.waitUntilEntered()
        let pending = try #require(
            try persistence.draftForRecovery(
                accountID: testAccount.id,
                draftID: updateRequest.draftID
            )
        )
        #expect(pending.syncState == .tombstoned)
        #expect(pending.gmailDraftID == "gmail-update")
        #expect(try fetchDraftFlag(
            persistence: persistence, draftID: updateRequest.draftID,
            key: "pendingOperationRequestID"
        ) as? String == deleteID.uuidString)
        #expect(try fetchDraftFlag(
            persistence: persistence, draftID: updateRequest.draftID,
            key: "preDeleteSyncState"
        ) as? String == "synced")
        try await deleteEngine.start()
        #expect(persistence.claimMailOperation(deleteClaim) == .inProgress)
        let secondWhileDeleteIsLive = try MailPersistenceController(storeURL: storeURL)
        #expect(secondWhileDeleteIsLive.claimMailOperation(deleteClaim) == .inProgress)
        deleteTask.cancel()
        await deleteGate.release()
        #expect(try await deleteTask.value == .remoteDeleted)
    }

    @Test func ambientSaveCannotOverwriteDeletePendingDuringRemoteDelete() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let original = DraftSaveRequest(
            draftID: "ambient-delete-race", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Original", bodyHTML: "<p>Original</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id, request: original, syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: original.draftID,
            gmailDraftID: "gmail-ambient-delete"
        )
        let requestID = UUID()
        let claim = MailOperationClaimRequest(
            accountID: testAccount.id,
            requestID: requestID,
            operationID: "deleteDraft",
            inputFingerprint: "delete-race",
            resourceKind: "draft",
            recoveryDraftID: original.draftID,
            audit: MailOperationAuditMetadata(
                accountHash: "account", resourceHashes: [], actorKind: "user",
                actorSessionHash: nil, risk: .destructive
            )
        )
        #expect(persistence.claimMailOperation(claim) == .won)
        #expect(persistence.persistMailOperationApproval(
            for: claim,
            draftID: original.draftID,
            outcome: .approved
        ) == .preparedNativeDraft)
        let deleteGate = DraftServiceGate()
        let service = DraftGmailServiceStub(deleteGate: deleteGate)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("ambient-delete-race"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let deletion = Task {
            try await engine.deleteDraft(
                id: original.draftID,
                accountID: testAccount.id,
                requestID: requestID
            )
        }
        await deleteGate.waitUntilEntered()

        let ambientCompletion = DraftMutationCompletionProbe()
        let ambientSave = Task {
            let result = try await engine.saveDraft(DraftSaveRequest(
                draftID: original.draftID, mode: .compose, threadID: nil,
                replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
                subject: "Overwrite", bodyHTML: "<p>Overwrite</p>"
            ))
            await ambientCompletion.complete()
            return result
        }

        await drainNativeDraftTasks()
        #expect(!(await ambientCompletion.isComplete()))
        await deleteGate.release()
        #expect(try await deletion.value == .remoteDeleted)
        let ambientResult = try await ambientSave.value

        #expect(ambientResult.syncState == .tombstoned)
        #expect(ambientResult.subject == "Original")
        let pending = try #require(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: original.draftID
        ))
        #expect(pending.syncState == .tombstoned)
        #expect(pending.subject == "Original")
        #expect(try fetchDraftFlag(
            persistence: persistence,
            draftID: original.draftID,
            key: "pendingOperationRequestID"
        ) as? String == requestID.uuidString)
        #expect(await service.calls == ["deleteDraft:gmail-ambient-delete"])
        #expect(await ambientCompletion.isComplete())
    }

    @Test func composeDraftIDIsScopedByAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let secondAccount = Account(
            id: "acct-2",
            email: "other@example.com",
            displayName: nil,
            avatarColor: "#606068"
        )
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertAccount(secondAccount, makeActive: false)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-account-scope"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in DraftReadOnlyServiceStub() }
        )

        _ = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "compose:new",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["first@example.com"],
                cc: [],
                bcc: [],
                subject: "First",
                bodyHTML: "<p>Account one</p>"
            )
        )

        try await engine.switchAccount(id: secondAccount.id)
        _ = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "compose:new",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["second@example.com"],
                cc: [],
                bcc: [],
                subject: "Second",
                bodyHTML: "<p>Account two</p>"
            )
        )

        let secondDraft = try await engine.draft(id: "compose:new")
        try await engine.switchAccount(id: testAccount.id)
        let firstDraft = try await engine.draft(id: "compose:new")

        #expect(secondDraft?.subject == "Second")
        #expect(secondDraft?.bodyHTML == "<p>Account two</p>")
        #expect(firstDraft?.subject == "First")
        #expect(firstDraft?.bodyHTML == "<p>Account one</p>")
        #expect(try fetchDraftCount(persistence: persistence, draftID: "compose:new") == 2)
    }

    @Test func replyDraftPersistsAndReloadsByStableID() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in DraftReadOnlyServiceStub() }
        )
        let request = DraftSaveRequest(
            draftID: "reply:thread-1",
            mode: .reply,
            threadID: "thread-1",
            replyToRFCMessageID: "<old@example.com>",
            to: ["friend@example.com"],
            cc: [],
            bcc: [],
            subject: "Re: Status",
            bodyHTML: "<p>Working</p>"
        )

        _ = try await engine.saveDraft(request)
        let loaded = try await engine.draft(id: "reply:thread-1")

        #expect(loaded?.bodyHTML == "<p>Working</p>")
        #expect(loaded?.syncState == .dirty)
    }

    @Test func saveDraftCreatesRemoteDraftAndMarksItSynced() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-create"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let saved = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "compose:new",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>"
            )
        )

        #expect(saved.gmailDraftID == "gmail-draft-1")
        #expect(saved.syncState == .synced)
        #expect(await service.calls == ["createDraft:nil"])
    }

    @Test func savingASyncedDraftUpdatesTheExistingRemoteDraft() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-update"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        _ = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "reply:thread-1",
                mode: .reply,
                threadID: "thread-1",
                replyToRFCMessageID: "<old@example.com>",
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Re: Status",
                bodyHTML: "<p>First</p>"
            )
        )

        let updated = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "reply:thread-1",
                mode: .reply,
                threadID: "thread-1",
                replyToRFCMessageID: "<old@example.com>",
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Re: Status",
                bodyHTML: "<p>Second</p>"
            )
        )

        #expect(updated.gmailDraftID == "gmail-draft-1")
        #expect(updated.syncState == .synced)
        #expect(await service.calls == [
            "createDraft:thread-1",
            "updateDraft:gmail-draft-1:thread-1",
        ])
    }

    @Test func deletingADirtyDraftRemovesItAfterTerminalCleanup() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-delete"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in
                DraftGmailServiceStub(createServiceError: .requestFailed(GmailRequestFailure(
                    outcome: .permanentFailure,
                    statusCode: 400,
                    summary: "redacted"
                )))
            }
        )

        let saved = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "reply:thread-2",
                mode: .reply,
                threadID: "thread-2",
                replyToRFCMessageID: "<older@example.com>",
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Re: Later",
                bodyHTML: "<p>Unsynced</p>"
            )
        )
        try await engine.deleteDraft(id: saved.draftID)

        let loaded = try await engine.draft(id: saved.draftID)
        let tombstoned = try fetchDraftFlag(
            persistence: persistence,
            draftID: saved.draftID,
            key: "tombstoned"
        ) as? Bool

        #expect(saved.syncState == .dirty)
        #expect(loaded == nil)
        #expect(tombstoned == nil)
    }

    @Test func successfulSendDeletesTheComposeDraft() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-send"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        _ = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "compose:new",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>"
            )
        )

        _ = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>",
                draftID: "compose:new"
            )
        )

        #expect(try await engine.draft(id: "compose:new") == nil)
    }

    @Test func syncedComposeDraftSendsViaRemoteDraftAndTombstonesLocally() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-send-synced"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let saved = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "compose:new",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>"
            )
        )

        let result = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>",
                draftID: "compose:new"
            )
        )

        let sentThreads = try await engine.threads(in: .sent)
        let sentMessages = try await engine.messages(threadID: result.threadID)

        #expect(saved.gmailDraftID == "gmail-draft-1")
        #expect(result.gmailMessageID == "gmail-sent-1")
        #expect(try await engine.draft(id: "compose:new") == nil)
        #expect(sentThreads.map(\.id) == ["thread-sent-1"])
        #expect(sentMessages.compactMap(\.gmailMessageID) == ["gmail-sent-1"])
        #expect(await service.calls == [
            "createDraft:nil",
            "updateDraft:gmail-draft-1:nil",
            "sendDraft:gmail-draft-1",
            "deleteDraft:gmail-draft-1",
            "fetchThread:thread-sent-1",
        ])
    }

    @Test func failedSyncedComposeDraftSendKeepsLocalDraft() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub(sendDraftError: .sendFailed)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-send-failure"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let saved = try await engine.saveDraft(
            DraftSaveRequest(
                draftID: "compose:new",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>"
            )
        )

        await #expect(throws: DraftTestError.sendFailed) {
            try await engine.send(
                OutgoingEmail(
                    to: ["friend@example.com"],
                    subject: "Hello",
                    bodyHTML: "<p>Hi</p>"
                )
            )
        }

        let loaded = try await engine.draft(id: "compose:new")

        #expect(saved.gmailDraftID == "gmail-draft-1")
        #expect(loaded?.gmailDraftID == "gmail-draft-1")
        #expect(loaded?.syncState == .synced)
        #expect(await service.calls == [
            "createDraft:nil",
            "updateDraft:gmail-draft-1:nil",
            "sendDraft:gmail-draft-1",
        ])
    }

    @Test func sendUsesDeterministicDraftIDWhenReplyModesShareRecipients() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = DraftGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeDraftTestTokenStore("native-drafts-send-deterministic-id"),
            oauthClient: draftUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let replyDraft = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: DraftSaveRequest(
                draftID: "thread-1|reply",
                mode: .reply,
                threadID: "thread-1",
                replyToRFCMessageID: "<same@example.com>",
                to: ["friend@example.com", "alex@example.com"],
                cc: [],
                bcc: [],
                subject: "Re: Status",
                bodyHTML: "<p>Reply</p>"
            ),
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: replyDraft.draftID,
            gmailDraftID: "gmail-draft-reply"
        )
        let replyAllDraft = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: DraftSaveRequest(
                draftID: "thread-1|reply_all",
                mode: .replyAll,
                threadID: "thread-1",
                replyToRFCMessageID: "<same@example.com>",
                to: ["friend@example.com", "alex@example.com"],
                cc: [],
                bcc: [],
                subject: "Re: Status",
                bodyHTML: "<p>Reply all</p>"
            ),
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: replyAllDraft.draftID,
            gmailDraftID: "gmail-draft-reply-all"
        )

        _ = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com", "alex@example.com"],
                subject: "Re: Status",
                bodyHTML: "<p>Reply all</p>",
                replyToRFCMessageID: "<same@example.com>",
                threadID: "thread-1",
                draftID: "thread-1|reply_all"
            )
        )

        #expect(try await engine.draft(id: "thread-1|reply_all") == nil)
        #expect(try await engine.draft(id: "thread-1|reply")?.gmailDraftID == "gmail-draft-reply")
        #expect(await service.calls == [
            "updateDraft:gmail-draft-reply-all:thread-1",
            "sendDraft:gmail-draft-reply-all",
            "deleteDraft:gmail-draft-reply-all",
            "fetchThread:thread-sent-1",
        ])
    }
}

private func openedDraftSession(
    engine: any ZenMailEngine,
    accountID: String,
    draftID: String
) async throws -> DraftAutosaveSession {
    let result = await engine.beginDraftAutosave(
        accountID: accountID,
        draftID: draftID,
        slot: .compose
    )
    guard case .opened(let session) = result else {
        Issue.record("Expected an opened autosave session")
        throw DraftTestError.autosaveSessionUnavailable
    }
    return session
}

private func draftAutosaveRequest(
    draftID: String,
    subject: String,
    bodyHTML: String
) -> DraftSaveRequest {
    DraftSaveRequest(
        draftID: draftID,
        mode: .compose,
        threadID: nil,
        replyToRFCMessageID: nil,
        to: ["friend@example.com"],
        cc: [],
        bcc: [],
        subject: subject,
        bodyHTML: bodyHTML
    )
}

private actor NativeDraftManualAutosaveScheduler: DraftAutosaveScheduling {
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

private actor RecoveringDraftLocalWriter {
    private var attempts: [DraftAutosaveSnapshot] = []

    func persist(key _: DraftAutosaveKey, snapshot: DraftAutosaveSnapshot) throws {
        attempts.append(snapshot)
        if attempts.count == 1 {
            throw DraftTestError.localPersistenceFailed
        }
    }

    func snapshots() -> [DraftAutosaveSnapshot] {
        attempts
    }
}

private actor GatedDraftLocalWriter {
    private var attempts: [DraftAutosaveSnapshot] = []
    private var firstRelease: CheckedContinuation<Void, Never>?

    func persist(_ snapshot: DraftAutosaveSnapshot) async {
        attempts.append(snapshot)
        guard attempts.count == 1 else { return }
        await withCheckedContinuation { firstRelease = $0 }
    }

    func snapshots() -> [DraftAutosaveSnapshot] {
        attempts
    }

    func waitForCount(_ expected: Int) async -> Bool {
        for _ in 0 ..< 100_000 {
            if attempts.count >= expected { return true }
            await Task.yield()
        }
        return false
    }

    func releaseFirst() {
        firstRelease?.resume()
        firstRelease = nil
    }
}

private actor DraftAutosaveStatusRecorder {
    private var statuses: [DraftAutosaveStatus] = []

    func record(_ status: DraftAutosaveStatus) {
        statuses.append(status)
    }

    func values() -> [DraftAutosaveStatus] {
        statuses
    }

    func waitForCount(_ expected: Int) async -> Bool {
        for _ in 0 ..< 100_000 {
            if statuses.count >= expected { return true }
            await Task.yield()
        }
        return false
    }
}

private actor DraftMutationCompletionProbe {
    private var completed = false

    func complete() {
        completed = true
    }

    func isComplete() -> Bool {
        completed
    }
}

private func drainNativeDraftTasks(_ count: Int = 30) async {
    for _ in 0 ..< count {
        await Task.yield()
    }
}

private func waitForDraftTestCondition(
    _ condition: () async -> Bool
) async -> Bool {
    for _ in 0 ..< 100_000 {
        if await condition() { return true }
        await Task.yield()
    }
    return false
}

private struct DraftReadOnlyServiceStub: NativeGmailAccountService {
    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": testAccount.email,
            "historyId": "12345",
        ])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "INBOX", "type": "system"],
            ]
        ])
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeDraftThreadPage(threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw DraftTestError.missingRefreshedThread(id)
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }
}

private struct DraftUIAuditHasher: MailOperationAuditHashing {
    func hash(domain: String, value: String) throws -> String {
        "draft-ui-audit-hash"
    }
}

private struct DraftLookupRequest: Equatable, Sendable {
    let rfcMessageID: String
    let pageToken: String?
}

private struct DraftLookupPageFixture: Sendable {
    let ids: [String]
    let nextPageToken: String?
}

private func makeDraftEligibleForPostCreateCleanup(
    persistence: MailPersistenceController,
    request: DraftSaveRequest,
    now: Date
) throws {
    let requestID = UUID()
    _ = try persistence.prepareDraftCreate(
        accountID: testAccount.id,
        request: request,
        requestID: requestID,
        now: now
    )
    _ = try persistence.markDraftCreateUncertain(
        accountID: testAccount.id,
        draftID: request.draftID,
        requestID: requestID,
        now: now
    )
    _ = try persistence.recordDraftCreateNoMatch(
        accountID: testAccount.id,
        draftID: request.draftID,
        now: now,
        graceInterval: 30
    )
    _ = try persistence.recordDraftCreateNoMatch(
        accountID: testAccount.id,
        draftID: request.draftID,
        now: now.addingTimeInterval(30),
        graceInterval: 30
    )
}

private final class DraftTestDateClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    func now() -> Date {
        lock.withLock { date }
    }

    func advance(by interval: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(interval) }
    }
}

private actor ReconciliationDraftService: NativeGmailDraftService {
    private let pages: [String: DraftLookupPageFixture]
    private let exactDraftIDs: Set<String>
    private let createGate: DraftServiceGate?
    private let updateGate: DraftServiceGate?
    private let firstListGate: DraftServiceGate?
    private let includeAcceptedCreateInLookup: Bool
    private let failingListPageKey: String?
    private let failingDeleteDraftID: String?
    private let failingFetchDraftID: String?
    private var createFailuresRemaining: Int
    private var acceptedMessageID: String?
    private var currentLookupMessageID: String?
    private var recordedListRequests: [DraftLookupRequest] = []
    private var recordedFetchDraftIDs: [String] = []
    private var recordedDeletedDraftIDs: [String] = []
    private var recordedUpdateDraftIDs: [String] = []
    private var recordedUpdatedRaw: [String] = []
    private var creates = 0
    private var didEnterFirstListGate = false

    init(
        pages: [String: (ids: [String], nextPageToken: String?)] = [:],
        exactDraftIDs: Set<String> = [],
        createGate: DraftServiceGate? = nil,
        updateGate: DraftServiceGate? = nil,
        firstListGate: DraftServiceGate? = nil,
        includeAcceptedCreateInLookup: Bool = false,
        failingListPageKey: String? = nil,
        failingDeleteDraftID: String? = nil,
        failingFetchDraftID: String? = nil,
        createFailuresRemaining: Int = 0
    ) {
        self.pages = pages.mapValues {
            DraftLookupPageFixture(ids: $0.ids, nextPageToken: $0.nextPageToken)
        }
        self.exactDraftIDs = exactDraftIDs
        self.createGate = createGate
        self.updateGate = updateGate
        self.firstListGate = firstListGate
        self.includeAcceptedCreateInLookup = includeAcceptedCreateInLookup
        self.failingListPageKey = failingListPageKey
        self.failingDeleteDraftID = failingDeleteDraftID
        self.failingFetchDraftID = failingFetchDraftID
        self.createFailuresRemaining = createFailuresRemaining
    }

    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": testAccount.email,
            "historyId": "12345",
        ])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "INBOX", "type": "system"],
                ["id": "SENT", "name": "SENT", "type": "system"],
            ]
        ])
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeDraftThreadPage(threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw DraftTestError.missingRefreshedThread(id)
    }

    func listRawHistoryPage(
        startHistoryID: UInt64,
        pageToken: String?,
        historyTypes: [String]
    ) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }

    func listRawDraftPage(
        rfcMessageID: String,
        pageToken: String?
    ) async throws -> GmailRawDraftPage {
        recordedListRequests.append(DraftLookupRequest(
            rfcMessageID: rfcMessageID,
            pageToken: pageToken
        ))
        if let firstListGate, !didEnterFirstListGate {
            didEnterFirstListGate = true
            await firstListGate.enterAndWait()
        }
        if failingListPageKey == (pageToken ?? "<first>") {
            throw DraftTestError.syncFailed
        }
        currentLookupMessageID = rfcMessageID
        if includeAcceptedCreateInLookup,
           acceptedMessageID == rfcMessageID,
           pageToken == nil {
            return try decodeDraftPage(ids: ["gmail-accepted"], nextPageToken: nil)
        }
        let fixture = pages[pageToken ?? "<first>"]
            ?? DraftLookupPageFixture(ids: [], nextPageToken: nil)
        return try decodeDraftPage(ids: fixture.ids, nextPageToken: fixture.nextPageToken)
    }

    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope {
        recordedFetchDraftIDs.append(id)
        if id == failingFetchDraftID {
            throw DraftTestError.syncFailed
        }
        let isExact = exactDraftIDs.contains(id)
            || (includeAcceptedCreateInLookup && id == "gmail-accepted")
        return try decodeDraftEnvelope(
            id: id,
            rfcMessageID: isExact ? currentLookupMessageID : "<different@example.test>"
        )
    }

    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        creates += 1
        acceptedMessageID = messageID(in: decodeDraftMIME(raw))
        if let createGate { await createGate.enterAndWait() }
        if createFailuresRemaining > 0 {
            createFailuresRemaining -= 1
            throw GmailServiceError.transportFailed("redacted")
        }
        let id = includeAcceptedCreateInLookup ? "gmail-accepted" : "gmail-created"
        return try decodeDraftEnvelope(id: id, threadID: threadID)
    }

    func updateDraft(
        id: String,
        raw: String,
        threadID: String?
    ) async throws -> GmailDraftEnvelope {
        recordedUpdateDraftIDs.append(id)
        recordedUpdatedRaw.append(raw)
        if let updateGate { await updateGate.enterAndWait() }
        return try decodeDraftEnvelope(id: id, threadID: threadID)
    }

    func deleteDraft(id: String) async throws {
        recordedDeletedDraftIDs.append(id)
        if id == failingDeleteDraftID {
            throw DraftTestError.syncFailed
        }
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        throw DraftTestError.sendFailed
    }

    func sendDraft(id: String) async throws -> GmailSentMessage {
        throw DraftTestError.sendFailed
    }

    func createCallCount() -> Int { creates }
    func listRequests() -> [DraftLookupRequest] { recordedListRequests }
    func fetchDraftIDs() -> [String] { recordedFetchDraftIDs }
    func deletedDraftIDs() -> [String] { recordedDeletedDraftIDs }
    func updateDraftIDs() -> [String] { recordedUpdateDraftIDs }
    func lastUpdatedMIME() -> String? { recordedUpdatedRaw.last.map(decodeDraftMIME) }
}

private actor DraftGmailServiceStub: NativeGmailDraftService {
    private(set) var calls: [String] = []

    let createError: DraftTestError?
    let createServiceError: GmailServiceError?
    let updateError: GmailServiceError?
    let cancelUpdate: Bool
    let deleteError: GmailServiceError?
    let sendDraftError: DraftTestError?
    let gate: DraftServiceGate?
    let deleteGate: DraftServiceGate?
    let responseThreadID: String?

    init(
        createError: DraftTestError? = nil,
        createServiceError: GmailServiceError? = nil,
        updateError: GmailServiceError? = nil,
        cancelUpdate: Bool = false,
        deleteError: GmailServiceError? = nil,
        sendDraftError: DraftTestError? = nil,
        gate: DraftServiceGate? = nil,
        deleteGate: DraftServiceGate? = nil,
        responseThreadID: String? = nil
    ) {
        self.createError = createError
        self.createServiceError = createServiceError
        self.updateError = updateError
        self.cancelUpdate = cancelUpdate
        self.deleteError = deleteError
        self.sendDraftError = sendDraftError
        self.gate = gate
        self.deleteGate = deleteGate
        self.responseThreadID = responseThreadID
    }

    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": testAccount.email,
            "historyId": "12345",
        ])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "INBOX", "type": "system"],
                ["id": "SENT", "name": "SENT", "type": "system"],
            ]
        ])
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeDraftThreadPage(threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        calls.append("fetchThread:\(id)")
        throw DraftTestError.missingRefreshedThread(id)
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }

    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        calls.append("createDraft:\(threadID ?? "nil")")
        if let gate { await gate.enterAndWait() }
        if let createError {
            throw createError
        }
        if let createServiceError {
            throw createServiceError
        }
        return try decodeDraftEnvelope(id: "gmail-draft-1", threadID: responseThreadID ?? threadID)
    }

    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        calls.append("updateDraft:\(id):\(threadID ?? "nil")")
        if let gate { await gate.enterAndWait() }
        if let updateError {
            throw updateError
        }
        if cancelUpdate {
            throw CancellationError()
        }
        return try decodeDraftEnvelope(id: id, threadID: responseThreadID ?? threadID)
    }

    func deleteDraft(id: String) async throws {
        calls.append("deleteDraft:\(id)")
        if let deleteGate { await deleteGate.enterAndWait() }
        else if let gate { await gate.enterAndWait() }
        if let deleteError {
            throw deleteError
        }
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        calls.append("sendRaw:\(threadID ?? "nil")")
        return try decodeDraftSentMessage(id: "gmail-sent-1", threadID: threadID ?? "thread-sent-1")
    }

    func sendDraft(id: String) async throws -> GmailSentMessage {
        calls.append("sendDraft:\(id)")
        if let sendDraftError {
            throw sendDraftError
        }
        return try decodeDraftSentMessage(id: "gmail-sent-1", threadID: "thread-sent-1")
    }
}

private actor GmailCreatedDraftService: NativeGmailDraftService {
    private let envelope: GmailDraftEnvelope

    init() throws {
        let body = Data("<p>Continue this body</p>".utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        envelope = try JSONDecoder().decode(
            GmailDraftEnvelope.self,
            from: Data(#"""
            {
              "id": "external-draft-id",
              "message": {
                "id": "external-draft-message",
                "threadId": "external-draft-thread",
                "labelIds": ["DRAFT"],
                "internalDate": "1718107200000",
                "payload": {
                  "mimeType": "multipart/mixed",
                  "headers": [
                    { "name": "From", "value": "person@example.com" },
                    { "name": "To", "value": "Friend <friend@example.com>" },
                    { "name": "Cc", "value": "copy@example.com" },
                    { "name": "Subject", "value": "Saved in Gmail" },
                    { "name": "Date", "value": "Tue, 11 Jun 2024 10:00:00 +0000" }
                  ],
                  "parts": [
                    {
                      "mimeType": "text/html",
                      "body": { "data": "\#(body)" }
                    },
                    {
                      "mimeType": "text/plain",
                      "filename": "notes.txt",
                      "headers": [
                        { "name": "Content-Disposition", "value": "attachment; filename=notes.txt" }
                      ],
                      "body": { "attachmentId": "external-attachment", "size": 16 }
                    }
                  ]
                }
              }
            }
            """#.utf8)
        )
    }

    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: ["emailAddress": testAccount.email, "historyId": "101"])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse()
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeDraftThreadPage(threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw DraftTestError.missingRefreshedThread(id)
    }

    func listRawHistoryPage(
        startHistoryID: UInt64,
        pageToken: String?,
        historyTypes: [String]
    ) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }

    func listRawDraftPage(pageToken: String?) async throws -> GmailRawDraftPage {
        let draft: [String: Any]
        var object: [String: Any]
        if pageToken == nil {
            draft = [
                "id": "other-draft",
                "message": ["id": "other-message", "threadId": "other-thread"],
            ]
            object = ["drafts": [draft], "nextPageToken": "second-page"]
        } else {
            guard pageToken == "second-page" else {
                throw ZenMailExplicitOperationError.resourceNotFound
            }
            draft = [
                "id": envelope.id,
                "message": [
                    "id": "external-draft-message",
                    "threadId": "external-draft-thread",
                ],
            ]
            object = ["drafts": [draft]]
        }
        let summary = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(GmailRawDraftPage.self, from: summary)
    }

    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope {
        guard id == envelope.id else { throw ZenMailExplicitOperationError.resourceNotFound }
        return envelope
    }

    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        guard messageID == "external-draft-message",
              attachmentID == "external-attachment" else {
            throw AttachmentUnavailable()
        }
        return Data("attachment bytes".utf8)
    }

    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope { envelope }
    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope { envelope }
    func deleteDraft(id: String) async throws {}
    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        try decodeDraftSentMessage(id: "sent", threadID: threadID ?? "sent-thread")
    }
    func sendDraft(id: String) async throws -> GmailSentMessage {
        try decodeDraftSentMessage(id: "sent", threadID: "external-draft-thread")
    }
}

private final class GatedDraftServiceFactory: @unchecked Sendable {
    private let service: any NativeGmailAccountService
    private let lock = NSLock()
    private let releaseGate = DispatchSemaphore(value: 0)
    private var entered = false

    init(service: any NativeGmailAccountService) {
        self.service = service
    }

    func makeService(for _: Account) -> any NativeGmailAccountService {
        lock.withLock { entered = true }
        releaseGate.wait()
        return service
    }

    func waitUntilEntered() async {
        while !lock.withLock({ entered }) {
            await Task.yield()
        }
    }

    func release() {
        releaseGate.signal()
    }
}

private actor DraftServiceGate {
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters.removeAll()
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

private enum DraftTestError: Error, Equatable {
    case syncFailed
    case sendFailed
    case missingRefreshedThread(String)
    case autosaveSessionUnavailable
    case localPersistenceFailed
}

private func decodeDraftThreadPage(threadIDs: [String]) throws -> GmailRawThreadPage {
    let data = try JSONSerialization.data(withJSONObject: [
        "threads": threadIDs.map { ["id": $0] }
    ])
    return try JSONDecoder().decode(GmailRawThreadPage.self, from: data)
}

private func decodeDraftEnvelope(id: String, threadID: String?) throws -> GmailDraftEnvelope {
    var message: [String: Any] = [
        "id": "gmail-message-\(id)",
        "labelIds": ["DRAFT"],
    ]
    if let threadID {
        message["threadId"] = threadID
    }
    let data = try JSONSerialization.data(withJSONObject: [
        "id": id,
        "message": message,
    ])
    return try JSONDecoder().decode(GmailDraftEnvelope.self, from: data)
}

private func decodeDraftEnvelope(
    id: String,
    rfcMessageID: String?
) throws -> GmailDraftEnvelope {
    var payload: [String: Any] = [:]
    if let rfcMessageID {
        payload["headers"] = [["name": "Message-ID", "value": rfcMessageID]]
    }
    let data = try JSONSerialization.data(withJSONObject: [
        "id": id,
        "message": [
            "id": "gmail-message-\(id)",
            "labelIds": ["DRAFT"],
            "payload": payload,
        ],
    ])
    return try JSONDecoder().decode(GmailDraftEnvelope.self, from: data)
}

private func decodeDraftPage(ids: [String], nextPageToken: String?) throws -> GmailRawDraftPage {
    var object: [String: Any] = ["drafts": ids.map { ["id": $0] }]
    if let nextPageToken {
        object["nextPageToken"] = nextPageToken
    }
    return try JSONDecoder().decode(
        GmailRawDraftPage.self,
        from: JSONSerialization.data(withJSONObject: object)
    )
}

private func decodeDraftMIME(_ raw: String) -> String {
    var base64 = raw.replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.utf8.count % 4
    if remainder != 0 {
        base64.append(String(repeating: "=", count: 4 - remainder))
    }
    guard let data = Data(base64Encoded: base64) else { return "" }
    return String(decoding: data, as: UTF8.self)
}

private func messageID(in mime: String) -> String? {
    mime.split(whereSeparator: \.isNewline).compactMap { line -> String? in
        let value = String(line)
        guard value.lowercased().hasPrefix("message-id:") else { return nil }
        return value.dropFirst("message-id:".count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }.first
}

private func decodeDraftSentMessage(id: String, threadID: String) throws -> GmailSentMessage {
    let data = try JSONSerialization.data(withJSONObject: [
        "id": id,
        "threadId": threadID,
        "labelIds": ["SENT"],
    ])
    return try JSONDecoder().decode(GmailSentMessage.self, from: data)
}

private func makeDraftTestTokenStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-native-draft-access-\(tag)-\(run)",
        refreshService: "zenmail-native-draft-refresh-\(tag)-\(run)"
    )
}

private func draftUnusedOAuthClient() -> NativeOAuthClient {
    NativeOAuthClient(
        tokenStore: makeDraftTestTokenStore("unused-oauth"),
        configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
    ) { tokenRequest in
        Issue.record("token exchange should not run in native draft tests: \(tokenRequest)")
        throw CancellationError()
    }
}

private func fetchDraftFlag(
    persistence: MailPersistenceController,
    draftID: String,
    key: String
) throws -> Any? {
    let context = persistence.container.viewContext
    return try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
        request.predicate = NSPredicate(format: "draftID == %@", draftID)
        request.fetchLimit = 1
        return try context.fetch(request).first?.value(forKey: key)
    }
}

private func fetchDraftCount(
    persistence: MailPersistenceController,
    draftID: String
) throws -> Int {
    let context = persistence.container.viewContext
    return try context.performAndWait {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
        request.predicate = NSPredicate(format: "draftID == %@ AND tombstoned == NO", draftID)
        return try context.count(for: request)
    }
}
