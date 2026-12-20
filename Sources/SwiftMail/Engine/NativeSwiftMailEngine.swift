// SPDX-License-Identifier: MIT
//
// This file composes SwiftMail's native account, OAuth, persistence, sync, action, attachment,
// settings, and event services behind `SwiftMailEngine`; it does not implement Gmail wire parsing.

import Foundation

/// Production implementation of the app-facing `SwiftMailEngine` contract.
///
/// This object composes account-scoped Gmail adapters, persistence, synchronization, durable
/// actions, draft/send services, diagnostics, and event delivery. It is `@unchecked
/// Sendable` because its mutable collaborators enforce their own actor/queue boundaries; callers
/// must still use the async contract and must not reach through it to those collaborators.
final class NativeSwiftMailEngine: SwiftMailEngine, @unchecked Sendable {
    let unreadThreadCountIsAuthoritative = true
    static let draftCreateReconciliationMatchLimit = 2_000
    static let draftCreateReconciliationGrace: TimeInterval = 30
    static let credentialAliasesMetaKey = "oauth_credential_aliases"
    static let outgoingAttachmentAccountCleanupMetaKeyPrefix = "outgoing_attachment_account_cleanup:"

    struct OutgoingAttachmentAccountCleanupMarker: Codable {
        let accountID: String
        let status: String
        var credentialEmails: [String]?
    }

    struct OutgoingAttachmentDraftCleanupMarker: Codable {
        let draftID: String
        let status: String
    }

    enum LegacyInboxProjectionRepairState: Equatable {
        case needsWork
        case complete
        case deferred
    }

    let persistence: MailPersistenceController
    let oauthClient: NativeOAuthClient
    let gmailIdle: GmailIdle?
    let tokenStore: OAuthTokenStore
    let gmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService
    let syncEventObserverRegistrar: @Sendable (@escaping @Sendable (EngineEvent) -> Void) -> Void
    let emitEvent: @Sendable (EngineEvent) -> Void
    let syncEngine: NativeMailSyncEngine
    let mailIntelligenceProvider: any MailIntelligenceProviding
    private let intelligenceCoordinator: MailIntelligenceCoordinator
    let actionQueue: any NativeMailboxActionQueue
    let mailboxMutationSequencer = NativeMailboxMutationSequencer()
    let draftAutosaveCoordinator: DraftAutosaveCoordinator
    let now: @Sendable () -> Date
    let calendar: Calendar
    let attachmentFileStore: AttachmentFileStore
    let outgoingAttachmentStore: OutgoingAttachmentStagingStore
    let identityCacheWriter: @Sendable (String, [SendAsIdentity]) throws -> Void
    let syncScheduler: NativeSyncScheduler
    let domainAvatarService: DomainAvatarService
    let removePersistedAccount: @Sendable (Account.ID) throws -> Account.ID?
    let removeOutgoingAttachmentAccount: @Sendable (Account.ID) throws -> Void
    let removeOutgoingAttachmentDraft: @Sendable (Account.ID, String) throws -> Void
    let attachmentIDReplacer: @Sendable (AttachmentRepairRecord, String) throws -> Void
    let accountLifecycle: AccountLifecycleBarrier
    let removeStoredTokens: @Sendable (String) async throws -> Void

    init(
        persistence: MailPersistenceController,
        tokenStore: OAuthTokenStore = OAuthTokenStore(),
        oauthClient: NativeOAuthClient? = nil,
        gmailIdle: GmailIdle? = nil,
        gmailServiceFactory: (@Sendable (Account) -> any NativeGmailAccountService)? = nil,
        syncEventObserverRegistrar: (@Sendable (@escaping @Sendable (EngineEvent) -> Void) -> Void)? = nil,
        syncEngine: NativeMailSyncEngine? = nil,
        mailIntelligenceProvider: (any MailIntelligenceProviding)? = nil,
        actionQueue: (any NativeMailboxActionQueue)? = nil,
        attachmentFileStore: AttachmentFileStore = .defaultStore(),
        outgoingAttachmentStore: OutgoingAttachmentStagingStore = OutgoingAttachmentStagingStore(),
        identityCacheWriter: (@Sendable (String, [SendAsIdentity]) throws -> Void)? = nil,
        syncScheduler: NativeSyncScheduler = NativeSyncScheduler.live(),
        draftAutosaveScheduler: any DraftAutosaveScheduling = ContinuousDraftAutosaveScheduler(),
        draftAutosaveLocalDelayMilliseconds: Int64 = 500,
        draftAutosaveRemoteDelayMilliseconds: Int64 = 2_000,
        domainAvatarService: DomainAvatarService? = nil,
        removePersistedAccount: (@Sendable (Account.ID) throws -> Account.ID?)? = nil,
        removeOutgoingAttachmentAccount: (@Sendable (Account.ID) throws -> Void)? = nil,
        removeOutgoingAttachmentDraft: (@Sendable (Account.ID, String) throws -> Void)? = nil,
        attachmentIDReplacer: (@Sendable (AttachmentRepairRecord, String) throws -> Void)? = nil,
        removeStoredTokens: (@Sendable (String) async throws -> Void)? = nil,
        accountLifecycle: AccountLifecycleBarrier = AccountLifecycleBarrier(),
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.persistence = persistence
        self.tokenStore = tokenStore
        self.accountLifecycle = accountLifecycle
        self.removeStoredTokens = removeStoredTokens ?? { try await tokenStore.removeTokens(email: $0) }
        self.oauthClient = oauthClient ?? NativeOAuthClient(tokenStore: tokenStore, accountLifecycle: accountLifecycle)
        self.gmailIdle = gmailIdle
        self.now = now
        self.calendar = calendar
        self.attachmentFileStore = attachmentFileStore
        self.outgoingAttachmentStore = outgoingAttachmentStore
        self.syncScheduler = syncScheduler
        self.domainAvatarService = domainAvatarService ?? DomainAvatarService(persistence: persistence)
        self.removePersistedAccount = removePersistedAccount ?? { try persistence.removeAccount(id: $0) }
        self.removeOutgoingAttachmentAccount = removeOutgoingAttachmentAccount ?? {
            try outgoingAttachmentStore.removeAccount(accountID: $0)
        }
        self.removeOutgoingAttachmentDraft = removeOutgoingAttachmentDraft ?? {
            try outgoingAttachmentStore.removeDraft(accountID: $0, draftID: $1)
        }
        self.attachmentIDReplacer = attachmentIDReplacer ?? { try persistence.replaceAttachmentID(record: $0, freshID: $1) }
        self.identityCacheWriter = identityCacheWriter ?? { try persistence.replaceIdentities(accountID: $0, identities: $1) }

        let factory = gmailServiceFactory ?? Self.serviceFactory(tokenStore, oauth: self.oauthClient, customOAuth: oauthClient != nil)
        let services = Services(persistence: persistence, accountLifecycle: accountLifecycle,
            outgoingAttachmentStore: outgoingAttachmentStore, factory: factory, now: now)
        let provider = mailIntelligenceProvider ?? FoundationModelsMailIntelligence()
        self.gmailServiceFactory = factory
        self.mailIntelligenceProvider = provider
        self.intelligenceCoordinator = services.intelligence(provider)
        self.emitEvent = { [events = services.broadcaster] in events.emit($0) }
        self.syncEventObserverRegistrar = { [events = services.broadcaster] in events.register($0) }
        self.draftAutosaveCoordinator = services.draftCoordinator(draftAutosaveScheduler,
            localDelay: draftAutosaveLocalDelayMilliseconds, remoteDelay: draftAutosaveRemoteDelayMilliseconds)
        self.actionQueue = actionQueue ?? services.actions()
        self.syncEngine = services.sync(syncEngine, intelligence: intelligenceCoordinator,
                                        scheduler: syncScheduler, registrar: syncEventObserverRegistrar)
    }

    private typealias ServiceFactory = @Sendable (Account) -> any NativeGmailAccountService

    private static func serviceFactory(_ tokens: OAuthTokenStore, oauth: NativeOAuthClient,
                                       customOAuth: Bool) -> ServiceFactory {
        guard !customOAuth else {
            return { _ in UnavailableNativeGmailAccountService(error: .customOAuthRequiresExplicitGmailServiceFactory) }
        }
        let folders = GraphFolders()
        return { account in
            if account.isMicrosoft { return MicrosoftGraph(account: account, oauth: oauth, folders: folders) }
            return GmailService(account: account, tokenStore: tokens)
        }
    }

    private struct Services: Sendable {
        let persistence: MailPersistenceController
        let accountLifecycle: AccountLifecycleBarrier
        let outgoingAttachmentStore: OutgoingAttachmentStagingStore
        let factory: ServiceFactory
        let now: @Sendable () -> Date
        let broadcaster = SyncEventBroadcaster()

        func intelligence(_ provider: any MailIntelligenceProviding) -> MailIntelligenceCoordinator {
            MailIntelligenceCoordinator(
                provider: provider,
                persistence: persistence,
                classificationEnabled: {
                    let rawValue = try? persistence.metaValue(accountID: "", key: "ai_classification_enabled")
                    return rawValue.map { ["1", "true", "yes", "on"].contains($0.lowercased()) }
                        ?? false
                },
                onClassification: { accountID, threadID in
                    broadcaster.emit(EngineEvent(
                        kind: .emailUpdated, accountID: accountID, threadID: threadID, newCount: nil
                    ))
                }
            )
        }

        func draftCoordinator(_ scheduler: any DraftAutosaveScheduling, localDelay: Int64,
                              remoteDelay: Int64) -> DraftAutosaveCoordinator {
            DraftAutosaveCoordinator(
                scheduler: scheduler,
                localDelayMilliseconds: localDelay,
                remoteDelayMilliseconds: remoteDelay,
                persistLocal: { key, snapshot in
                    let lease: AccountLifecycleBarrier.Lease
                    do {
                        lease = try await accountLifecycle.acquire(accountID: key.accountID)
                    } catch {
                        throw SwiftMailExplicitOperationError.accountNotFound
                    }
                    do {
                        _ = try persistence.stageDraftSnapshot(
                            accountID: key.accountID,
                            request: snapshot.request,
                            now: now()
                        )
                        await accountLifecycle.release(lease)
                    } catch {
                        await accountLifecycle.release(lease)
                        throw error
                    }
                },
                synchronizeRemote: { key, snapshot in
                    let lease: AccountLifecycleBarrier.Lease
                    do {
                        lease = try await accountLifecycle.acquire(accountID: key.accountID)
                    } catch {
                        throw SwiftMailExplicitOperationError.accountNotFound
                    }
                    do {
                        guard snapshot.request.draftID == key.draftID,
                              let account = try persistence.accounts().first(where: {
                                  $0.id == key.accountID
                              }) else { throw SwiftMailExplicitOperationError.resourceNotFound }
                        _ = try await NativeSwiftMailEngine.synchronizeDraftRemote(
                            key: key, account: account, persistence: persistence,
                            gmailServiceFactory: factory,
                            outgoingAttachmentStore: outgoingAttachmentStore, requestID: UUID(), now: now(),
                            clock: now
                        )
                        await accountLifecycle.release(lease)
                    } catch {
                        await accountLifecycle.release(lease)
                        throw error
                    }
                },
                publishAccountDurability: { accountID, degraded in
                    broadcaster.emit(EngineEvent(
                        kind: degraded ? .draftDurabilityDegraded : .draftDurabilityRecovered,
                        accountID: accountID, threadID: nil, newCount: nil
                    ))
                }
            )
        }

        func actions() -> NativeActionQueue {
            let networkPath = NetworkPathSnapshot()
            return NativeActionQueue(
                persistence: persistence,
                serviceFactory: { account in
                    let service = factory(account)
                    if let actionService = service as? any NativeGmailActionService {
                        return actionService
                    }
                    return UnavailableNativeGmailActionService(
                        error: .customGmailServiceFactoryRequiresExplicitActionQueue
                    )
                },
                sendExecutor: { email, account, actionID in
                    try await NativeSendService(
                        persistence: persistence,
                        gmailServiceFactory: factory,
                        attachmentStagingStore: outgoingAttachmentStore,
                        onEvent: { event in
                            var correlatedEvent = event
                            if correlatedEvent.kind == .emailUpdated {
                                correlatedEvent.sourceActionID = actionID
                            }
                            broadcaster.emit(correlatedEvent)
                        }
                    ).send(email, account: account, actionID: actionID)
                },
                isNetworkOnline: { networkPath.isOnline },
                onEvent: { event in
                    broadcaster.emit(event)
                }
            )
        }

        func sync(_ engine: NativeMailSyncEngine?, intelligence: MailIntelligenceCoordinator,
                  scheduler: NativeSyncScheduler,
                  registrar: (@Sendable (@escaping @Sendable (EngineEvent) -> Void) -> Void)?) -> NativeMailSyncEngine {
            let worker = engine ?? NativeMailSyncEngine(persistence: persistence, serviceFactory: factory,
                                                        intelligenceCoordinator: intelligence)
            let forward: @Sendable (EngineEvent) -> Void = { [persistence, broadcaster] event in
                broadcaster.emit(event)
                guard event.kind == .newMail, let id = event.accountID, let thread = event.threadID else { return }
                Task(priority: .utility) {
                    let latest = try? persistence.latestMessageProjection(accountID: id, threadID: thread)
                    if latest?.calendarInvite != nil {
                        await scheduler.enqueueCalendar(id, discover: false)
                    }
                }
            }
            if let registrar { registrar(forward) } else { worker.observeEvents(forward) }
            return worker
        }
    }
}
