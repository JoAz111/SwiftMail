// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Gmail Service Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppAuth
import CoreData
import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeGmailServiceEngineTests {
    @Test func explicitLabelThreadsReadOnlyTheRequestedAccountsLocalProjection() async throws {
        let persistence = try seededNativeEnginePersistence(historyID: nil, needsFullSync: false)
        try persistence.upsertSyncedThread(nativeLabelSnapshot())
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("label-threads"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in LabelListingGmailServiceStub(prefix: "unused") }
        )

        #expect(try await engine.threads(labelID: "Label_Projects", accountID: nativeEngineTestAccount.id)
            .map(\.id) == ["thread-label"])
        await #expect(throws: ZenMailExplicitOperationError.accountNotFound) {
            _ = try await engine.threads(labelID: "Label_Projects", accountID: "other")
        }
    }

    @Test func explicitLabelsReturnOnlyBoundedUserLabelsForRequestedAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let accountA = Account(
            id: "label-a", email: "a@example.com", displayName: nil, avatarColor: "#505058"
        )
        let accountB = Account(
            id: "label-b", email: "b@example.com", displayName: nil, avatarColor: "#505058"
        )
        try persistence.upsertAccount(accountA, makeActive: true)
        try persistence.upsertAccount(accountB, makeActive: false)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("labels"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { account in
                LabelListingGmailServiceStub(prefix: account.id)
            }
        )

        let labelsA = try await engine.labels(accountID: accountA.id)
        let labelsB = try await engine.labels(accountID: accountB.id)

        #expect(labelsA == [GmailLabel(id: "shared", name: "label-a/Receipts")])
        #expect(labelsB == [GmailLabel(id: "shared", name: "label-b/Receipts")])

        let hydrated = try await engine.labelDetails(labelsA[0], accountID: accountA.id)
        #expect(hydrated == GmailLabel(
            id: "shared",
            name: "label-a/Receipts",
            colorHex: "#5399f8",
            unreadThreadCount: 7
        ))
    }

    @Test func inboxUnreadCountUsesGmailsAuthoritativeLabelTotalBeyondTheCachedPage() async throws {
        let persistence = try seededNativeEnginePersistence(historyID: nil, needsFullSync: false)
        try seedUnreadInboxThreads(count: 50, persistence: persistence)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("authoritative-unread-count"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in
                LabelListingGmailServiceStub(prefix: "unused", inboxUnreadCount: 137)
            }
        )

        #expect(try await engine.unreadThreadCount(in: .inbox) == 137)
    }

    @Test func inboxUnreadCountFallsBackToTheRetainedLocalCountWhenGmailFails() async throws {
        let persistence = try seededNativeEnginePersistence(historyID: nil, needsFullSync: false)
        try seedUnreadInboxThreads(count: 50, persistence: persistence)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("fallback-unread-count"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in
                LabelListingGmailServiceStub(prefix: "unused", fetchLabelFails: true)
            }
        )

        #expect(try await engine.unreadThreadCount(in: .inbox) == 50)
    }

    @Test func explicitSearchUsesGmailPaginationAndPersistsLightweightResultsInServerOrder() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(nativeEngineTestAccount, makeActive: true)
        let service = SearchGmailServiceStub(
            firstPage: try decodeNativeEngineThreadPage(
                nextPageToken: "search-page-2",
                threadIDs: ["thread-b", "thread-a", "thread-b"]
            ),
            secondPage: try decodeNativeEngineThreadPage(
                nextPageToken: nil,
                threadIDs: ["thread-c"]
            ),
            rawThreads: [
                "thread-a": makeRawThread(
                    id: "thread-a", historyID: "101", messageID: "message-a",
                    labels: ["INBOX"], internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
                "thread-b": makeRawThread(
                    id: "thread-b", historyID: "102", messageID: "message-b",
                    labels: ["INBOX"], internalDate: "1718200800000",
                    dateHeader: "Wed, 12 Jun 2024 12:00:00 +0000"
                ),
                "thread-c": makeRawThread(
                    id: "thread-c", historyID: "103", messageID: "message-c",
                    labels: ["SENT"], internalDate: "1718287200000",
                    dateHeader: "Thu, 13 Jun 2024 12:00:00 +0000"
                ),
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("server-search"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let query = #"from:person@example.com has:attachment is:unread "quarterly report""#

        let first = try await engine.searchThreads(
            query: query,
            pageToken: nil,
            limit: 25,
            accountID: nativeEngineTestAccount.id
        )
        let second = try await engine.searchThreads(
            query: query,
            pageToken: first.nextPageToken,
            limit: 25,
            accountID: nativeEngineTestAccount.id
        )

        #expect(first.threads.map(\.id) == ["thread-b", "thread-a"])
        #expect(first.nextPageToken == "search-page-2")
        #expect(second.threads.map(\.id) == ["thread-c"])
        #expect(second.nextPageToken == nil)
        #expect(await service.listCalls == [
            SearchGmailServiceStub.ListCall(
                query: query, pageToken: nil, maxResults: 25,
                includeSpamTrash: false
            ),
            SearchGmailServiceStub.ListCall(
                query: query, pageToken: "search-page-2", maxResults: 25,
                includeSpamTrash: false
            ),
        ])
        #expect(await service.metadataFetchedThreadIDs.sorted() == [
            "thread-a", "thread-b", "thread-c",
        ])
        #expect(await service.fetchedThreadIDs.isEmpty)
    }

    @Test func newestAllMailSkipsCachedSentRowsAndLoadsRemoteArchive() async throws {
        let persistence = try seededNativeEnginePersistence(historyID: "100", needsFullSync: false)
        let mapper = MailSyncMapper()
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        for index in 0..<51 {
            let timestamp = 1_718_200_000 - (index * 86_400)
            let raw = makeRawThread(
                id: "cached-sent-\(index)",
                historyID: "\(100 - index)",
                messageID: "cached-sent-message-\(index)",
                labels: ["SENT"],
                internalDate: "\(timestamp * 1_000)",
                dateHeader: dateFormatter.string(
                    from: Date(timeIntervalSince1970: TimeInterval(timestamp))
                )
            )
            try persistence.upsertSyncedThread(mapper.snapshot(
                from: raw,
                accountID: nativeEngineTestAccount.id,
                fetchEpoch: try persistence.beginSyncRead()
            ))
        }
        let archived = makeRawThread(
            id: "missing-archived",
            historyID: "101",
            messageID: "missing-archived-message",
            labels: ["IMPORTANT"],
            internalDate: "1718150000000",
            dateHeader: dateFormatter.string(
                from: Date(timeIntervalSince1970: 1_718_150_000)
            )
        )
        let service = RecordingSyncService(
            threadPagesByLabel: [
                "UNKNOWN": [
                    try decodeNativeEngineThreadPage(
                        nextPageToken: nil,
                        threadIDs: ["missing-archived"]
                    ),
                ],
            ],
            rawThreads: ["missing-archived": archived]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("all-mail-archive-frontier"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let newest = try await engine.threadPage(
            in: .allMail,
            direction: .newest,
            limit: 50
        )

        #expect(newest.threads.map(\.id) == ["missing-archived"])
        #expect(!newest.threads.contains { $0.id.hasPrefix("cached-sent-") })
        #expect(await service.calls == [
            "listThreads:UNKNOWN:nil",
            "fetchThread:missing-archived",
        ])
    }

    @Test func nativeEngineStartRunsSyncAndThreadsReadFromPersistence() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058"), makeActive: true)
        let service = RecordingSyncService(
            threadPages: [try decodeNativeEngineThreadPage(nextPageToken: nil, threadIDs: ["thread-1"])],
            rawThreads: [
                "thread-1": makeRawThread(
                    id: "thread-1",
                    historyID: "100",
                    messageID: "msg-1",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                )
            ]
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("sync-read"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )
        let interrupted = DraftSaveRequest(
            draftID: "interrupted-at-launch", mode: .compose, threadID: nil,
            replyToRFCMessageID: nil, to: [], cc: [], bcc: [],
            subject: "Preserve", bodyHTML: "<p>Preserve</p>"
        )
        _ = try persistence.upsertDraft(
            accountID: "acct-1", request: interrupted, syncState: .dirty
        )
        let context = persistence.newBackgroundContext()
        try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
            request.predicate = NSPredicate(format: "draftID == %@", interrupted.draftID)
            let draft = try #require(try context.fetch(request).first)
            draft.setValue("creating", forKey: "syncState")
            draft.setValue(UUID().uuidString, forKey: "pendingOperationRequestID")
            try context.save()
        }

        try await engine.start()

        let threadIDs = try await engine.threads(in: Mailbox.inbox).map { $0.id }
        let messageIDs = try await engine.messages(threadID: "thread-1").map { $0.gmailMessageID }

        #expect(threadIDs == ["thread-1"])
        #expect(messageIDs == ["msg-1"])
        #expect(try persistence.draft(
            accountID: "acct-1", draftID: interrupted.draftID
        )?.syncState == .createUncertain)
    }

    @Test func nativeEngineHeartbeatDrainsQueueThenUnsnoozesThenSyncsPerAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(nativeEngineTestAccount, makeActive: true)
        try persistence.upsertSyncedThread(nativeAttachmentSnapshot())

        // Simulate a mutation left mid-flight by a previous crash: the
        // action was enqueued and claimed (flipped to "running") by a
        // process that died before it could execute or complete it.
        _ = try persistence.enqueueAction(
            accountID: nativeEngineTestAccount.id,
            kind: .archive,
            targetID: "thread-1",
            dedupeKey: "archive:thread-1",
            payload: NativeUserActionPayload(threadID: "thread-1", messageIDs: ["msg-1"], until: nil)
        )
        _ = try persistence.claimReadyActions(now: Date(), limit: 10)

        // An already-expired snooze so the heartbeat's unsnooze sweep has
        // something to wake.
        try persistence.upsertSnoozedItem(
            accountID: nativeEngineTestAccount.id,
            threadID: "thread-1",
            until: Date(timeIntervalSince1970: 100)
        )

        let service = HeartbeatOrderingGmailServiceStub()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("heartbeat-order"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in service }
        )

        try await engine.start()

        // Order is load-bearing: the crash-recovered archive action drains
        // (and actually executes against Gmail) before the expired snooze
        // wakes, which in turn happens before sync pulls server state.
        #expect(await service.calls == [.archive, .unsnooze, .sync])
    }

    @Test func nativeEngineObserveEventsForwardsSyncEvents() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let forwarded = ForwardedEventRecorder()
        let source = SyncEventSourceProbe()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("event-forwarding"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in NativeGmailServiceStub() },
            syncEventObserverRegistrar: { callback in
                source.register(callback)
            }
        )

        engine.observeEvents { event in
            forwarded.record(event)
        }
        source.emit(EngineEvent(kind: .syncCompleted, accountID: "acct-1", threadID: nil, newCount: 2))
        source.emit(EngineEvent(kind: .emailUpdated, accountID: "acct-1", threadID: "thread-1", newCount: nil))

        #expect(forwarded.events == [
            EngineEvent(kind: .syncCompleted, accountID: "acct-1", threadID: nil, newCount: 2),
            EngineEvent(kind: .emailUpdated, accountID: "acct-1", threadID: "thread-1", newCount: nil),
        ])
    }

    @Test func nativeEngineDefaultObserveEventsRegistersBeforeImmediateSync() async throws {
        let persistence = try seededNativeEnginePersistence(historyID: "100", needsFullSync: false)
        let service = RecordingSyncService(
            historyPages: [
                try decodeHistoryPage(
                    historyID: "120",
                    nextPageToken: nil,
                    history: [[
                        "id": "hist-1",
                        "messagesAdded": [[
                            "message": [
                                "id": "msg-2",
                                "threadId": "thread-2",
                            ],
                        ]],
                    ]]
                ),
            ],
            rawThreads: [
                "thread-2": makeRawThread(
                    id: "thread-2",
                    historyID: "120",
                    messageID: "msg-2",
                    labels: ["INBOX"],
                    internalDate: "1718114400000",
                    dateHeader: "Tue, 11 Jun 2024 12:00:00 +0000"
                ),
            ]
        )
        let syncEngine = NativeMailSyncEngine(persistence: persistence, serviceFactory: { _ in service })
        let forwarded = ForwardedEventRecorder()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("default-observer"),
            gmailServiceFactory: { _ in NativeGmailServiceStub() },
            syncEngine: syncEngine
        )

        engine.observeEvents { event in
            forwarded.record(event)
        }
        try await syncEngine.sync(account: nativeEngineTestAccount)

        #expect(forwarded.events == [
            EngineEvent(kind: .syncStart, accountID: nativeEngineTestAccount.id, threadID: nil, newCount: nil),
            EngineEvent(kind: .emailUpdated, accountID: nativeEngineTestAccount.id, threadID: "thread-2", newCount: nil),
            EngineEvent(kind: .newMail, accountID: nativeEngineTestAccount.id, threadID: "thread-2", newCount: 1),
            EngineEvent(kind: .syncCompleted, accountID: nativeEngineTestAccount.id, threadID: nil, newCount: 1),
        ])
    }

    @Test func nativeEngineAttachmentsReadFromPersistence() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(nativeEngineTestAccount, makeActive: true)
        try persistence.upsertSyncedThread(nativeAttachmentSnapshot())
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("attachments"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { _ in NativeGmailServiceStub() }
        )

        let attachments = try await engine.attachments(messageID: "msg-1")

        #expect(attachments == [
            MessageAttachment(
                id: "att-1",
                messageID: "msg-1",
                filename: "report.pdf",
                mimeType: "application/pdf",
                sizeBytes: 1024
            )
        ])
    }

    @Test func nativeEngineSmokeFetchUsesPersistedActiveAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeNativeSmokeStore("smoke")
        defer { tokenStore.clear(email: "person@example.com") }
        let recorder = SmokeRecorder()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: nativeSmokeOAuthParameters(
                    accessToken: "access-secret",
                    refreshToken: "refresh-secret",
                    idToken: nativeSmokeIDToken(
                        email: "Person@Example.com",
                        name: "Person Example",
                        subject: "google-subject-1"
                    )
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { account in
                recorder.record(account)
                return NativeGmailServiceStub()
            }
        )

        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await oauthClient.debugPendingState())"
        _ = try await engine.finishOAuth(callbackURL: callback)
        let snapshot = try await engine.debugFetchActiveAccountSmokeData()

        #expect(recorder.recordedEmails == ["Person@Example.com"])
        #expect(snapshot.accountEmail == "Person@Example.com")
        #expect(snapshot.profileEmail == "person@example.com")
        #expect(snapshot.labelIDs == ["INBOX", "Label_1"])
    }

    @Test func productionGmailCompositionRefreshesOnceAndRetriesA401ExactlyOnce() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let account = Account(
            id: "acct-refresh",
            email: "person@example.com",
            displayName: nil,
            avatarColor: "#505058"
        )
        try persistence.upsertAccount(account, makeActive: true)
        let tokenStore = makeNativeSmokeStore("production-refresh")
        try tokenStore.store(
            OAuthTokenPair(accessToken: "stale-access", refreshToken: "refresh-secret"),
            email: account.email
        )
        defer { tokenStore.clear(email: account.email) }

        let refreshes = RefreshAttemptRecorder()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { request in
            await refreshes.response(for: request)
        }
        let probe = NativeEngineURLProtocolProbe(expectedAuthorization: "Bearer fresh-access")
        NativeEngineURLProtocol.install(probe)
        defer { NativeEngineURLProtocol.uninstall() }
        // Production Gmail traffic uses its own session, which (unlike
        // URLSession.shared) never sees URLProtocol.registerClass. Keep the
        // production configuration and route it through the probe.
        let configuration = URLSessionGmailHTTPTransport.makeGmailSessionConfiguration()
        configuration.protocolClasses = [NativeEngineURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { account in
                GmailService(
                    account: account,
                    tokenStore: tokenStore,
                    transport: URLSessionGmailHTTPTransport(session: session),
                    tokenRefresher: { email in try await oauthClient.refreshAccessToken(email: email) }
                )
            }
        )

        let identities = try await engine.identities()

        #expect(identities.map(\.email) == [account.email])
        #expect(await refreshes.count == 1)
        #expect(probe.observedPaths == [
            "/gmail/v1/users/me/settings/sendAs",
            "/gmail/v1/users/me/settings/sendAs",
        ])
    }

    @Test func nativeEngineSmokeFailsBeforeNetworkWithoutActiveAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let recorder = SmokeRecorder()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("missing-account"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { account in
                recorder.record(account)
                return NativeGmailServiceStub()
            }
        )

        await #expect(throws: GmailServiceError.missingAccount) {
            _ = try await engine.debugFetchActiveAccountSmokeData()
        }
        #expect(recorder.recordedEmails.isEmpty)
    }

    @Test func nativeEngineCustomOAuthRequiresExplicitGmailServiceFactory() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let oauthStore = makeNativeSmokeStore("oauth-store")
        let initializerStore = makeNativeSmokeStore("initializer-store")
        defer {
            oauthStore.clear(email: "person@example.com")
            initializerStore.clear(email: "person@example.com")
        }
        let oauthClient = NativeOAuthClient(
            tokenStore: oauthStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: nativeSmokeOAuthParameters(
                    accessToken: "oauth-store-access-token",
                    refreshToken: "refresh-secret",
                    idToken: nativeSmokeIDToken(
                        email: "Person@Example.com",
                        name: "Person Example",
                        subject: "google-subject-2"
                    )
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: initializerStore,
            oauthClient: oauthClient
        )

        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=auth-code-456&state=\(try await oauthClient.debugPendingState())"
        _ = try await engine.finishOAuth(callbackURL: callback)

        await #expect(throws: NativeZenMailEngineError.customOAuthRequiresExplicitGmailServiceFactory) {
            _ = try await engine.debugFetchActiveAccountSmokeData()
        }
    }

    @Test func reauthenticationPausesOnlyTheMatchingAccountAndEmitsItsID() async throws {
        let persistence = try reauthSeededPersistence()
        let scheduler = NativeSyncScheduler(timer: ManualEngineSyncTimer())
        let calls = EngineAccountCallRecorder()
        let events = ForwardedEventRecorder()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("reauth-routing"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { account in
                ReauthRoutingGmailService(account: account, failure: account.id == "acct-A" ? .matchingReauth : .none, calls: calls)
            },
            syncScheduler: scheduler
        )
        engine.observeEvents { events.record($0) }

        try await engine.start()

        #expect(await calls.values == ["acct-A", "acct-B"])
        #expect(await scheduler.isPaused(accountID: "acct-A"))
        #expect(!(await scheduler.isPaused(accountID: "acct-B")))
        #expect(events.events.filter { $0.kind == .reauthRequired } == [
            EngineEvent(kind: .reauthRequired, accountID: "acct-A", threadID: nil, newCount: nil)
        ])
        await scheduler.stop()
    }

    @Test func reauthenticationForAnotherEmailDoesNotPauseOrEmit() async throws {
        let persistence = try reauthSeededPersistence()
        let scheduler = NativeSyncScheduler(timer: ManualEngineSyncTimer())
        let calls = EngineAccountCallRecorder()
        let events = ForwardedEventRecorder()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeNativeSmokeStore("reauth-mismatch"),
            oauthClient: nativeUnusedOAuthClient(),
            gmailServiceFactory: { account in
                ReauthRoutingGmailService(account: account, failure: account.id == "acct-A" ? .mismatchedReauth : .none, calls: calls)
            },
            syncScheduler: scheduler
        )
        engine.observeEvents { events.record($0) }

        try await engine.start()

        #expect(await calls.values == ["acct-A", "acct-B"])
        #expect(!(await scheduler.isPaused(accountID: "acct-A")))
        #expect(events.events.allSatisfy { $0.kind != .reauthRequired })
        await scheduler.stop()
    }

    @Test func reconnectMismatchDoesNotMutateAccountsOrActiveAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let active = Account(id: "active-subject", email: "active@example.com", displayName: nil, avatarColor: "#505058")
        let reconnecting = Account(id: "expected-subject", email: "expected@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(active, makeActive: true)
        try persistence.upsertAccount(reconnecting, makeActive: false)
        let beforeAccounts = try persistence.accounts()
        let store = makeNativeSmokeStore("engine-reconnect-mismatch")
        defer { store.clear(email: "wrong@example.com") }
        let oauthClient = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { request in
            OIDTokenResponse(request: request, parameters: nativeSmokeOAuthParameters(
                accessToken: "access-secret",
                refreshToken: "refresh-secret",
                idToken: nativeSmokeIDToken(email: "wrong@example.com", name: "Wrong", subject: "wrong-subject")
            ))
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: store,
            oauthClient: oauthClient,
            gmailServiceFactory: { _ in NativeGmailServiceStub() }
        )
        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=code&state=\(try await oauthClient.debugPendingState())"

        await #expect(throws: ZenMailEngineReconnectError.accountMismatch) {
            _ = try await engine.finishReconnectOAuth(callbackURL: callback, expectedAccountID: reconnecting.id)
        }
        #expect(try persistence.accounts() == beforeAccounts)
        #expect(try persistence.activeAccountID() == active.id)
    }

    @Test func reconnectingNonActiveAccountPreservesTheActiveAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let active = Account(id: "active-subject", email: "active@example.com", displayName: nil, avatarColor: "#505058")
        let reconnecting = Account(id: "expected-subject", email: "expected@example.com", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(active, makeActive: true)
        try persistence.upsertAccount(reconnecting, makeActive: false)
        let store = makeNativeSmokeStore("engine-reconnect-correct")
        defer { store.clear(email: reconnecting.email) }
        let oauthClient = NativeOAuthClient(
            tokenStore: store,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { request in
            OIDTokenResponse(request: request, parameters: nativeSmokeOAuthParameters(
                accessToken: "access-secret",
                refreshToken: "refresh-secret",
                idToken: nativeSmokeIDToken(email: reconnecting.email, name: "Reconnected", subject: reconnecting.id)
            ))
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: store,
            oauthClient: oauthClient,
            gmailServiceFactory: { _ in NativeGmailServiceStub() }
        )
        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=code&state=\(try await oauthClient.debugPendingState())"

        let result = try await engine.finishReconnectOAuth(callbackURL: callback, expectedAccountID: reconnecting.id)

        #expect(result.id == reconnecting.id)
        #expect(try persistence.activeAccountID() == active.id)
        #expect(try persistence.accounts().first(where: { $0.id == reconnecting.id })?.displayName == "Reconnected")
    }
}

private struct LabelListingGmailServiceStub: NativeGmailAccountService {
    let prefix: String
    var inboxUnreadCount: Int?
    var fetchLabelFails = false

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "Inbox", "type": "system"],
                ["id": "CATEGORY_PROMOTIONS", "name": "Promotions", "type": "system"],
                ["id": "shared", "name": "\(prefix)/Receipts", "type": "user"],
                ["id": "missing-name", "type": "user"],
                ["name": "missing-id", "type": "user"],
            ],
        ])
    }
    func fetchLabel(id: String) async throws -> GTLRGmail_Label {
        guard !fetchLabelFails else { throw CancellationError() }
        let unreadCount = id == "INBOX" ? (inboxUnreadCount ?? 0) : 7
        return GTLRGmail_Label(json: [
            "id": id,
            "threadsUnread": unreadCount,
            "color": [
                "backgroundColor": "#5399f8",
                "textColor": "#ffffff",
            ],
        ])
    }
    func listRawThreadPage(
        labelIDs: [String], maxResults: Int?, pageToken: String?, query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        try decodeNativeEngineThreadPage(nextPageToken: nil, threadIDs: [])
    }
    func fetchRawThread(id: String) async throws -> GmailRawThread { throw CancellationError() }
    func listRawHistoryPage(
        startHistoryID: UInt64, pageToken: String?, historyTypes: [String]
    ) async throws -> GmailRawHistoryPage {
        throw CancellationError()
    }
}

private actor SearchGmailServiceStub: NativeGmailAccountService {
    struct ListCall: Equatable, Sendable {
        let query: String?
        let pageToken: String?
        let maxResults: Int?
        let includeSpamTrash: Bool
    }

    let firstPage: GmailRawThreadPage
    let secondPage: GmailRawThreadPage
    let rawThreads: [String: GmailRawThread]
    private(set) var listCalls: [ListCall] = []
    private(set) var fetchedThreadIDs: [String] = []
    private(set) var metadataFetchedThreadIDs: [String] = []

    init(
        firstPage: GmailRawThreadPage,
        secondPage: GmailRawThreadPage,
        rawThreads: [String: GmailRawThread]
    ) {
        self.firstPage = firstPage
        self.secondPage = secondPage
        self.rawThreads = rawThreads
    }

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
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
        listCalls.append(ListCall(
            query: query,
            pageToken: pageToken,
            maxResults: maxResults,
            includeSpamTrash: includeSpamTrash
        ))
        return pageToken == nil ? firstPage : secondPage
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        fetchedThreadIDs.append(id)
        return try #require(rawThreads[id])
    }

    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread {
        metadataFetchedThreadIDs.append(id)
        return try #require(rawThreads[id])
    }

    func listRawHistoryPage(
        startHistoryID: UInt64,
        pageToken: String?,
        historyTypes: [String]
    ) async throws -> GmailRawHistoryPage {
        throw CancellationError()
    }
}

private func reauthSeededPersistence() throws -> MailPersistenceController {
    let persistence = try MailPersistenceController(inMemory: true)
    for account in [
        Account(id: "acct-A", email: "a@example.com", displayName: nil, avatarColor: "#505058"),
        Account(id: "acct-B", email: "b@example.com", displayName: nil, avatarColor: "#505058"),
    ] {
        try persistence.upsertAccount(account, makeActive: account.id == "acct-A")
        try persistence.markAccountSynced(accountID: account.id, historyID: "1", needsFullSync: false)
    }
    return persistence
}

private enum ReauthRoutingFailure: Sendable {
    case none
    case matchingReauth
    case mismatchedReauth
}

private struct ReauthRoutingGmailService: NativeGmailAccountService {
    let account: Account
    let failure: ReauthRoutingFailure
    let calls: EngineAccountCallRecorder

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { GTLRGmail_ListLabelsResponse() }
    func listRawThreadPage(labelIDs: [String], maxResults: Int?, pageToken: String?, query: String?, includeSpamTrash: Bool) async throws -> GmailRawThreadPage {
        try decodeNativeEngineThreadPage(nextPageToken: nil, threadIDs: [])
    }
    func fetchRawThread(id: String) async throws -> GmailRawThread { throw CancellationError() }
    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        await calls.record(account.id)
        switch failure {
        case .none:
            return try decodeHistoryPage(historyID: "2", nextPageToken: nil, history: [])
        case .matchingReauth:
            throw GmailServiceError.reauthRequired(account.email)
        case .mismatchedReauth:
            throw GmailServiceError.reauthRequired("different@example.com")
        }
    }
}

private actor EngineAccountCallRecorder {
    private(set) var values: [Account.ID] = []
    func record(_ accountID: Account.ID) { values.append(accountID) }
}

private actor ManualEngineSyncTimer: NativeSyncTimer {
    func sleep(for interval: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(3_600))
    }
}

private final class SmokeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func record(_ account: Account) {
        lock.lock()
        storage.append(account.email)
        lock.unlock()
    }

    var recordedEmails: [String] {
        lock.lock()
        let emails = storage
        lock.unlock()
        return emails
    }
}

private final class ForwardedEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [EngineEvent] = []

    func record(_ event: EngineEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    var events: [EngineEvent] {
        lock.lock()
        let events = storage
        lock.unlock()
        return events
    }
}

private final class SyncEventSourceProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var observer: (@Sendable (EngineEvent) -> Void)?

    func register(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        lock.lock()
        self.observer = observer
        lock.unlock()
    }

    func emit(_ event: EngineEvent) {
        lock.lock()
        let observer = observer
        lock.unlock()
        observer?(event)
    }
}

private struct NativeGmailServiceStub: NativeGmailAccountService {
    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": "person@example.com",
            "historyId": "12345",
        ])
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        GTLRGmail_ListLabelsResponse(json: [
            "labels": [
                ["id": "INBOX", "name": "INBOX", "type": "system"],
                ["id": "Label_1", "name": "Receipts", "type": "user"],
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
        try decodeNativeEngineThreadPage(nextPageToken: nil, threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw CancellationError()
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        try decodeHistoryPage(historyID: "\(startHistoryID)", nextPageToken: nil, history: [])
    }
}

/// Records which phase of the heartbeat touched Gmail, in call order:
/// `.archive`/`.unsnooze` from `batchModifyMessages` (action-queue
/// execution), `.sync` from `listRawThreadPage` (sync). Distinguishing
/// archive vs. unsnooze by their label deltas avoids needing a separate
/// recorder per collaborator to prove heartbeat ordering.
private actor HeartbeatOrderingGmailServiceStub: NativeGmailAccountService, NativeGmailActionService {
    enum RecordedCall: Equatable {
        case archive
        case unsnooze
        case sync
    }

    private(set) var calls: [RecordedCall] = []

    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": "person@example.com",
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
        // Full sync now sweeps INBOX/SENT/DRAFT/SPAM/TRASH, but this stub only
        // cares about proving heartbeat *ordering* (archive -> unsnooze ->
        // sync), so it records just the first list call rather than one per
        // label.
        if calls.last != .sync {
            calls.append(.sync)
        }
        return try decodeNativeEngineThreadPage(nextPageToken: nil, threadIDs: [])
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw CancellationError()
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        throw CancellationError()
    }

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        if removeLabelIDs.contains("INBOX") {
            calls.append(.archive)
        } else if addLabelIDs.contains("INBOX") {
            calls.append(.unsnooze)
        }
    }
}

extension RecordingSyncService: NativeGmailAccountService {
    func fetchProfile() async throws -> GTLRGmail_Profile {
        GTLRGmail_Profile(json: [
            "emailAddress": "person@example.com",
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
}

private func makeNativeSmokeStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-native-smoke-access-\(tag)-\(run)",
        refreshService: "zenmail-native-smoke-refresh-\(tag)-\(run)"
    )
}

private func nativeSmokeIDToken(email: String, name: String, subject: String) -> String {
    let header = #"{"alg":"none","typ":"JWT"}"#
    let now = Int(Date().timeIntervalSince1970)
    let payload = """
    {"iss":"https://accounts.google.com","aud":"123-abc.apps.googleusercontent.com","exp":\(now + 3600),"iat":\(now),"email":"\(email)","name":"\(name)","sub":"\(subject)"}
    """
    return "\(nativeSmokeBase64URL(header)).\(nativeSmokeBase64URL(payload))."
}

private func nativeSmokeBase64URL(_ value: String) -> String {
    Data(value.utf8)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func decodeNativeEngineThreadPage(nextPageToken: String?, threadIDs: [String]) throws -> GmailRawThreadPage {
    var json: [String: Any] = [
        "threads": threadIDs.map { ["id": $0] },
    ]
    if let nextPageToken {
        json["nextPageToken"] = nextPageToken
    }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(GmailRawThreadPage.self, from: data)
}

private func nativeSmokeOAuthParameters(
    accessToken: String,
    refreshToken: String?,
    idToken: String
) -> [String: NSObject & NSCopying] {
    var parameters: [String: NSObject & NSCopying] = [
        "access_token": accessToken as NSString,
        "token_type": "Bearer" as NSString,
        "expires_in": 3600 as NSNumber,
        "id_token": idToken as NSString,
    ]
    if let refreshToken {
        parameters["refresh_token"] = refreshToken as NSString
    }
    return parameters
}

private func nativeUnusedOAuthClient() -> NativeOAuthClient {
    NativeOAuthClient(
        tokenStore: makeNativeSmokeStore("unused-oauth"),
        configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
    ) { tokenRequest in
        Issue.record("token exchange should not run in native smoke tests: \(tokenRequest)")
        throw CancellationError()
    }
}

private final class NativeEngineURLProtocolProbe: @unchecked Sendable {
    private let expectedAuthorization: String
    private let lock = NSLock()
    private var storage: [String] = []

    init(expectedAuthorization: String) {
        self.expectedAuthorization = expectedAuthorization
    }

    func response(for request: URLRequest) -> (HTTPURLResponse, Data) {
        let path = request.url?.path() ?? ""
        let authorization = request.value(forHTTPHeaderField: "Authorization")

        lock.lock()
        storage.append(path)
        lock.unlock()

        guard authorization == expectedAuthorization else {
            return (
                HTTPURLResponse(
                    url: request.url ?? URL(string: "https://gmail.googleapis.com/")!,
                    statusCode: 401,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"error":{"code":401,"message":"Invalid Credentials"}}"#.utf8)
            )
        }

        switch path {
        case "/gmail/v1/users/me/profile":
            return (
                HTTPURLResponse(
                    url: request.url ?? URL(string: "https://gmail.googleapis.com/")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"emailAddress":"person@example.com","historyId":"12345"}"#.utf8)
            )
        case "/gmail/v1/users/me/labels":
            return (
                HTTPURLResponse(
                    url: request.url ?? URL(string: "https://gmail.googleapis.com/")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"},{"id":"Label_1","name":"Receipts","type":"user"}]}"#.utf8)
            )
        case "/gmail/v1/users/me/settings/sendAs":
            return (
                HTTPURLResponse(
                    url: request.url ?? URL(string: "https://gmail.googleapis.com/")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"sendAs":[{"sendAsEmail":"person@example.com","displayName":"Person","isPrimary":true,"isDefault":true,"verificationStatus":"accepted","signature":""}]}"#.utf8)
            )
        default:
            return (
                HTTPURLResponse(
                    url: request.url ?? URL(string: "https://gmail.googleapis.com/")!,
                    statusCode: 404,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"error":{"code":404,"message":"missing fixture"}}"#.utf8)
            )
        }
    }

    var observedPaths: [String] {
        lock.lock()
        let paths = storage
        lock.unlock()
        return paths
    }
}

private actor RefreshAttemptRecorder {
    private(set) var count = 0

    func response(for request: OIDTokenRequest) -> OIDTokenResponse {
        count += 1
        return OIDTokenResponse(
            request: request,
            parameters: [
                "access_token": "fresh-access" as NSString,
                "token_type": "Bearer" as NSString,
                "expires_in": 3_600 as NSNumber,
            ]
        )
    }
}

private let nativeEngineTestAccount = Account(id: "acct-1", email: "person@example.com", displayName: nil, avatarColor: "#505058")

private func seededNativeEnginePersistence(historyID: String?, needsFullSync: Bool) throws -> MailPersistenceController {
    let persistence = try MailPersistenceController(inMemory: true)
    try persistence.upsertAccount(nativeEngineTestAccount, makeActive: true)
    try persistence.markAccountSynced(accountID: nativeEngineTestAccount.id, historyID: historyID, needsFullSync: needsFullSync)
    return persistence
}

private func seedUnreadInboxThreads(
    count: Int,
    persistence: MailPersistenceController
) throws {
    for index in 0..<count {
        try persistence.upsertSyncedThread(MailSyncThreadSnapshot(
            accountID: nativeEngineTestAccount.id,
            threadID: "cached-unread-\(index)",
            historyID: "\(index + 1)",
            subject: "Unread \(index)",
            snippet: "",
            labels: ["INBOX", "UNREAD"],
            categories: [],
            unread: true,
            starred: false,
            archived: false,
            lastMessageAt: Date(timeIntervalSince1970: TimeInterval(index + 1)),
            messages: [],
            attachments: []
        ))
    }
}

private func nativeAttachmentSnapshot() -> MailSyncThreadSnapshot {
    MailSyncThreadSnapshot(
        accountID: nativeEngineTestAccount.id,
        threadID: "thread-1",
        historyID: "100",
        subject: "Status update",
        snippet: "Attached",
        labels: ["INBOX"],
        categories: [],
        unread: false,
        starred: false,
        archived: false,
        lastMessageAt: Date(timeIntervalSince1970: 1_718_114_400),
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: "msg-1",
                threadID: "thread-1",
                rfcMessageID: "<msg-1@example.test>",
                inReplyTo: nil,
                references: [],
                senderName: "Ada Lovelace",
                senderEmail: "ada@example.com",
                recipients: [],
                date: Date(timeIntervalSince1970: 1_718_114_400),
                subject: "Status update",
                bodyPreview: "Attached",
                bodyHTML: "<p>Attached</p>",
                bodyText: "Attached",
                sanitizedHTML: "<p>Attached</p>",
                labels: ["INBOX"]
            ),
        ],
        attachments: [
            MailSyncAttachmentSnapshot(
                gmailMessageID: "msg-1",
                attachmentID: "att-1",
                filename: "report.pdf",
                mimeType: "application/pdf",
                sizeBytes: 1024,
                contentID: nil,
                inline: false
            ),
        ]
    )
}

private func nativeLabelSnapshot() -> MailSyncThreadSnapshot {
    let base = nativeAttachmentSnapshot()
    return MailSyncThreadSnapshot(
        accountID: base.accountID,
        threadID: "thread-label",
        historyID: base.historyID,
        subject: base.subject,
        snippet: base.snippet,
        labels: ["INBOX", "Label_Projects"],
        categories: base.categories,
        unread: base.unread,
        starred: base.starred,
        archived: base.archived,
        lastMessageAt: base.lastMessageAt,
        // Gmail thread labels are the union of message labels, so the label lives on a message.
        messages: base.messages.map { message in
            MailSyncMessageSnapshot(
                gmailMessageID: message.gmailMessageID,
                threadID: "thread-label",
                rfcMessageID: message.rfcMessageID,
                inReplyTo: message.inReplyTo,
                references: message.references,
                senderName: message.senderName,
                senderEmail: message.senderEmail,
                recipients: message.recipients,
                date: message.date,
                subject: message.subject,
                bodyPreview: message.bodyPreview,
                bodyHTML: message.bodyHTML,
                bodyText: message.bodyText,
                sanitizedHTML: message.sanitizedHTML,
                labels: ["INBOX", "Label_Projects"]
            )
        },
        attachments: base.attachments
    )
}

private final class NativeEngineURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var probe: NativeEngineURLProtocolProbe?

    static func install(_ probe: NativeEngineURLProtocolProbe) {
        lock.lock()
        self.probe = probe
        lock.unlock()
        URLProtocol.registerClass(Self.self)
    }

    static func uninstall() {
        URLProtocol.unregisterClass(Self.self)
        lock.lock()
        probe = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "gmail.googleapis.com"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        let probe = Self.probe
        Self.lock.unlock()

        guard let probe else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        let (response, body) = probe.response(for: request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
