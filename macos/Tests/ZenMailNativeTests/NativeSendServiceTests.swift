// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Send Service Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeSendServiceTests {
    @Test func replyReferencesFollowTheExplicitParentRatherThanTheLatestMessage() {
        let selected = MailMessage(
            id: "local-selected",
            threadID: "thread-1",
            senderName: "First",
            senderEmail: "first@example.com",
            subject: "Status",
            timestamp: 1,
            bodyHTML: "<p>First</p>",
            bodyText: "First",
            rfcMessageID: "<selected@example.com>",
            inReplyTo: "<root@example.com>",
            references: ["<root@example.com>"],
            gmailMessageID: "gmail-selected"
        )
        let latest = MailMessage(
            id: "local-latest",
            threadID: "thread-1",
            senderName: "Latest",
            senderEmail: "latest@example.com",
            subject: "Status",
            timestamp: 2,
            bodyHTML: "<p>Latest</p>",
            bodyText: "Latest",
            rfcMessageID: "<latest@example.com>",
            references: ["<unrelated-root@example.com>"],
            gmailMessageID: "gmail-latest"
        )

        #expect(NativeSendService.referenceAncestors(
            for: "<selected@example.com>",
            in: [selected, latest]
        ) == ["<root@example.com>"])
        #expect(NativeSendService.referenceAncestors(
            for: "gmail-selected",
            in: [selected, latest]
        ) == ["<root@example.com>"])
        #expect(NativeSendService.referenceAncestors(
            for: nil,
            in: [selected, latest]
        ) == ["<unrelated-root@example.com>"])
    }

    @Test func productionActionQueueDispatchesScheduledSendThroughNativeSendService() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(
            sentID: "gmail-scheduled",
            threadID: "thread-scheduled",
            refreshedThreads: [
                "thread-scheduled": makeFreshSentThread(
                    threadID: "thread-scheduled",
                    sentMessageID: "gmail-scheduled",
                    senderEmail: testAccount.email
                )
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("scheduled-send"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let receipt = try await engine.scheduleSend(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Scheduled",
                bodyHTML: "<p>Sent once</p>"
            ),
            executeAfter: .distantPast,
            accountID: testAccount.id,
            requestID: UUID()
        )

        #expect(!receipt.actionID.isEmpty)
        #expect(await service.calls.filter { $0.hasPrefix("sendRaw:") } == ["sendRaw:nil"])
    }

    @Test func sentReplyAppearsImmediatelyInExistingThread() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(
            makeSendSnapshot(
                threadID: "thread-1",
                messageID: "msg-old",
                labels: ["INBOX"],
                rfcMessageID: "<old@example.com>"
            )
        )
        let service = RecordingSendGmailService(
            sentID: "gmail-sent-1",
            threadID: "thread-1",
            refreshedThreads: [
                "thread-1": makeReplyThread(
                    threadID: "thread-1",
                    originalMessageID: "msg-old",
                    sentMessageID: "gmail-sent-1",
                    senderEmail: testAccount.email
                )
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("reply-immediate"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let recorder = EventRecorder()
        engine.observeEvents { event in
            recorder.record(event)
        }

        let result = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Re: Status",
                bodyHTML: "<p>Done</p>",
                replyToRFCMessageID: "<old@example.com>",
                threadID: "thread-1"
            )
        )

        let messages = try await engine.messages(threadID: "thread-1")

        #expect(result.gmailMessageID == "gmail-sent-1")
        #expect(messages.compactMap(\.gmailMessageID) == ["msg-old", "gmail-sent-1"])
        #expect(messages.last?.senderEmail == testAccount.email)
        #expect(recorder.events.contains(EngineEvent(
            kind: .emailUpdated,
            accountID: testAccount.id,
            threadID: "thread-1",
            newCount: nil
        )))
    }

    @Test func failedSendLeavesNoLocalSentMessage() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(
            sentID: "unused",
            threadID: "thread-unused",
            sendError: NativeSendTestError.sendFailed
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("send-failure"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        await #expect(throws: NativeSendTestError.sendFailed) {
            try await engine.send(
                OutgoingEmail(
                    to: ["friend@example.com"],
                    subject: "Hello",
                    bodyHTML: "<p>Hi</p>"
                )
            )
        }

        #expect(try await engine.threads(in: .sent).isEmpty)
        #expect(await service.calls == ["sendRaw:nil"])
    }

    @Test func freshSendCreatesSentThread() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(
            sentID: "gmail-sent-2",
            threadID: "thread-sent-1",
            refreshedThreads: [
                "thread-sent-1": makeFreshSentThread(
                    threadID: "thread-sent-1",
                    sentMessageID: "gmail-sent-2",
                    senderEmail: testAccount.email
                )
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("fresh-send"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let result = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>"
            )
        )

        let sentThreads = try await engine.threads(in: .sent)
        let messages = try await engine.messages(threadID: "thread-sent-1")

        #expect(result.threadID == "thread-sent-1")
        #expect(sentThreads.map(\.id) == ["thread-sent-1"])
        #expect(messages.compactMap(\.gmailMessageID) == ["gmail-sent-2"])
    }

    @Test func targetedRefreshDedupesLocalSentRow() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertSyncedThread(
            makeSendSnapshot(
                threadID: "thread-1",
                messageID: "msg-old",
                labels: ["INBOX"],
                rfcMessageID: "<old@example.com>"
            )
        )
        let service = RecordingSendGmailService(
            sentID: "gmail-sent-1",
            threadID: "thread-1",
            refreshedThreads: [
                "thread-1": makeReplyThread(
                    threadID: "thread-1",
                    originalMessageID: "msg-old",
                    sentMessageID: "gmail-sent-1",
                    senderEmail: testAccount.email
                )
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("dedupe"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        _ = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Re: Status",
                bodyHTML: "<p>Done</p>",
                replyToRFCMessageID: "<old@example.com>",
                threadID: "thread-1"
            )
        )

        let messages = try await engine.messages(threadID: "thread-1")

        #expect(messages.count == 2)
        #expect(messages.compactMap(\.gmailMessageID) == ["msg-old", "gmail-sent-1"])
        #expect(await service.calls == ["sendRaw:thread-1", "fetchThread:thread-1"])
    }

    @Test func targetedRefreshFailureStillReturnsLocalSentInsertAndEmitsSyncError() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(
            sentID: "gmail-sent-3",
            threadID: "thread-sent-3"
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("refresh-failure"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let recorder = EventRecorder()
        engine.observeEvents { event in
            recorder.record(event)
        }

        let result = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                cc: ["manager@example.com"],
                bcc: ["audit@example.com"],
                subject: "Hello",
                bodyHTML: "<p>Hi</p>"
            )
        )

        let sentThreads = try await engine.threads(in: .sent)
        let messages = try await engine.messages(threadID: result.threadID)

        #expect(result.threadID == "thread-sent-3")
        #expect(sentThreads.map(\.id) == ["thread-sent-3"])
        #expect(messages.compactMap(\.gmailMessageID) == ["gmail-sent-3"])
        #expect(messages.first?.recipients.map(\.kind) == ["to", "cc", "bcc"])
        #expect(messages.first?.recipients.map(\.email) == [
            "friend@example.com",
            "manager@example.com",
            "audit@example.com",
        ])
        #expect(recorder.events.contains(EngineEvent(
            kind: .emailUpdated,
            accountID: testAccount.id,
            threadID: "thread-sent-3",
            newCount: nil
        )))
        #expect(recorder.events.contains(EngineEvent(
            kind: .syncError,
            accountID: testAccount.id,
            threadID: "thread-sent-3",
            newCount: nil
        )))
        #expect(await service.calls == ["sendRaw:nil", "fetchThread:thread-sent-3"])
    }

    @Test func sendPushesCurrentContentToSyncedDraftBeforeSendingIt() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: DraftSaveRequest(
                draftID: "draft-1",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Hello",
                bodyHTML: "<p>OLD</p>"
            ),
            syncState: .dirty
        )
        let lifecycle = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: "draft-1",
            gmailDraftID: "d1"
        )

        let service = RecordingDraftGmailService(
            sentID: "gmail-sent-1",
            threadID: "thread-draft-1",
            refreshedThreads: [
                "thread-draft-1": makeFreshSentThread(
                    threadID: "thread-draft-1",
                    sentMessageID: "gmail-sent-1",
                    senderEmail: testAccount.email
                )
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("draft-update-before-send"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let result = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Hello",
                bodyHTML: "<p>NEW</p>",
                draftID: "draft-1"
            )
        )

        #expect(result.gmailMessageID == "gmail-sent-1")
        let calls = await service.calls
        #expect(calls == ["updateDraft:d1", "sendDraft:d1", "fetchThread:thread-draft-1"])
        let updatedRaw = await service.updateDraftRaw
        #expect(updatedRaw.map(decodeRawMIMEText)?.contains("NEW") == true)
        #expect(updatedRaw.map(decodeRawMIMEText)?.contains("OLD") == false)
        let expectedMessageID = DraftLifecycleMessageID.make(
            accountID: testAccount.id,
            draftID: lifecycle.draftID,
            createdAt: lifecycle.createdAt
        )
        #expect(updatedRaw.map(decodeRawMIMEText)?.contains("Message-ID: \(expectedMessageID)") == true)
    }

    @Test func definiteSendRejectionReleasesTheEditorSessionButAmbiguousDispatchDoesNot() async throws {
        for failure in [SendIntentFailure.invalidRequest, .transport] {
            let persistence = try MailPersistenceController(inMemory: true)
            try persistence.upsertAccount(testAccount, makeActive: true)
            let service = RecordingSendGmailService(
                sentID: "unused",
                threadID: "unused",
                sendFailure: failure
            )
            let engine = NativeZenMailEngine(
                persistence: persistence,
                tokenStore: makeSendTestTokenStore("send-fence-\(failure)"),
                oauthClient: nativeSendUnusedOAuthClient(),
                gmailServiceFactory: { _ in service },
                draftAutosaveLocalDelayMilliseconds: 60_000,
                draftAutosaveRemoteDelayMilliseconds: 60_000
            )
            guard case .opened(let session) = await engine.beginDraftAutosave(
                accountID: testAccount.id,
                draftID: "send-fence",
                slot: .compose
            ) else {
                Issue.record("Expected an autosave session")
                return
            }
            let first = DraftAutosaveSnapshot(
                request: DraftSaveRequest(
                    draftID: "send-fence", mode: .compose, threadID: nil,
                    replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
                    subject: "First", bodyHTML: "<p>First</p>"
                ),
                revision: 1
            )
            #expect(await engine.stageDraftAutosave(first, in: session))

            await #expect(throws: (any Error).self) {
                try await engine.send(OutgoingEmail(
                    to: ["friend@example.com"],
                    subject: "Click time",
                    bodyHTML: "<p>Click time</p>",
                    draftID: "send-fence"
                ))
            }

            let next = DraftAutosaveSnapshot(
                request: DraftSaveRequest(
                    draftID: "send-fence", mode: .compose, threadID: nil,
                    replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
                    subject: "After failure", bodyHTML: "<p>After failure</p>"
                ),
                revision: 2
            )
            #expect(
                await engine.stageDraftAutosave(next, in: session)
                    == !failure.shouldRetainIntent
            )
            #expect(
                try persistence.draftForRecovery(
                    accountID: testAccount.id,
                    draftID: "send-fence"
                )?.bodyHTML == "<p>Click time</p>"
            )
        }
    }

    @Test func sendFallsBackToRawMessageWhenDraftUpdateFails() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: DraftSaveRequest(
                draftID: "draft-2",
                mode: .compose,
                threadID: nil,
                replyToRFCMessageID: nil,
                to: ["friend@example.com"],
                cc: [],
                bcc: [],
                subject: "Hello",
                bodyHTML: "<p>OLD</p>"
            ),
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(accountID: testAccount.id, draftID: "draft-2", gmailDraftID: "d2")

        let service = RecordingDraftGmailService(
            sentID: "gmail-sent-2",
            threadID: "thread-draft-2",
            refreshedThreads: [
                "thread-draft-2": makeFreshSentThread(
                    threadID: "thread-draft-2",
                    sentMessageID: "gmail-sent-2",
                    senderEmail: testAccount.email
                )
            ],
            updateDraftError: .updateDraftFailed
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("draft-update-failure"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let result = try await engine.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Hello",
                bodyHTML: "<p>NEW</p>",
                draftID: "draft-2"
            )
        )

        #expect(result.gmailMessageID == "gmail-sent-2")
        let calls = await service.calls
        #expect(calls == ["updateDraft:d2", "sendRaw:nil", "fetchThread:thread-draft-2"])
        #expect(!calls.contains("sendDraft:d2"))
        let rawSent = await service.sendRawMessageRaw
        #expect(rawSent.map(decodeRawMIMEText)?.contains("NEW") == true)
    }

    @Test func confirmedRemoteSendReturnsSuccessAndRetriesMetadataOnlyLocalReconciliation() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let other = Account(id: "other", email: "other@example.com", displayName: nil, avatarColor: "#000")
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertAccount(other, makeActive: false)
        let service = RecordingSendGmailService(
            sentID: "gmail-confirmed",
            threadID: "thread-confirmed",
            refreshedThreads: [
                "thread-confirmed": makeFreshSentThread(
                    threadID: "thread-confirmed",
                    sentMessageID: "gmail-confirmed",
                    senderEmail: testAccount.email
                )
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            localSentInsert: { _, _, _, _ in throw NativeSendTestError.localInsertFailed }
        )

        let result = try await sender.send(
            OutgoingEmail(
                to: ["private@example.com"],
                subject: "Private subject",
                bodyHTML: "<p>Private body</p>",
                draftID: "confirmed-draft"
            ),
            account: testAccount
        )

        #expect(result.gmailMessageID == "gmail-confirmed")
        #expect(await service.calls == ["sendRaw:nil"])
        let obligations = try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        )
        let reservations = try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        )
        #expect(obligations.count == 1)
        #expect(try persistence.metaValues(
            accountID: other.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        let obligation = try #require(obligations.first)
        let json = try #require(try JSONSerialization.jsonObject(
            with: Data(obligation.value.utf8)
        ) as? [String: String])
        #expect(Set(json.keys) == ["draftID", "gmailMessageID", "rfcMessageID", "status", "threadID"])
        #expect(json["draftID"] == "confirmed-draft")
        #expect(!obligations[0].value.contains("Private"))
        #expect(reservations.count == 1)
        #expect(reservations.first?.value == obligation.key)
        #expect(!reservations[0].value.contains("Private"))

        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(await service.calls == ["sendRaw:nil", "fetchThread:thread-confirmed"])
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.messageProjection(
            accountID: testAccount.id,
            threadID: "thread-confirmed"
        ).map(\.gmailMessageID) == ["gmail-confirmed"])
    }

    @Test func dispatchingIntentIsDurableBeforeSendHTTPBegins() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let gate = SendHTTPGate()
        let service = RecordingSendGmailService(
            sentID: "gmail-gated",
            threadID: "thread-gated",
            sendGate: gate
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("dispatch-visible"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        let sending = Task {
            try await engine.send(OutgoingEmail(
                to: ["private@example.com"],
                subject: "Private subject",
                bodyHTML: "<p>Private body</p>",
                draftID: "gated-draft"
            ))
        }
        await gate.waitUntilEntered()
        let obligations = try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        )
        let reservations = try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        )
        let callsAtHTTPEntry = await service.calls
        await gate.release()
        _ = try await sending.value

        let obligation = try #require(obligations.first)
        let marker = try #require(try JSONSerialization.jsonObject(
            with: Data(obligation.value.utf8)
        ) as? [String: String])
        #expect(obligations.count == 1)
        #expect(Set(marker.keys) == ["draftID", "rfcMessageID", "status"])
        #expect(marker["status"] == "dispatching")
        #expect(marker["draftID"] == "gated-draft")
        #expect(obligation.key == NativeSendService.reconciliationMetaKeyPrefix + (marker["rfcMessageID"] ?? ""))
        #expect(!obligation.value.contains("Private"))
        #expect(reservations.count == 1)
        #expect(reservations.first?.value == obligation.key)
        #expect(!reservations[0].key.contains("private@example.com"))
        #expect(!reservations[0].value.contains("Private"))
        #expect(callsAtHTTPEntry == ["sendRaw:nil"])
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func concurrentSameDraftSendDispatchesExactlyOnce() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let httpGate = SendHTTPGate()
        let service = RecordingSendGmailService(
            sentID: "gmail-race-winner",
            threadID: "thread-race-winner",
            sendGate: httpGate
        )
        // Bring both callers to the reservation boundary together. The old
        // read-before-write implementation dispatched twice under this
        // schedule; the atomic persistence operation admits one caller.
        let reservationBarrier = ConcurrentDispatchReservationBarrier(
            persistence: persistence,
            participants: 2
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            reserveDispatch: { accountID, draftID, key, value in
                try reservationBarrier.reserve(
                    accountID: accountID,
                    draftID: draftID,
                    key: key,
                    value: value
                )
            }
        )
        let email = OutgoingEmail(
            to: ["friend@example.com"],
            subject: "One logical send",
            bodyHTML: "<p>One logical body</p>",
            draftID: "same-draft"
        )

        let first = Task {
            await sendRaceOutcome { try await sender.send(email, account: testAccount) }
        }
        let second = Task {
            await sendRaceOutcome { try await sender.send(email, account: testAccount) }
        }
        await httpGate.waitUntilEntered()
        await httpGate.release()
        let outcomes = await [first.value, second.value]

        #expect(outcomes.filter { $0 == .sent }.count == 1)
        #expect(outcomes.filter { $0 == .reconciliationRequired }.count == 1)
        #expect(await service.calls.filter { $0.hasPrefix("sendRaw:") }.count == 1)
    }

    @Test func persistedDraftReservationBlocksAfterRestartButSameDraftIDInOtherAccountSends() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-send-reservation-restart-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "mail.sqlite")
        let otherAccount = Account(
            id: "other-send-account",
            email: "other@example.test",
            displayName: nil,
            avatarColor: "#505058"
        )
        let draftID = "account-scoped-draft"
        let rfcMessageID = "<persisted-reservation@example.test>"
        try autoreleasepool {
            let persistence = try MailPersistenceController(storeURL: storeURL)
            try persistence.upsertAccount(testAccount, makeActive: true)
            try persistence.upsertAccount(otherAccount, makeActive: false)
            try persistence.reserveSendDispatch(
                accountID: testAccount.id,
                draftID: draftID,
                intentKey: NativeSendService.reconciliationMetaKeyPrefix + rfcMessageID,
                intentValue: String(decoding: try JSONSerialization.data(
                    withJSONObject: [
                        "draftID": draftID,
                        "rfcMessageID": rfcMessageID,
                        "status": "dispatching",
                    ],
                    options: [.sortedKeys]
                ), as: UTF8.self)
            )
        }

        let reopened = try MailPersistenceController(storeURL: storeURL)
        let service = RecordingSendGmailService(
            sentID: "other-account-sent",
            threadID: "other-account-thread"
        )
        let engine = NativeZenMailEngine(
            persistence: reopened,
            tokenStore: makeSendTestTokenStore("persisted-reservation"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let email = OutgoingEmail(
            to: ["friend@example.test"],
            subject: "Account scoped",
            bodyHTML: "<p>Account scoped</p>",
            draftID: draftID
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.send(email, accountID: testAccount.id)
        }
        let sent = try await engine.send(email, accountID: otherAccount.id)

        #expect(sent.gmailMessageID == "other-account-sent")
        #expect(await service.calls.filter { $0.hasPrefix("sendRaw:") }.count == 1)
        #expect(try reopened.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).count == 1)
        #expect(try reopened.metaValues(
            accountID: otherAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func initialDispatchMarkerWriteFailureStopsBeforeGmailAndPreservesDraftStaging() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-send-marker-failure-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "marker-failure" })
        let attachment = try staging.stage(
            Data("payload".utf8), filename: "file.txt", mimeType: "text/plain",
            accountID: testAccount.id, draftID: "draft-marker-failure"
        )
        let request = DraftSaveRequest(
            draftID: "draft-marker-failure", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
            subject: "Private subject", bodyHTML: "<p>Private body</p>", attachments: [attachment]
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        let service = RecordingSendGmailService(
            sentID: "gmail-marker-failure",
            threadID: "thread-marker-failure"
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentStagingStore: staging,
            reserveDispatch: { _, _, _, _ in throw NativeSendTestError.markerWriteFailed }
        )

        await #expect(throws: NativeSendTestError.markerWriteFailed) {
            try await sender.send(
                OutgoingEmail(
                    to: request.to,
                    subject: request.subject,
                    bodyHTML: request.bodyHTML,
                    draftID: request.draftID,
                    attachments: request.attachments
                ),
                account: testAccount
            )
        }

        #expect(await service.calls.isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID) != nil)
        #expect(try staging.data(for: attachment, accountID: testAccount.id, draftID: request.draftID) == Data("payload".utf8))
    }

    @Test func confirmedMarkerUpdateFailureSearchesRFCMessageIDAndNeverResends() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-dispatch-search-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "dispatch-search" })
        let attachment = try staging.stage(
            Data("payload".utf8), filename: "file.txt", mimeType: "text/plain",
            accountID: testAccount.id, draftID: "dispatch-search"
        )
        let request = DraftSaveRequest(
            draftID: "dispatch-search", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
            subject: "Private", bodyHTML: "<p>Private</p>", attachments: [attachment]
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        let service = RecordingSendGmailService(
            sentID: "gmail-dispatch-search",
            threadID: "thread-dispatch-search"
        )
        let writer = MarkerWriteController(persistence: persistence, failingCalls: [1])
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentStagingStore: staging,
            reconciliationMarkerWrite: { accountID, key, value in
                try writer.write(accountID: accountID, key: key, value: value)
            }
        )

        let result = try await sender.send(
            OutgoingEmail(
                to: request.to,
                subject: request.subject,
                bodyHTML: request.bodyHTML,
                draftID: request.draftID,
                attachments: request.attachments
            ),
            account: testAccount
        )
        let obligation = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let dispatching = try #require(try JSONSerialization.jsonObject(
            with: Data(obligation.value.utf8)
        ) as? [String: String])
        let rfcMessageID = try #require(dispatching["rfcMessageID"])
        await service.configureSearchThreads([
            "thread-dispatch-search": makeSearchCandidateThread(
                threadID: "thread-dispatch-search",
                messageID: "gmail-dispatch-search",
                rfcMessageID: rfcMessageID,
                labels: ["SENT"]
            )
        ])

        try await sender.reconcilePendingSentMessages(account: testAccount)
        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(result.gmailMessageID == "gmail-dispatch-search")
        #expect(writer.callCount == 3)
        #expect(dispatching["status"] == "dispatching")
        #expect(Set(dispatching.keys) == ["draftID", "rfcMessageID", "status"])
        #expect(await service.calls == [
            "sendRaw:nil",
            "listThreads:rfc822msgid:\(rfcMessageID):true",
            "fetchThread:thread-dispatch-search",
        ])
        #expect(await service.calls.filter { $0.hasPrefix("send") }.count == 1)
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID) == nil)
        #expect(throws: OutgoingAttachmentError.unavailable) {
            try staging.data(for: attachment, accountID: testAccount.id, draftID: request.draftID)
        }
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func existingDispatchIntentForDraftBlocksManualDuplicateBeforeGmail() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let rfcMessageID = "<already-dispatching@example.com>"
        let marker = try JSONSerialization.data(
            withJSONObject: [
                "draftID": "duplicate-draft",
                "rfcMessageID": rfcMessageID,
                "status": "dispatching",
            ],
            options: [.sortedKeys]
        )
        try persistence.setMetaValue(
            accountID: testAccount.id,
            key: NativeSendService.reconciliationMetaKeyPrefix + rfcMessageID,
            value: String(decoding: marker, as: UTF8.self)
        )
        let service = RecordingSendGmailService(sentID: "duplicate", threadID: "duplicate-thread")
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("duplicate-dispatch"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await engine.send(OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Private",
                bodyHTML: "<p>Private</p>",
                draftID: "duplicate-draft"
            ))
        }

        #expect(await service.calls.isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).count == 1)
    }

    @Test func dispatchSearchCandidateWithoutExactSentRFCMessageIDRetainsIntent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let rfcMessageID = "<dispatch-candidate@example.com>"
        let marker = try JSONSerialization.data(
            withJSONObject: ["rfcMessageID": rfcMessageID, "status": "dispatching"],
            options: [.sortedKeys]
        )
        try persistence.setMetaValue(
            accountID: testAccount.id,
            key: NativeSendService.reconciliationMetaKeyPrefix + rfcMessageID,
            value: String(decoding: marker, as: UTF8.self)
        )
        let service = RecordingSendGmailService(sentID: "unused", threadID: "unused")
        await service.configureSearchThreads([
            "false-candidate": makeSearchCandidateThread(
                threadID: "false-candidate",
                messageID: "false-message",
                rfcMessageID: rfcMessageID,
                labels: ["INBOX"]
            )
        ])
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(await service.calls == [
            "listThreads:rfc822msgid:\(rfcMessageID):true",
            "fetchThread:false-candidate",
        ])
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).count == 1)
    }

    @Test func dispatchReconciliationReadsEverySearchPageBeforeResolving() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let rfcMessageID = "<dispatch-paged@example.com>"
        let marker = try JSONSerialization.data(
            withJSONObject: ["rfcMessageID": rfcMessageID, "status": "dispatching"],
            options: [.sortedKeys]
        )
        try persistence.setMetaValue(
            accountID: testAccount.id,
            key: NativeSendService.reconciliationMetaKeyPrefix + rfcMessageID,
            value: String(decoding: marker, as: UTF8.self)
        )
        let service = RecordingSendGmailService(sentID: "unused", threadID: "unused")
        await service.configureSearchPages(
            first: [
                "false-candidate": makeSearchCandidateThread(
                    threadID: "false-candidate",
                    messageID: "false-message",
                    rfcMessageID: rfcMessageID,
                    labels: ["INBOX"]
                ),
            ],
            second: [
                "sent-candidate": makeSearchCandidateThread(
                    threadID: "sent-candidate",
                    messageID: "sent-message",
                    rfcMessageID: rfcMessageID,
                    labels: ["SENT"]
                ),
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(await service.calls == [
            "listThreads:rfc822msgid:\(rfcMessageID):true",
            "listThreads:rfc822msgid:\(rfcMessageID):true:page-2",
            "fetchThread:false-candidate",
            "fetchThread:sent-candidate",
        ])
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.messageProjection(
            accountID: testAccount.id,
            threadID: "sent-candidate"
        ).map(\.gmailMessageID) == ["sent-message"])
    }

    @Test func unresolvedDispatchKeepsLocalDraftAfterRemoteCleanupCompletes() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-unresolved-send-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "unresolved" })
        let attachment = try staging.stage(
            Data("payload".utf8), filename: "file.txt", mimeType: "text/plain",
            accountID: testAccount.id, draftID: "unresolved-draft"
        )
        let request = DraftSaveRequest(
            draftID: "unresolved-draft", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
            subject: "Unresolved", bodyHTML: "<p>Unresolved</p>", attachments: [attachment]
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        let rfcMessageID = DraftLifecycleMessageID.make(
            accountID: testAccount.id,
            draftID: request.draftID,
            createdAt: try #require(try persistence.draft(
                accountID: testAccount.id,
                draftID: request.draftID
            )).createdAt
        )
        try persistence.reserveSendDispatch(
            accountID: testAccount.id,
            draftID: request.draftID,
            intentKey: NativeSendService.reconciliationMetaKeyPrefix + rfcMessageID,
            intentValue: String(decoding: try JSONSerialization.data(
                withJSONObject: [
                    "draftID": request.draftID,
                    "rfcMessageID": rfcMessageID,
                    "status": "dispatching",
                ],
                options: [.sortedKeys]
            ), as: UTF8.self)
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in
                RecordingSendGmailService(sentID: "unused", threadID: "unused")
            },
            attachmentStagingStore: staging
        )

        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(try persistence.draftForRecovery(
            accountID: testAccount.id,
            draftID: request.draftID
        )?.syncState == .tombstoned)
        #expect(try staging.data(
            for: attachment,
            accountID: testAccount.id,
            draftID: request.draftID
        ) == Data("payload".utf8))
        let obligation = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let marker = try #require(try JSONSerialization.jsonObject(
            with: Data(obligation.value.utf8)
        ) as? [String: String])
        #expect(marker["sentProjectionComplete"] == "false")
        #expect(marker["draftCleanupComplete"] == "true")
    }

    @Test(arguments: SendIntentFailure.allCases)
    func sendFailureClearsOnlySafeIntentAndRetainsUncertainDispatch(
        failure: SendIntentFailure
    ) async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(
            sentID: "unused",
            threadID: "unused",
            sendFailure: failure
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeSendTestTokenStore("failure-\(failure)"),
            oauthClient: nativeSendUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        do {
            _ = try await engine.send(OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Private",
                bodyHTML: "<p>Private</p>",
                draftID: "failure-draft-\(failure)"
            ))
            Issue.record("send failure must propagate")
        } catch {
            // Expected: assertions below verify the durable classification.
        }

        let obligations = try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        )
        #expect(obligations.isEmpty == !failure.shouldRetainIntent)
        let reservations = try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        )
        #expect(reservations.isEmpty == !failure.shouldRetainIntent)
        if let value = obligations.first?.value {
            let marker = try #require(try JSONSerialization.jsonObject(
                with: Data(value.utf8)
            ) as? [String: String])
            #expect(marker["status"] == "dispatching")
            #expect(Set(marker.keys) == ["draftID", "rfcMessageID", "status"])
            #expect(reservations.first?.value == obligations.first?.key)
        }
        #expect(await service.calls == ["sendRaw:nil"])
    }

    @Test func unknownPostDispatchFailureRetainsStateAndBlocksRetry() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let service = RecordingSendGmailService(
            sentID: "unused",
            threadID: "unused",
            sendError: .sendFailed
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )
        let email = OutgoingEmail(
            to: ["friend@example.test"],
            subject: "Unknown failure",
            bodyHTML: "<p>Unknown failure</p>",
            draftID: "unknown-failure-draft"
        )

        await #expect(throws: NativeSendTestError.sendFailed) {
            try await sender.send(email, account: testAccount)
        }
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await sender.send(email, account: testAccount)
        }

        let intent = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let reservation = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).first)
        #expect(reservation.value == intent.key)
        #expect(await service.calls.filter { $0.hasPrefix("sendRaw:") }.count == 1)
    }

    @Test(arguments: InvalidSendResponse.allCases)
    func semanticallyInvalidSuccessRetainsDispatchWithoutLocalFinalization(
        response: InvalidSendResponse
    ) async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let draftID = "invalid-success-\(response)"
        let request = DraftSaveRequest(
            draftID: draftID,
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["friend@example.test"],
            cc: [],
            bcc: [],
            subject: "Invalid response",
            bodyHTML: "<p>Must not finalize</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        let service = RecordingSendGmailService(
            sentID: response.messageID,
            threadID: response.threadID
        )
        let localInsert = SendLocalInsertRecorder()
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            localSentInsert: { _, _, _, _ in localInsert.record() }
        )

        await #expect(throws: GmailServiceError.self) {
            try await sender.send(
                OutgoingEmail(
                    to: request.to,
                    subject: request.subject,
                    bodyHTML: request.bodyHTML,
                    draftID: draftID
                ),
                account: testAccount
            )
        }

        #expect(localInsert.callCount == 0)
        #expect(try persistence.draft(accountID: testAccount.id, draftID: draftID) != nil)
        let intent = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let marker = try #require(try JSONSerialization.jsonObject(
            with: Data(intent.value.utf8)
        ) as? [String: String])
        #expect(marker["status"] == "dispatching")
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).first?.value == intent.key)
    }

    @Test func nilDraftSendMayUseMatchingSyncedDraftButNeverOwnsItsLifecycle() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let request = DraftSaveRequest(
            draftID: "matching-synced-draft",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["friend@example.test"],
            cc: [],
            bcc: [],
            subject: "Matching draft",
            bodyHTML: "<p>Matching body</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: request.draftID,
            gmailDraftID: "gmail-matching-draft"
        )
        let service = RecordingDraftGmailService(
            sentID: "gmail-matching-sent",
            threadID: "gmail-matching-thread"
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            reconciliationMarkerWrite: { _, _, _ in
                throw NativeSendTestError.markerWriteFailed
            }
        )

        let result = try await sender.send(
            OutgoingEmail(
                to: request.to,
                subject: request.subject,
                bodyHTML: request.bodyHTML
            ),
            account: testAccount
        )

        #expect(result.gmailMessageID == "gmail-matching-sent")
        #expect(await service.calls == [
            "updateDraft:gmail-matching-draft",
            "sendDraft:gmail-matching-draft",
        ])
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ) != nil)
        let intent = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let marker = try #require(try JSONSerialization.jsonObject(
            with: Data(intent.value.utf8)
        ) as? [String: String])
        #expect(Set(marker.keys) == ["rfcMessageID", "status"])
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func missingDraftCapabilityClearsPreDispatchStateAndCorrectedRetryProceeds() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let request = DraftSaveRequest(
            draftID: "capability-retry-draft",
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: ["friend@example.test"],
            cc: [],
            bcc: [],
            subject: "Capability retry",
            bodyHTML: "<p>Retry safely</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: testAccount.id,
            request: request,
            syncState: .dirty
        )
        _ = try persistence.markDraftSynced(
            accountID: testAccount.id,
            draftID: request.draftID,
            gmailDraftID: "gmail-capability-draft"
        )
        let missingCapability = RecordingSendGmailService(
            sentID: "unused",
            threadID: "unused"
        )
        let corrected = RecordingDraftGmailService(
            sentID: "gmail-capability-sent",
            threadID: "thread-capability-sent"
        )
        let switcher = SendServiceSwitcher(
            initial: missingCapability,
            corrected: corrected
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in switcher.current() }
        )
        let email = OutgoingEmail(
            to: request.to,
            subject: request.subject,
            bodyHTML: request.bodyHTML,
            draftID: request.draftID
        )

        await #expect(
            throws: NativeZenMailEngineError.customGmailServiceFactoryRequiresExplicitDraftService
        ) {
            try await sender.send(email, account: testAccount)
        }

        #expect(await missingCapability.calls.isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)

        switcher.useCorrectedService()
        let result = try await sender.send(email, account: testAccount)

        #expect(result.gmailMessageID == "gmail-capability-sent")
        #expect(await corrected.calls == [
            "updateDraft:gmail-capability-draft",
            "sendDraft:gmail-capability-draft",
            "fetchThread:thread-capability-sent",
        ])
        #expect(try persistence.draft(
            accountID: testAccount.id,
            draftID: request.draftID
        ) == nil)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
    }

    @Test(arguments: InvalidLegacySendMarker.allCases)
    func invalidLegacyMarkerBlocksOnlyExplicitDraftsInItsAccount(
        marker: InvalidLegacySendMarker
    ) throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let markerKey = NativeSendService.reconciliationMetaKeyPrefix + "legacy-\(marker)"
        try persistence.setMetaValue(
            accountID: "account-a",
            key: markerKey,
            value: marker.value
        )

        #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try persistence.reserveSendDispatch(
                accountID: "account-a",
                draftID: "target-draft",
                intentKey: NativeSendService.reconciliationMetaKeyPrefix + "new-a-\(marker)",
                intentValue: #"{"rfcMessageID":"new-a","status":"dispatching"}"#
            )
        }
        try persistence.reserveSendDispatch(
            accountID: "account-b",
            draftID: "target-draft",
            intentKey: NativeSendService.reconciliationMetaKeyPrefix + "new-b-\(marker)",
            intentValue: #"{"rfcMessageID":"new-b","status":"dispatching"}"#
        )
        try persistence.reserveSendDispatch(
            accountID: "account-a",
            draftID: nil,
            intentKey: NativeSendService.reconciliationMetaKeyPrefix + "nil-a-\(marker)",
            intentValue: #"{"rfcMessageID":"nil-a","status":"dispatching"}"#
        )

        #expect(try persistence.metaValues(
            accountID: "account-b",
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).count == 1)
        #expect(try persistence.metaValues(
            accountID: "account-a",
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func failedSafeDispatchClearRetainsLinkedReservationAndIntent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(
            sentID: "unused",
            threadID: "unused",
            sendFailure: .permanent400
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            clearDispatch: { _, _, _ in throw NativeSendTestError.markerWriteFailed }
        )
        let email = OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Private",
            bodyHTML: "<p>Private</p>",
            draftID: "safe-clear-failure-draft"
        )

        do {
            _ = try await sender.send(email, account: testAccount)
            Issue.record("safe Gmail rejection must propagate")
        } catch {
            // The durable assertions below distinguish a safe paired clear
            // failure from accidentally deleting only half of the state.
        }
        await #expect(throws: ZenMailExplicitOperationError.reconciliationRequired) {
            try await sender.send(email, account: testAccount)
        }

        let intent = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let reservation = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).first)
        #expect(reservation.value == intent.key)
        #expect(await service.calls.filter { $0.hasPrefix("sendRaw:") }.count == 1)
    }

    @Test func oldConfirmedMarkerWithoutRFCMessageIDStillReconcilesByConfirmedIDs() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let oldMarker = try JSONSerialization.data(
            withJSONObject: [
                "gmailMessageID": "old-confirmed-message",
                "status": "confirmed",
                "threadID": "old-confirmed-thread",
            ],
            options: [.sortedKeys]
        )
        try persistence.setMetaValue(
            accountID: testAccount.id,
            key: NativeSendService.reconciliationMetaKeyPrefix + "old-confirmed-message",
            value: String(decoding: oldMarker, as: UTF8.self)
        )
        let service = RecordingSendGmailService(
            sentID: "unused",
            threadID: "unused",
            refreshedThreads: [
                "old-confirmed-thread": makeFreshSentThread(
                    threadID: "old-confirmed-thread",
                    sentMessageID: "old-confirmed-message",
                    senderEmail: testAccount.email
                )
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(await service.calls == ["fetchThread:old-confirmed-thread"])
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
    }

    @Test func confirmedSendTombstoneFailureRecoversProjectionDraftAndStagingWithoutResending() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-send-tombstone-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "staged" })
        let attachment = try staging.stage(
            Data("payload".utf8), filename: "file.txt", mimeType: "text/plain",
            accountID: testAccount.id, draftID: "draft-tombstone"
        )
        let request = DraftSaveRequest(
            draftID: "draft-tombstone", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: ["friend@example.com"], cc: [], bcc: [],
            subject: "Hello", bodyHTML: "<p>Hi</p>", attachments: [attachment]
        )
        _ = try persistence.upsertDraft(accountID: testAccount.id, request: request, syncState: .dirty)
        let service = RecordingSendGmailService(
            sentID: "gmail-tombstone",
            threadID: "thread-tombstone",
            refreshedThreads: [
                "thread-tombstone": makeFreshSentThread(
                    threadID: "thread-tombstone",
                    sentMessageID: "gmail-tombstone",
                    senderEmail: testAccount.email
                )
            ]
        )
        let tombstone = FailOnceSentDraftTombstone(persistence: persistence)
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentStagingStore: staging,
            tombstoneSentDraft: { accountID, draftID in
                try tombstone.call(accountID: accountID, draftID: draftID)
            }
        )

        let result = try await sender.send(
            OutgoingEmail(
                to: request.to,
                subject: request.subject,
                bodyHTML: request.bodyHTML,
                draftID: request.draftID,
                attachments: request.attachments
            ),
            account: testAccount
        )

        #expect(result.gmailMessageID == "gmail-tombstone")
        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID) != nil)
        #expect(try staging.data(for: attachment, accountID: testAccount.id, draftID: request.draftID) == Data("payload".utf8))
        let obligation = try #require(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).first)
        let marker = try #require(try JSONSerialization.jsonObject(
            with: Data(obligation.value.utf8)
        ) as? [String: String])
        #expect(marker["draftID"] == request.draftID)
        #expect(marker["sentProjectionComplete"] == "true")
        #expect(marker["draftCleanupComplete"] == "false")
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).first?.value == obligation.key)

        try await sender.reconcilePendingSentMessages(account: testAccount)
        try await sender.reconcilePendingSentMessages(account: testAccount)

        #expect(try persistence.draft(accountID: testAccount.id, draftID: request.draftID) == nil)
        #expect(throws: OutgoingAttachmentError.unavailable) {
            try staging.data(for: attachment, accountID: testAccount.id, draftID: request.draftID)
        }
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.reconciliationMetaKeyPrefix
        ).isEmpty)
        #expect(try persistence.metaValues(
            accountID: testAccount.id,
            keyPrefix: NativeSendService.draftReservationMetaKeyPrefix
        ).isEmpty)
        #expect(await service.calls == ["sendRaw:nil"])
        #expect(await service.calls.filter { $0.hasPrefix("send") }.count == 1)
    }

    @Test func selectedFromAliasUsesTheCanonicalCachedIdentity() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let canonicalAlias = SendAsIdentity(
            email: "billing@example.com",
            displayName: "ZenMail Billing",
            signatureHTML: "<p>Canonical signature</p>",
            isPrimary: false
        )
        try persistence.upsertIdentity(accountID: testAccount.id, identity: canonicalAlias)
        let service = RecordingDraftGmailService(
            sentID: "gmail-alias",
            threadID: "thread-alias",
            refreshedThreads: [
                "thread-alias": makeFreshSentThread(
                    threadID: "thread-alias",
                    sentMessageID: "gmail-alias",
                    senderEmail: canonicalAlias.email
                )
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )
        let staleSelection = SendAsIdentity(
            email: "  BILLING@example.com \n",
            displayName: "Untrusted display name",
            signatureHTML: "<p>Stale signature</p>",
            isPrimary: false
        )

        let result = try await sender.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Alias send",
                bodyHTML: "<p>Hi</p>",
                fromIdentity: staleSelection
            ),
            account: testAccount
        )

        let raw = try #require(await service.sendRawMessageRaw)
        #expect(result.senderEmail == canonicalAlias.email)
        #expect(decodeRawMIMEText(raw).contains("From: \"ZenMail Billing\" <billing@example.com>"))
    }

    @Test func unavailableFromAliasIsRejectedBeforeAGmailSend() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingSendGmailService(sentID: "unused", threadID: "unused")
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        await #expect(throws: NativeSendServiceError.unavailableFromIdentity) {
            try await sender.send(
                OutgoingEmail(
                    to: ["friend@example.com"],
                    subject: "Rejected alias",
                    bodyHTML: "<p>Hi</p>",
                    fromIdentity: SendAsIdentity(
                        email: "removed@example.com",
                        displayName: "Removed alias",
                        signatureHTML: "",
                        isPrimary: false
                    )
                ),
                account: testAccount
            )
        }

        #expect(await service.calls.isEmpty)
    }

    @Test func aliasCachedForAnotherAccountCannotReachMIMEConstruction() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let otherAccount = Account(
            id: "other-account",
            email: "other@example.com",
            displayName: "Other",
            avatarColor: "#505058"
        )
        try persistence.upsertAccount(testAccount, makeActive: true)
        try persistence.upsertAccount(otherAccount, makeActive: false)
        try persistence.upsertIdentity(
            accountID: otherAccount.id,
            identity: SendAsIdentity(
                email: "shared-alias@example.com",
                displayName: "Other account alias",
                signatureHTML: "",
                isPrimary: false
            )
        )
        let service = RecordingSendGmailService(sentID: "unused", threadID: "unused")
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        await #expect(throws: NativeSendServiceError.unavailableFromIdentity) {
            try await sender.send(
                OutgoingEmail(
                    to: ["friend@example.com"],
                    subject: "Cross-account alias",
                    bodyHTML: "<p>Must not send</p>",
                    fromIdentity: SendAsIdentity(
                        email: "shared-alias@example.com",
                        displayName: "Untrusted",
                        signatureHTML: "",
                        isPrimary: false
                    )
                ),
                account: testAccount
            )
        }

        #expect(await service.calls.isEmpty)
    }

    @Test(arguments: [nil, "", " \n "])
    func primarySendAsWithoutANameUsesThatAccountsAuthenticatedName(
        _ cachedDisplayName: String?
    ) async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let sendingAccount = Account(
            id: "sending-account",
            email: "writer@example.com",
            displayName: "Example Writer",
            avatarColor: "#505058"
        )
        let activeOtherAccount = Account(
            id: "active-other-account",
            email: "other@example.com",
            displayName: "Wrong Account",
            avatarColor: "#505058"
        )
        try persistence.upsertAccount(sendingAccount, makeActive: false)
        try persistence.upsertAccount(activeOtherAccount, makeActive: true)
        try persistence.upsertIdentity(
            accountID: sendingAccount.id,
            identity: SendAsIdentity(
                email: sendingAccount.email,
                displayName: cachedDisplayName,
                signatureHTML: "<p>Canonical signature</p>",
                isPrimary: true
            )
        )
        try persistence.upsertIdentity(
            accountID: activeOtherAccount.id,
            identity: SendAsIdentity(
                email: activeOtherAccount.email,
                displayName: activeOtherAccount.displayName,
                signatureHTML: "",
                isPrimary: true
            )
        )
        let service = RecordingDraftGmailService(
            sentID: "gmail-primary-name",
            threadID: "thread-primary-name",
            refreshedThreads: [
                "thread-primary-name": makeFreshSentThread(
                    threadID: "thread-primary-name",
                    sentMessageID: "gmail-primary-name",
                    senderEmail: sendingAccount.email
                )
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        _ = try await sender.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Primary name",
                bodyHTML: "<p>Hi</p>"
            ),
            account: sendingAccount
        )

        let raw = try #require(await service.sendRawMessageRaw)
        #expect(decodeRawMIMEText(raw).contains(
            "From: \"Example Writer\" <writer@example.com>"
        ))
        #expect(!decodeRawMIMEText(raw).contains("Wrong Account"))
    }

    @Test func explicitPrimarySendAsNameRemainsCanonical() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(
            id: "named-primary-account",
            email: "founder@example.com",
            displayName: "Profile Name",
            avatarColor: "#505058"
        )
        try persistence.upsertAccount(account, makeActive: true)
        try persistence.upsertIdentity(
            accountID: account.id,
            identity: SendAsIdentity(
                email: account.email,
                displayName: "Configured Gmail Name",
                signatureHTML: "",
                isPrimary: true
            )
        )
        let service = RecordingDraftGmailService(
            sentID: "gmail-canonical-primary",
            threadID: "thread-canonical-primary",
            refreshedThreads: [
                "thread-canonical-primary": makeFreshSentThread(
                    threadID: "thread-canonical-primary",
                    sentMessageID: "gmail-canonical-primary",
                    senderEmail: account.email
                )
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        _ = try await sender.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Canonical primary name",
                bodyHTML: "<p>Hi</p>"
            ),
            account: account
        )

        let raw = try #require(await service.sendRawMessageRaw)
        #expect(decodeRawMIMEText(raw).contains(
            "From: \"Configured Gmail Name\" <founder@example.com>"
        ))
        #expect(!decodeRawMIMEText(raw).contains("Profile Name"))
    }

    @Test func explicitOAuthAccountFromAddressIsAllowedWithoutASendAsCacheRow() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(testAccount, makeActive: true)
        let service = RecordingDraftGmailService(
            sentID: "gmail-primary",
            threadID: "thread-primary",
            refreshedThreads: [
                "thread-primary": makeFreshSentThread(
                    threadID: "thread-primary",
                    sentMessageID: "gmail-primary",
                    senderEmail: testAccount.email
                )
            ]
        )
        let sender = NativeSendService(
            persistence: persistence,
            gmailServiceFactory: { _ in service }
        )

        let result = try await sender.send(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: "Primary send",
                bodyHTML: "<p>Hi</p>",
                fromIdentity: SendAsIdentity(
                    email: testAccount.email.uppercased(),
                    displayName: "Untrusted stale display name",
                    signatureHTML: "",
                    isPrimary: true
                )
            ),
            account: testAccount
        )

        let raw = try #require(await service.sendRawMessageRaw)
        #expect(result.senderEmail == testAccount.email)
        #expect(decodeRawMIMEText(raw).contains("From: \(testAccount.email)"))
        #expect(!decodeRawMIMEText(raw).contains("Untrusted stale display name"))
    }
}

private actor RecordingSendGmailService: NativeGmailSendService {
    private(set) var calls: [String] = []

    let sentID: String
    let threadID: String?
    private var refreshedThreads: [String: GmailRawThread]
    private var searchThreadIDs: [String] = []
    private var searchPages: [String: (threadIDs: [String], nextPageToken: String?)] = [:]
    let sendError: NativeSendTestError?
    let sendFailure: SendIntentFailure?
    let sendGate: SendHTTPGate?

    init(
        sentID: String,
        threadID: String?,
        refreshedThreads: [String: GmailRawThread] = [:],
        sendError: NativeSendTestError? = nil,
        sendFailure: SendIntentFailure? = nil,
        sendGate: SendHTTPGate? = nil
    ) {
        self.sentID = sentID
        self.threadID = threadID
        self.refreshedThreads = refreshedThreads
        self.sendError = sendError
        self.sendFailure = sendFailure
        self.sendGate = sendGate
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
        calls.append(
            "listThreads:\(query ?? "nil"):\(includeSpamTrash)"
                + (pageToken.map { ":\($0)" } ?? "")
        )
        if let page = searchPages[pageToken ?? ""] {
            return try decodeSendThreadPage(
                threadIDs: page.threadIDs,
                nextPageToken: page.nextPageToken
            )
        }
        return try decodeSendThreadPage(threadIDs: searchThreadIDs)
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        calls.append("fetchThread:\(id)")
        if let thread = refreshedThreads[id] {
            return thread
        }
        throw NativeSendTestError.missingRefreshedThread(id)
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        calls.append("sendRaw:\(threadID ?? "nil")")
        if let sendGate {
            await sendGate.enterAndWait()
        }
        if let sendError {
            throw sendError
        }
        if let sendFailure {
            throw sendFailure.error
        }
        return try decodeSentMessage(id: sentID, threadID: self.threadID)
    }

    func configureSearchThreads(_ threads: [String: GmailRawThread]) {
        refreshedThreads.merge(threads) { _, fresh in fresh }
        searchThreadIDs = Array(threads.keys).sorted()
        searchPages = [:]
    }

    func configureSearchPages(
        first: [String: GmailRawThread],
        second: [String: GmailRawThread]
    ) {
        refreshedThreads.merge(first) { _, fresh in fresh }
        refreshedThreads.merge(second) { _, fresh in fresh }
        searchThreadIDs = []
        searchPages = [
            "": (Array(first.keys).sorted(), "page-2"),
            "page-2": (Array(second.keys).sorted(), nil),
        ]
    }
}

private enum NativeSendTestError: Error, Equatable {
    case sendFailed
    case missingRefreshedThread(String)
    case updateDraftFailed
    case localInsertFailed
    case tombstoneFailed
    case markerWriteFailed
}

enum SendIntentFailure: CaseIterable, Sendable {
    case invalidRequest
    case invalidPayload
    case malformedResponse
    case permanent400
    case retryable429
    case retryable503
    case transport
    case cancellation

    var shouldRetainIntent: Bool {
        switch self {
        case .invalidRequest, .permanent400, .retryable429: false
        case .invalidPayload, .malformedResponse, .retryable503, .transport, .cancellation: true
        }
    }

    var error: any Error {
        switch self {
        case .invalidRequest:
            GmailServiceError.invalidRequest("redacted")
        case .invalidPayload:
            GmailServiceError.invalidPayload("redacted")
        case .malformedResponse:
            DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: [],
                debugDescription: "redacted"
            ))
        case .permanent400:
            GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: .permanentFailure,
                statusCode: 400,
                summary: "redacted"
            ))
        case .retryable429:
            GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: .retryAfter(nil),
                statusCode: 429,
                summary: "redacted"
            ))
        case .retryable503:
            GmailServiceError.requestFailed(GmailRequestFailure(
                outcome: .retryAfter(nil),
                statusCode: 503,
                summary: "redacted"
            ))
        case .transport:
            GmailServiceError.transportFailed("redacted")
        case .cancellation:
            CancellationError()
        }
    }
}

enum InvalidSendResponse: CaseIterable, CustomStringConvertible, Sendable {
    case emptyMessageID
    case whitespaceMessageID
    case missingThreadID
    case whitespaceThreadID

    var messageID: String {
        switch self {
        case .emptyMessageID: ""
        case .whitespaceMessageID: " \n\t "
        case .missingThreadID, .whitespaceThreadID: "valid-message-id"
        }
    }

    var threadID: String? {
        switch self {
        case .missingThreadID: nil
        case .whitespaceThreadID: " \t "
        case .emptyMessageID, .whitespaceMessageID: "valid-thread-id"
        }
    }

    var description: String {
        switch self {
        case .emptyMessageID: "empty-message-id"
        case .whitespaceMessageID: "whitespace-message-id"
        case .missingThreadID: "missing-thread-id"
        case .whitespaceThreadID: "whitespace-thread-id"
        }
    }
}

enum InvalidLegacySendMarker: CaseIterable, CustomStringConvertible, Sendable {
    case malformedJSON
    case missingDraftID
    case missingStatus
    case unknownStatus
    case incompleteConfirmed

    var value: String {
        switch self {
        case .malformedJSON:
            "not-json"
        case .missingDraftID:
            #"{"rfcMessageID":"legacy","status":"dispatching"}"#
        case .missingStatus:
            #"{"draftID":"target-draft","rfcMessageID":"legacy"}"#
        case .unknownStatus:
            #"{"draftID":"target-draft","status":"mystery"}"#
        case .incompleteConfirmed:
            #"{"draftID":"target-draft","status":"confirmed"}"#
        }
    }

    var description: String {
        switch self {
        case .malformedJSON: "malformed-json"
        case .missingDraftID: "missing-draft-id"
        case .missingStatus: "missing-status"
        case .unknownStatus: "unknown-status"
        case .incompleteConfirmed: "incomplete-confirmed"
        }
    }
}

private final class SendLocalInsertRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCallCount = 0

    var callCount: Int { lock.withLock { storedCallCount } }

    func record() {
        lock.withLock { storedCallCount += 1 }
    }
}

private final class SendServiceSwitcher: @unchecked Sendable {
    private let lock = NSLock()
    private let initial: any NativeGmailAccountService
    private let corrected: any NativeGmailAccountService
    private var usesCorrectedService = false

    init(
        initial: any NativeGmailAccountService,
        corrected: any NativeGmailAccountService
    ) {
        self.initial = initial
        self.corrected = corrected
    }

    func current() -> any NativeGmailAccountService {
        lock.withLock { usesCorrectedService ? corrected : initial }
    }

    func useCorrectedService() {
        lock.withLock { usesCorrectedService = true }
    }
}

private actor SendHTTPGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        enteredWaiters.forEach { $0.resume() }
        enteredWaiters.removeAll()
        guard !released else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private enum SendRaceOutcome: Equatable, Sendable {
    case sent
    case reconciliationRequired
    case unexpectedFailure
}

private func sendRaceOutcome(
    _ operation: () async throws -> SentMessageResult
) async -> SendRaceOutcome {
    do {
        _ = try await operation()
        return .sent
    } catch ZenMailExplicitOperationError.reconciliationRequired {
        return .reconciliationRequired
    } catch {
        return .unexpectedFailure
    }
}

private final class ConcurrentDispatchReservationBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private let persistence: MailPersistenceController
    private let participants: Int
    private var arrived = 0

    init(persistence: MailPersistenceController, participants: Int) {
        self.persistence = persistence
        self.participants = participants
    }

    func reserve(
        accountID: String,
        draftID: String?,
        key: String,
        value: String
    ) throws {
        condition.lock()
        arrived += 1
        if arrived == participants {
            condition.broadcast()
        } else {
            while arrived < participants {
                condition.wait()
            }
        }
        condition.unlock()
        try persistence.reserveSendDispatch(
            accountID: accountID,
            draftID: draftID,
            intentKey: key,
            intentValue: value
        )
    }
}

private final class MarkerWriteController: @unchecked Sendable {
    private let lock = NSLock()
    private let persistence: MailPersistenceController
    private let failingCalls: Set<Int>
    private var storedCallCount = 0

    var callCount: Int { lock.withLock { storedCallCount } }

    init(persistence: MailPersistenceController, failingCalls: Set<Int>) {
        self.persistence = persistence
        self.failingCalls = failingCalls
    }

    func write(accountID: String, key: String, value: String) throws {
        let call = lock.withLock {
            storedCallCount += 1
            return storedCallCount
        }
        if failingCalls.contains(call) {
            throw NativeSendTestError.markerWriteFailed
        }
        try persistence.setMetaValue(accountID: accountID, key: key, value: value)
    }
}

private final class FailOnceSentDraftTombstone: @unchecked Sendable {
    private let lock = NSLock()
    private let persistence: MailPersistenceController
    private var shouldFail = true

    init(persistence: MailPersistenceController) {
        self.persistence = persistence
    }

    func call(accountID: String, draftID: String) throws {
        let fail = lock.withLock {
            defer { shouldFail = false }
            return shouldFail
        }
        if fail { throw NativeSendTestError.tombstoneFailed }
        try persistence.tombstoneDraft(accountID: accountID, draftID: draftID)
    }
}

/// Fake `NativeGmailDraftService` that records call order so tests can
/// assert `updateDraft` runs before `sendDraft`, and captures the raw MIME
/// passed to `updateDraft`/`sendRawMessage` so tests can assert it carries
/// the current compose content (not the stale server-side draft).
private actor RecordingDraftGmailService: NativeGmailDraftService {
    private(set) var calls: [String] = []
    private(set) var updateDraftRaw: String?
    private(set) var sendRawMessageRaw: String?

    let sentID: String
    let threadID: String
    let refreshedThreads: [String: GmailRawThread]
    let updateDraftError: NativeSendTestError?

    init(
        sentID: String,
        threadID: String,
        refreshedThreads: [String: GmailRawThread] = [:],
        updateDraftError: NativeSendTestError? = nil
    ) {
        self.sentID = sentID
        self.threadID = threadID
        self.refreshedThreads = refreshedThreads
        self.updateDraftError = updateDraftError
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
        try decodeSendThreadPage(threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        calls.append("fetchThread:\(id)")
        if let thread = refreshedThreads[id] {
            return thread
        }
        throw NativeSendTestError.missingRefreshedThread(id)
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }

    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        calls.append("createDraft:\(threadID ?? "nil")")
        return GmailDraftEnvelope(id: "unused-create", message: nil)
    }

    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        calls.append("updateDraft:\(id)")
        updateDraftRaw = raw
        if let updateDraftError {
            throw updateDraftError
        }
        return GmailDraftEnvelope(id: id, message: nil)
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        calls.append("sendRaw:\(threadID ?? "nil")")
        sendRawMessageRaw = raw
        return try decodeSentMessage(id: sentID, threadID: self.threadID)
    }

    func sendDraft(id: String) async throws -> GmailSentMessage {
        calls.append("sendDraft:\(id)")
        return try decodeSentMessage(id: sentID, threadID: self.threadID)
    }
}

/// Decodes a base64url-encoded raw MIME message (as built by
/// `MailMIMEBuilder`) back to text so tests can assert on body content.
private func decodeRawMIMEText(_ base64URL: String) -> String {
    var base64 = base64URL
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 {
        base64 += "="
    }
    guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8) else {
        return ""
    }
    return text
}

private func makeSendSnapshot(
    threadID: String,
    messageID: String,
    labels: [String],
    rfcMessageID: String
) -> MailSyncThreadSnapshot {
    let timestamp = Date(timeIntervalSince1970: 1_718_114_400)
    return MailSyncThreadSnapshot(
        accountID: testAccount.id,
        threadID: threadID,
        historyID: "history-\(threadID)",
        subject: "Status",
        snippet: "Earlier message",
        labels: labels,
        categories: ["Priority"],
        unread: labels.contains("UNREAD"),
        starred: labels.contains("STARRED"),
        archived: !labels.contains("INBOX") && !labels.contains("SENT") && !labels.contains("DRAFT"),
        lastMessageAt: timestamp,
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: messageID,
                threadID: threadID,
                rfcMessageID: rfcMessageID,
                inReplyTo: nil,
                references: [],
                senderName: "Friend",
                senderEmail: "friend@example.com",
                recipients: [
                    MessageRecipient(name: nil, email: testAccount.email, kind: "to")
                ],
                date: timestamp,
                subject: "Status",
                bodyPreview: "Earlier message",
                bodyHTML: "<p>Earlier message</p>",
                bodyText: "Earlier message",
                sanitizedHTML: "<p>Earlier message</p>",
                labels: labels
            ),
        ],
        attachments: []
    )
}

private func makeReplyThread(
    threadID: String,
    originalMessageID: String,
    sentMessageID: String,
    senderEmail: String
) -> GmailRawThread {
    try! decodeSendThread([
        "id": threadID,
        "historyId": "history-\(threadID)-2",
        "messages": [
            rawMessageJSON(
                id: originalMessageID,
                threadID: threadID,
                labels: ["INBOX"],
                internalDate: "1718114400000",
                from: "Friend <friend@example.com>",
                to: senderEmail,
                subject: "Re: Status",
                date: "Tue, 11 Jun 2024 12:00:00 +0000",
                messageID: "<old@example.com>",
                inReplyTo: nil,
                references: nil,
                html: "<p>Earlier message</p>"
            ),
            rawMessageJSON(
                id: sentMessageID,
                threadID: threadID,
                labels: ["SENT"],
                internalDate: "1718118000000",
                from: senderEmail,
                to: "friend@example.com",
                subject: "Re: Status",
                date: "Tue, 11 Jun 2024 13:00:00 +0000",
                messageID: "<sent@example.com>",
                inReplyTo: "<old@example.com>",
                references: "<old@example.com>",
                html: "<p>Done</p>"
            ),
        ],
    ])
}

private func makeFreshSentThread(
    threadID: String,
    sentMessageID: String,
    senderEmail: String
) -> GmailRawThread {
    try! decodeSendThread([
        "id": threadID,
        "historyId": "history-\(threadID)",
        "messages": [
            rawMessageJSON(
                id: sentMessageID,
                threadID: threadID,
                labels: ["SENT"],
                internalDate: "1718121600000",
                from: senderEmail,
                to: "friend@example.com",
                subject: "Hello",
                date: "Tue, 11 Jun 2024 14:00:00 +0000",
                messageID: "<fresh-sent@example.com>",
                inReplyTo: nil,
                references: nil,
                html: "<p>Hi</p>"
            )
        ],
    ])
}

private func makeSearchCandidateThread(
    threadID: String,
    messageID: String,
    rfcMessageID: String,
    labels: [String]
) -> GmailRawThread {
    try! decodeSendThread([
        "id": threadID,
        "historyId": "history-\(threadID)",
        "messages": [
            rawMessageJSON(
                id: messageID,
                threadID: threadID,
                labels: labels,
                internalDate: "1718121600000",
                from: testAccount.email,
                to: "friend@example.com",
                subject: "Hello",
                date: "Tue, 11 Jun 2024 14:00:00 +0000",
                messageID: rfcMessageID,
                inReplyTo: nil,
                references: nil,
                html: "<p>Hi</p>"
            )
        ],
    ])
}

private func rawMessageJSON(
    id: String,
    threadID: String,
    labels: [String],
    internalDate: String,
    from: String,
    to: String,
    subject: String,
    date: String,
    messageID: String,
    inReplyTo: String?,
    references: String?,
    html: String
) -> [String: Any] {
    var headers: [[String: String]] = [
        ["name": "Subject", "value": subject],
        ["name": "From", "value": from],
        ["name": "To", "value": to],
        ["name": "Date", "value": date],
        ["name": "Message-ID", "value": messageID],
    ]
    if let inReplyTo {
        headers.append(["name": "In-Reply-To", "value": inReplyTo])
    }
    if let references {
        headers.append(["name": "References", "value": references])
    }

    return [
        "id": id,
        "threadId": threadID,
        "labelIds": labels,
        "internalDate": internalDate,
        "payload": [
            "mimeType": "multipart/alternative",
            "headers": headers,
            "parts": [[
                "partId": "0",
                "mimeType": "text/html",
                "body": [
                    "data": sendHTMLBodyData(html),
                    "size": html.utf8.count,
                ],
            ]],
        ],
    ]
}

private func decodeSendThread(_ json: [String: Any]) throws -> GmailRawThread {
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawThread.self, from: data)
}

private func decodeSendThreadPage(
    threadIDs: [String],
    nextPageToken: String? = nil
) throws -> GmailRawThreadPage {
    var json: [String: Any] = ["threads": threadIDs.map { ["id": $0] }]
    if let nextPageToken { json["nextPageToken"] = nextPageToken }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawThreadPage.self, from: data)
}

private func decodeSentMessage(id: String, threadID: String?) throws -> GmailSentMessage {
    var json: [String: Any] = [
        "id": id,
        "labelIds": ["SENT"],
    ]
    if let threadID { json["threadId"] = threadID }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailSentMessage.self, from: data)
}

private func sendHTMLBodyData(_ html: String) -> String {
    Data(html.utf8)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func makeSendTestTokenStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-native-send-access-\(tag)-\(run)",
        refreshService: "zenmail-native-send-refresh-\(tag)-\(run)"
    )
}

private func nativeSendUnusedOAuthClient() -> NativeOAuthClient {
    NativeOAuthClient(
        tokenStore: makeSendTestTokenStore("unused-oauth"),
        configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
    ) { tokenRequest in
        Issue.record("token exchange should not run in native send tests: \(tokenRequest)")
        throw CancellationError()
    }
}
