// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native OAuth Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppAuth
import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeOAuthEngineTests {
    @Test func finishOAuthPersistsSignedInAccountAndMarksItActive() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("persisted-account")
        defer { tokenStore.clear(email: "person@example.com") }

        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: engineOAuthParameters(
                    accessToken: "access-secret",
                    refreshToken: "refresh-secret",
                    idToken: makeEngineIDToken(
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
            oauthClient: oauthClient
        )

        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await oauthClient.debugPendingState())"

        let account = try await engine.finishOAuth(callbackURL: callback)
        let accounts = try await engine.accounts()
        let activeAccountID = try await engine.activeAccountID()

        #expect(account.id == "google-subject-1")
        #expect(accounts == [account])
        #expect(activeAccountID == account.id)
    }

    @Test func finishOAuthPersistsAndSelectsASecondAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("secondary-account")
        let primary = makeEngineAccount(
            id: "google-primary-subject",
            email: "primary@example.com",
            name: "Primary"
        )
        let targetIdentityToken = makeEngineIDToken(
            email: "secondary@example.com",
            name: "Secondary",
            subject: "google-secondary-subject"
        )
        defer {
            tokenStore.clear(email: primary.email)
            tokenStore.clear(email: "secondary@example.com")
        }
        try persistence.upsertAccount(primary, makeActive: true)

        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
        ) { tokenRequest in
            OIDTokenResponse(
                request: tokenRequest,
                parameters: engineOAuthParameters(
                    accessToken: "secondary-access-secret",
                    refreshToken: "secondary-refresh-secret",
                    idToken: targetIdentityToken
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient
        )

        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=auth-code-123&state=\(try await oauthClient.debugPendingState())"
        let secondary = try await engine.finishOAuth(callbackURL: callback)

        #expect(secondary.id == "google-secondary-subject")
        #expect(try await engine.accounts().contains(secondary))
        #expect(try await engine.activeAccountID() == secondary.id)
    }

    @Test func switchAccountPromotesTheRequestedStoredAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeEngineStore("switch-valid"),
            oauthClient: makeUnusedOAuthClient()
        )
        let first = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let second = makeEngineAccount(id: "acc-2", email: "two@example.com", name: "Two")

        try persistence.upsertAccount(first, makeActive: true)
        try persistence.upsertAccount(second, makeActive: false)

        try await engine.switchAccount(id: second.id)

        #expect(try await engine.activeAccountID() == second.id)
        #expect(try persistence.accounts() == [first, second])
    }

    @Test func switchAccountUnknownIDThrowsAndKeepsPreviousActiveAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: makeEngineStore("switch-missing"),
            oauthClient: makeUnusedOAuthClient()
        )
        let first = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let second = makeEngineAccount(id: "acc-2", email: "two@example.com", name: "Two")

        try persistence.upsertAccount(first, makeActive: true)
        try persistence.upsertAccount(second, makeActive: false)

        do {
            try await engine.switchAccount(id: "missing-account")
            Issue.record("switchAccount should throw for an unknown account id")
        } catch MailPersistenceError.accountNotFound(let id) {
            #expect(id == "missing-account")
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        #expect(try await engine.activeAccountID() == first.id)
    }

    @Test func removalDeletesCredentialsHandsOffActiveAccountAndIsIdempotent() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-account")
        let first = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let second = makeEngineAccount(id: "acc-2", email: "two@example.com", name: "Two")
        defer { tokenStore.clear(email: second.email) }
        try persistence.upsertAccount(first, makeActive: true)
        try persistence.upsertAccount(second, makeActive: false)
        try tokenStore.store(.init(accessToken: "one-a", refreshToken: "one-r"), email: first.email)
        try tokenStore.store(.init(accessToken: "two-a", refreshToken: "two-r"), email: second.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: makeUnusedOAuthClient()
        )
        let observed = EngineEventRecorder()
        engine.observeEvents { event in observed.record(event) }

        let result = try await engine.removeAccount(id: first.id)
        let repeated = try await engine.removeAccount(id: first.id)

        #expect(result == AccountRemovalResult(accounts: [second], activeAccountID: second.id, removed: true))
        #expect(repeated == AccountRemovalResult(accounts: [second], activeAccountID: second.id, removed: false))
        #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
            _ = try tokenStore.tokens(email: first.email)
        }
        #expect(try tokenStore.tokens(email: second.email).accessToken == "two-a")
        #expect(observed.events.count == 1)
        #expect(observed.events.first?.kind == .emailUpdated)
    }

    @Test func removingLastAccountReturnsSignedOutResult() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-last")
        let account = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "one-a", refreshToken: "one-r"), email: account.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: makeUnusedOAuthClient()
        )

        let result = try await engine.removeAccount(id: account.id)

        #expect(result == AccountRemovalResult(accounts: [], activeAccountID: nil, removed: true))
    }

    @Test func persistenceFailureLeavesAccountRetryableAndClearsSchedulerPause() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-retry")
        let scheduler = NativeSyncScheduler()
        let failure = RemovalFailureGate()
        let account = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "one-a", refreshToken: "one-r"), email: account.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: makeUnusedOAuthClient(),
            syncScheduler: scheduler,
            removePersistedAccount: { id in
                if failure.consumeFailure() { throw CocoaError(.fileWriteUnknown) }
                return try persistence.removeAccount(id: id)
            }
        )

        await #expect(throws: (any Error).self) { try await engine.removeAccount(id: account.id) }
        #expect(try persistence.accounts() == [account])
        #expect(await scheduler.isPaused(accountID: account.id) == false)

        #expect(try await engine.removeAccount(id: account.id).removed)
    }

    @Test func removalWaitsForInFlightSchedulerWorkBeforeDeletingAnything() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-drain")
        let scheduler = NativeSyncScheduler()
        let gate = EngineSyncGate()
        let syncRecorder = SchedulerAccountRecorder()
        let first = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let second = makeEngineAccount(id: "acc-2", email: "two@example.com", name: "Two")
        defer { tokenStore.clear(email: second.email) }
        try persistence.upsertAccount(first, makeActive: true)
        try persistence.upsertAccount(second, makeActive: false)
        try tokenStore.store(.init(accessToken: "one-a", refreshToken: "one-r"), email: first.email)
        try tokenStore.store(.init(accessToken: "two-a", refreshToken: "two-r"), email: second.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: makeUnusedOAuthClient(),
            syncScheduler: scheduler
        )
        let initialPass = Task {
            await scheduler.start(accountsProvider: { try persistence.accounts() }) { account in
                await syncRecorder.record(account.id, visibleAccountIDs: try persistence.accounts().map(\.id))
                if account.id == first.id { await gate.wait() }
            }
        }
        await gate.waitUntilEntered()

        let removal = Task { try await engine.removeAccount(id: first.id) }
        // Give any incorrectly ordered pre-drain deletion enough time to run;
        // the correct implementation remains suspended in scheduler.pause.
        try await Task.sleep(for: .milliseconds(300))

        #expect(try persistence.accounts() == [first, second])
        #expect(try tokenStore.tokens(email: first.email) == .init(accessToken: "one-a", refreshToken: "one-r"))

        await gate.open()
        await initialPass.value
        #expect(try await removal.value == .init(accounts: [second], activeAccountID: second.id, removed: true))
        #expect(await scheduler.isPaused(accountID: first.id) == false)

        let postCommit = await syncRecorder.entries.filter { !$0.visibleAccountIDs.contains(first.id) }
        #expect(postCommit.contains { $0.accountID == second.id })
        #expect(!postCommit.contains { $0.accountID == first.id })

        // Re-adding the same account ID proves successful removal cleared its
        // pause rather than merely hiding it behind the provider's deletion.
        try persistence.upsertAccount(first, makeActive: false)
        try await scheduler.triggerNow()
        #expect(await syncRecorder.entries.last { $0.accountID == first.id }?.visibleAccountIDs.contains(first.id) == true)
    }

    @Test func removalInvalidatesSuspendedRefreshBeforeItsKeychainWrite() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-refresh-race")
        let account = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let lifecycle = AccountLifecycleBarrier()
        let exchange = EngineOAuthExchangeGate()
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "stale-a", refreshToken: "stale-r"), email: account.email)
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com"),
            accountLifecycle: lifecycle
        ) { request in
            await exchange.enterAndWait()
            return OIDTokenResponse(
                request: request,
                parameters: engineOAuthParameters(
                    accessToken: "fresh-a",
                    refreshToken: "fresh-r",
                    idToken: makeEngineIDToken(email: account.email, name: "One", subject: account.id)
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            accountLifecycle: lifecycle
        )

        let refresh = Task { try await oauthClient.refreshAccessToken(email: account.email) }
        await exchange.waitUntilEntered()
        let removal = Task { try await engine.removeAccount(id: account.id) }
        await waitUntilLifecycleRejectsEmail(account.email, lifecycle: lifecycle)

        await #expect(throws: NativeOAuthClientError.accountUnavailable) {
            _ = try await oauthClient.refreshAccessToken(email: account.email)
        }
        await exchange.release()
        await #expect(throws: NativeOAuthClientError.accountUnavailable) {
            _ = try await refresh.value
        }
        #expect(try await removal.value.removed)
        #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
            _ = try tokenStore.tokens(email: account.email)
        }
        #expect(try persistence.accounts().isEmpty)
    }

    @Test func removalDrainsIdentityRefreshBeforeDeletingItsCache() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-identities-race")
        let lifecycle = AccountLifecycleBarrier()
        let gate = EngineSyncGate()
        let account = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let service = GatedAmbientGmailService(identityGate: gate)
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "a", refreshToken: "r"), email: account.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: NativeOAuthClient(tokenStore: tokenStore, accountLifecycle: lifecycle),
            gmailServiceFactory: { _ in service },
            accountLifecycle: lifecycle
        )

        let refresh = Task { try await engine.identities() }
        await gate.waitUntilEntered()
        let removal = Task { try await engine.removeAccount(id: account.id) }
        await waitUntilLifecycleRejectsAccount(account.id, lifecycle: lifecycle)
        #expect(try persistence.accounts() == [account])

        await gate.open()
        #expect(try await refresh.value.map(\.email) == [account.email])
        #expect(try await removal.value.removed)
        #expect(try persistence.accounts().isEmpty)
        #expect(try persistence.identities(accountID: account.id).isEmpty)
    }

    @Test func removalDrainsSendBeforeDeletingItsLocalSentProjection() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-send-race")
        let lifecycle = AccountLifecycleBarrier()
        let gate = EngineSyncGate()
        let account = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let service = GatedAmbientGmailService(sendGate: gate)
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "a", refreshToken: "r"), email: account.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: NativeOAuthClient(tokenStore: tokenStore, accountLifecycle: lifecycle),
            gmailServiceFactory: { _ in service },
            accountLifecycle: lifecycle
        )
        let outgoing = OutgoingEmail(
            to: ["recipient@example.com"], subject: "Subject", bodyHTML: "<p>Body</p>"
        )

        let send = Task { try await engine.send(outgoing) }
        await gate.waitUntilEntered()
        let removal = Task { try await engine.removeAccount(id: account.id) }
        await waitUntilLifecycleRejectsAccount(account.id, lifecycle: lifecycle)
        #expect(try persistence.accounts() == [account])

        await gate.open()
        #expect(try await send.value.gmailMessageID == "sent-message")
        #expect(try await removal.value.removed)
        #expect(try persistence.accounts().isEmpty)
        #expect(try await engine.threads(in: .sent).isEmpty)
    }

    @Test func removalDrainsReconnectBeforeDeletingItsTokensAndAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("remove-reconnect-race")
        let lifecycle = AccountLifecycleBarrier()
        let exchange = EngineOAuthExchangeGate()
        let removals = EngineTokenRemovalGate()
        let account = makeEngineAccount(id: "acc-1", email: "one@example.com", name: "One")
        let changedEmail = "renamed@example.com"
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "stale-a", refreshToken: "stale-r"), email: account.email)
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com"),
            accountLifecycle: lifecycle
        ) { request in
            await exchange.enterAndWait()
            return OIDTokenResponse(
                request: request,
                parameters: engineOAuthParameters(
                    accessToken: "fresh-a",
                    refreshToken: "fresh-r",
                    idToken: makeEngineIDToken(email: changedEmail, name: "One", subject: account.id)
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { _ in GatedAmbientGmailService() },
            removeStoredTokens: { email in
                await removals.enterAndWait(email: email)
                try await tokenStore.removeTokens(email: email)
            },
            accountLifecycle: lifecycle
        )
        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=code&state=\(try await oauthClient.debugPendingState())"

        let reconnect = Task {
            try await engine.finishReconnectOAuth(callbackURL: callback, expectedAccountID: account.id)
        }
        await exchange.waitUntilEntered()
        let removal = Task { try await engine.removeAccount(id: account.id) }
        await waitUntilLifecycleRejectsAccount(account.id, lifecycle: lifecycle)

        await exchange.release()
        await removals.waitUntilEntered()
        // The first removal is obsolete-credential cleanup inside reconnect.
        await #expect(throws: AccountLifecycleBarrierError.accountUnavailable) {
            let lease = try await lifecycle.acquire(accountID: account.id)
            await lifecycle.release(lease)
        }
        await removals.release()
        #expect(try await reconnect.value.email == changedEmail)
        await waitUntilLifecycleRejectsEmail(changedEmail, lifecycle: lifecycle)
        #expect(try await removal.value.removed)
        #expect(try persistence.accounts().isEmpty)
        for email in [account.email, changedEmail] {
            #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
                _ = try tokenStore.tokens(email: email)
            }
        }
        #expect(await Set(removals.emails) == Set([account.email, changedEmail]))
    }

    @Test func changedEmailReconnectCleanupFailureRetainsOldEmailForRetry() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("reconnect-cleanup-retry")
        let lifecycle = AccountLifecycleBarrier()
        let cleanup = FailOnceEngineTokenRemoval(tokenStore: tokenStore)
        let account = makeEngineAccount(id: "acc-1", email: "old@example.com", name: "One")
        let changedEmail = "new@example.com"
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "old-a", refreshToken: "old-r"), email: account.email)
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com"),
            accountLifecycle: lifecycle
        ) { request in
            OIDTokenResponse(
                request: request,
                parameters: engineOAuthParameters(
                    accessToken: "new-a",
                    refreshToken: "new-r",
                    idToken: makeEngineIDToken(email: changedEmail, name: "One", subject: account.id)
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { _ in GatedAmbientGmailService() },
            removeStoredTokens: { email in try await cleanup.remove(email: email) },
            accountLifecycle: lifecycle
        )

        func reconnectCallback() async throws -> String {
            let request = try await engine.startOAuth()
            return "\(request.callbackScheme):/oauth2redirect?code=code&state=\(try await oauthClient.debugPendingState())"
        }

        await #expect(throws: CocoaError.self) {
            _ = try await engine.finishReconnectOAuth(
                callbackURL: try await reconnectCallback(),
                expectedAccountID: account.id
            )
        }
        #expect(try persistence.accounts().first?.email == account.email)
        #expect(try tokenStore.tokens(email: account.email).accessToken == "old-a")

        let reconnected = try await engine.finishReconnectOAuth(
            callbackURL: try await reconnectCallback(),
            expectedAccountID: account.id
        )
        #expect(reconnected.email == changedEmail)
        #expect(try persistence.accounts().first?.email == changedEmail)
        #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
            _ = try tokenStore.tokens(email: account.email)
        }
        #expect(try tokenStore.tokens(email: changedEmail).accessToken == "new-a")
        #expect(await cleanup.attempts == 2)
    }

    @Test func removalDeletesNewCredentialsWhenChangedEmailReconnectCleanupFails() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("reconnect-cleanup-removal-race")
        let lifecycle = AccountLifecycleBarrier()
        let exchange = EngineOAuthExchangeGate()
        let cleanup = FailOnceEngineTokenRemoval(tokenStore: tokenStore)
        let account = makeEngineAccount(id: "acc-1", email: "old@example.com", name: "One")
        let changedEmail = "new@example.com"
        try persistence.upsertAccount(account, makeActive: true)
        try tokenStore.store(.init(accessToken: "old-a", refreshToken: "old-r"), email: account.email)
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com"),
            accountLifecycle: lifecycle
        ) { request in
            await exchange.enterAndWait()
            return OIDTokenResponse(
                request: request,
                parameters: engineOAuthParameters(
                    accessToken: "new-a",
                    refreshToken: "new-r",
                    idToken: makeEngineIDToken(email: changedEmail, name: "One", subject: account.id)
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { _ in GatedAmbientGmailService() },
            removeStoredTokens: { email in try await cleanup.remove(email: email) },
            accountLifecycle: lifecycle
        )
        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=code&state=\(try await oauthClient.debugPendingState())"

        let reconnect = Task {
            try await engine.finishReconnectOAuth(callbackURL: callback, expectedAccountID: account.id)
        }
        await exchange.waitUntilEntered()
        let removal = Task { try await engine.removeAccount(id: account.id) }
        await waitUntilLifecycleRejectsAccount(account.id, lifecycle: lifecycle)
        await exchange.release()

        await #expect(throws: CocoaError.self) { _ = try await reconnect.value }
        #expect(try await removal.value.removed)
        for email in [account.email, changedEmail] {
            #expect(throws: OAuthTokenStoreError.keychain(errSecItemNotFound)) {
                _ = try tokenStore.tokens(email: email)
            }
        }
        #expect(try persistence.accounts().isEmpty)
    }

    @Test func removalDoesNotCloseOrDeleteCredentialAliasNowOwnedByAnotherAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("alias-account-isolation")
        let lifecycle = AccountLifecycleBarrier()
        let removed = makeEngineAccount(id: "acc-A", email: "a@example.com", name: "A")
        let preserved = makeEngineAccount(id: "acc-B", email: "shared@example.com", name: "B")
        try persistence.upsertAccount(removed, makeActive: true)
        try persistence.upsertAccount(preserved, makeActive: false)
        try persistence.setMetaValue(
            accountID: removed.id,
            key: "oauth_credential_aliases",
            value: #"["shared@example.com"]"#
        )
        try tokenStore.store(.init(accessToken: "a-a", refreshToken: "a-r"), email: removed.email)
        try tokenStore.store(.init(accessToken: "b-a", refreshToken: "b-r"), email: preserved.email)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: NativeOAuthClient(tokenStore: tokenStore, accountLifecycle: lifecycle),
            gmailServiceFactory: { _ in GatedAmbientGmailService() },
            accountLifecycle: lifecycle
        )

        #expect(try await engine.removeAccount(id: removed.id).removed)
        let preservedLease = try await lifecycle.acquire(email: preserved.email)
        await lifecycle.release(preservedLease)
        #expect(try tokenStore.tokens(email: preserved.email) == .init(accessToken: "b-a", refreshToken: "b-r"))
        #expect(try persistence.accounts() == [preserved])
    }

    @Test func reconnectRejectsEmailOwnedByAnotherStableAccountBeforeTokenWrite() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("reconnect-email-owner")
        let lifecycle = AccountLifecycleBarrier()
        let reconnecting = makeEngineAccount(id: "acc-A", email: "a@example.com", name: "A")
        let owner = makeEngineAccount(id: "acc-B", email: "owned@example.com", name: "B")
        try persistence.upsertAccount(reconnecting, makeActive: true)
        try persistence.upsertAccount(owner, makeActive: false)
        try tokenStore.store(.init(accessToken: "owner-a", refreshToken: "owner-r"), email: owner.email)
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            configuration: .init(clientID: "123-abc.apps.googleusercontent.com"),
            accountLifecycle: lifecycle
        ) { request in
            OIDTokenResponse(
                request: request,
                parameters: engineOAuthParameters(
                    accessToken: "wrong-a",
                    refreshToken: "wrong-r",
                    idToken: makeEngineIDToken(email: owner.email, name: "A", subject: reconnecting.id)
                )
            )
        }
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { _ in GatedAmbientGmailService() },
            accountLifecycle: lifecycle
        )
        let request = try await engine.startOAuth()
        let callback = "\(request.callbackScheme):/oauth2redirect?code=code&state=\(try await oauthClient.debugPendingState())"

        await #expect(throws: NativeOAuthClientError.credentialRegistrationFailed) {
            _ = try await engine.finishReconnectOAuth(
                callbackURL: callback,
                expectedAccountID: reconnecting.id
            )
        }
        #expect(try persistence.accounts() == [reconnecting, owner])
        #expect(try tokenStore.tokens(email: owner.email) == .init(accessToken: "owner-a", refreshToken: "owner-r"))
    }

    @Test func removalDoesNotCloseSharedCurrentEmailOwnedByRemainingAccount() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        let tokenStore = makeEngineStore("shared-current-email-isolation")
        let lifecycle = AccountLifecycleBarrier()
        let sharedEmail = "shared@example.com"
        let removed = makeEngineAccount(id: "acc-A", email: sharedEmail, name: "A")
        let preserved = makeEngineAccount(id: "acc-B", email: sharedEmail, name: "B")
        try persistence.upsertAccount(removed, makeActive: true)
        try persistence.upsertAccount(preserved, makeActive: false)
        try tokenStore.store(.init(accessToken: "shared-a", refreshToken: "shared-r"), email: sharedEmail)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: NativeOAuthClient(tokenStore: tokenStore, accountLifecycle: lifecycle),
            gmailServiceFactory: { _ in GatedAmbientGmailService() },
            accountLifecycle: lifecycle
        )

        #expect(try await engine.removeAccount(id: removed.id).removed)
        let lease = try await lifecycle.acquire(email: sharedEmail)
        await lifecycle.release(lease)
        #expect(try tokenStore.tokens(email: sharedEmail) == .init(accessToken: "shared-a", refreshToken: "shared-r"))
        #expect(try persistence.accounts() == [preserved])
    }
}

private final class EngineEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [EngineEvent] = []
    func record(_ event: EngineEvent) { lock.withLock { storage.append(event) } }
    var events: [EngineEvent] { lock.withLock { storage } }
}

private final class RemovalFailureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var shouldFail = true
    func consumeFailure() -> Bool {
        lock.withLock {
            defer { shouldFail = false }
            return shouldFail
        }
    }
}

private actor SchedulerAccountRecorder {
    struct Entry: Sendable {
        let accountID: Account.ID
        let visibleAccountIDs: [Account.ID]
    }
    private(set) var entries: [Entry] = []
    func record(_ accountID: Account.ID, visibleAccountIDs: [Account.ID]) {
        entries.append(.init(accountID: accountID, visibleAccountIDs: visibleAccountIDs))
    }
}

private actor EngineSyncGate {
    private var entered = false
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func waitUntilEntered() async {
        while !entered { await Task.yield() }
    }
    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor EngineOAuthExchangeGate {
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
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

private actor EngineTokenRemovalGate {
    private(set) var emails: [String] = []
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var released = false

    func enterAndWait(email: String) async {
        emails.append(email)
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        waiters.forEach { $0.resume() }
        guard !released else { return }
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilEntered() async {
        if !emails.isEmpty { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor FailOnceEngineTokenRemoval {
    private let tokenStore: OAuthTokenStore
    private(set) var attempts = 0

    init(tokenStore: OAuthTokenStore) {
        self.tokenStore = tokenStore
    }

    func remove(email: String) async throws {
        attempts += 1
        if attempts == 1 { throw CocoaError(.fileWriteUnknown) }
        try await tokenStore.removeTokens(email: email)
    }
}

private actor GatedAmbientGmailService:
    NativeGmailAccountService,
    NativeGmailSendService
{
    let identityGate: EngineSyncGate?
    let sendGate: EngineSyncGate?

    init(identityGate: EngineSyncGate? = nil, sendGate: EngineSyncGate? = nil) {
        self.identityGate = identityGate
        self.sendGate = sendGate
    }

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { GTLRGmail_ListLabelsResponse() }
    func listRawThreadPage(
        labelIDs: [String], maxResults: Int?, pageToken: String?, query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage { throw CancellationError() }
    func fetchRawThread(id: String) async throws -> GmailRawThread { throw CancellationError() }
    func listRawHistoryPage(
        startHistoryID: UInt64, pageToken: String?, historyTypes: [String]
    ) async throws -> GmailRawHistoryPage { throw CancellationError() }

    func fetchSendAsIdentities() async throws -> [SendAsIdentity] {
        if let identityGate { await identityGate.wait() }
        return [SendAsIdentity(
            email: "one@example.com", displayName: "One", signatureHTML: "", isPrimary: true
        )]
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        if let sendGate { await sendGate.wait() }
        return try JSONDecoder().decode(
            GmailSentMessage.self,
            from: Data(#"{"id":"sent-message","threadId":"sent-thread","labelIds":["SENT"]}"#.utf8)
        )
    }
}

private func makeEngineStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-native-engine-access-\(tag)-\(run)",
        refreshService: "zenmail-native-engine-refresh-\(tag)-\(run)"
    )
}

private func makeEngineIDToken(email: String, name: String, subject: String) -> String {
    let header = #"{"alg":"none","typ":"JWT"}"#
    let now = Int(Date().timeIntervalSince1970)
    let payload = """
    {"iss":"https://accounts.google.com","aud":"123-abc.apps.googleusercontent.com","exp":\(now + 3600),"iat":\(now),"email":"\(email)","name":"\(name)","sub":"\(subject)"}
    """
    return "\(engineBase64URL(header)).\(engineBase64URL(payload))."
}

private func engineBase64URL(_ value: String) -> String {
    Data(value.utf8)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func engineOAuthParameters(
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

private func makeUnusedOAuthClient() -> NativeOAuthClient {
    NativeOAuthClient(
        tokenStore: makeEngineStore("unused-oauth"),
        configuration: .init(clientID: "123-abc.apps.googleusercontent.com")
    ) { tokenRequest in
        Issue.record("token exchange should not run in account switch tests: \(tokenRequest)")
        throw CancellationError()
    }
}

private func makeEngineAccount(id: String, email: String, name: String) -> Account {
    Account(id: id, email: email, displayName: name, avatarColor: "#505058")
}

private func waitUntilLifecycleRejectsAccount(
    _ accountID: Account.ID,
    lifecycle: AccountLifecycleBarrier
) async {
    while true {
        do {
            let lease = try await lifecycle.acquire(accountID: accountID)
            await lifecycle.release(lease)
            await Task.yield()
        } catch AccountLifecycleBarrierError.accountUnavailable {
            return
        } catch {
            Issue.record("unexpected lifecycle error: \(error)")
            return
        }
    }
}

private func waitUntilLifecycleRejectsEmail(
    _ email: String,
    lifecycle: AccountLifecycleBarrier
) async {
    while true {
        do {
            let lease = try await lifecycle.acquire(email: email)
            await lifecycle.release(lease)
            await Task.yield()
        } catch AccountLifecycleBarrierError.accountUnavailable {
            return
        } catch {
            Issue.record("unexpected lifecycle error: \(error)")
            return
        }
    }
}
