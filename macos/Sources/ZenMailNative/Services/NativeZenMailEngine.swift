// SPDX-License-Identifier: MIT
//
// This file composes ZenMail's native account, OAuth, persistence, sync, action, attachment,
// settings, and event services behind `ZenMailEngine`; it does not implement Gmail wire parsing.

import CoreServices
import Foundation
import GoogleAPIClientForREST_Gmail
import NaturalLanguage

protocol NativeGmailAccountService: NativeGmailSyncService, Sendable {
    func fetchProfile() async throws -> GTLRGmail_Profile
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse
    func fetchLabel(id: String) async throws -> GTLRGmail_Label
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label
    func updateLabelColor(
        id: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label
    func deleteLabel(id: String) async throws
    func fetchVacationSettings() async throws -> VacationSettings
    func updateVacationSettings(_ settings: VacationSettings) async throws
    func fetchSendAsIdentities() async throws -> [SendAsIdentity]
    func updateSignature(email: String, signatureHTML: String) async throws -> SendAsIdentity
    func fetchRawMessage(id: String) async throws -> GmailRawMessage
}

extension GmailService: NativeGmailAccountService {}

extension NativeGmailAccountService {
    func fetchLabel(id: String) async throws -> GTLRGmail_Label { throw AttachmentUnavailable() }
    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label { throw AttachmentUnavailable() }
    func updateLabelColor(
        id: String,
        backgroundColor: String,
        textColor: String
    ) async throws -> GTLRGmail_Label { throw AttachmentUnavailable() }
    func deleteLabel(id: String) async throws { throw AttachmentUnavailable() }
    func fetchVacationSettings() async throws -> VacationSettings { throw AttachmentUnavailable() }
    func updateVacationSettings(_ settings: VacationSettings) async throws { throw AttachmentUnavailable() }
    func fetchSendAsIdentities() async throws -> [SendAsIdentity] { throw AttachmentUnavailable() }
    func updateSignature(email: String, signatureHTML: String) async throws -> SendAsIdentity { throw AttachmentUnavailable() }
    func fetchRawMessage(id: String) async throws -> GmailRawMessage { throw AttachmentUnavailable() }
}

protocol NativeGmailDraftService: NativeGmailSendService {
    func listRawDraftPage(pageToken: String?) async throws -> GmailRawDraftPage
    func listRawDraftPage(rfcMessageID: String, pageToken: String?) async throws -> GmailRawDraftPage
    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope
    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope
    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope
    func deleteDraft(id: String) async throws
    func draftVersion(id: String) async throws -> String?
}

extension NativeGmailDraftService {
    func draftVersion(id: String) async throws -> String? { try await fetchRawDraft(id: id).message?.id }

    // Gmail's draft ID is stable across edits. Only the underlying message
    // ID identifies the copy this Mac last saw.
    func ownsDraft(_ id: String, accountID: String, store: MailPersistenceController) async throws -> Bool {
        guard let version = try store.metaValue(accountID: accountID, key: "draft_version:" + id),
              !version.isEmpty else { return false }
        do { return try await draftVersion(id: id) == version }
        catch GmailServiceError.requestFailed(let failure) where failure.statusCode == 404 { return false }
    }

    func replaceDraft(_ id: String, raw: String, threadID: String?, accountID: String,
                      store: MailPersistenceController) async throws -> GmailDraftEnvelope {
        guard try await ownsDraft(id, accountID: accountID, store: store) else {
            throw ZenMailExplicitOperationError.reconciliationRequired
        }
        let saved = try await updateDraft(id: id, raw: raw, threadID: threadID)
        guard saved.id == id else { throw DraftCreateDispatchError.invalidResponse }
        try saved.rememberVersion(accountID, store)
        return saved
    }

    func listRawDraftPage(pageToken: String?) async throws -> GmailRawDraftPage {
        throw AttachmentUnavailable()
    }
    func listRawDraftPage(rfcMessageID: String, pageToken: String?) async throws -> GmailRawDraftPage {
        throw AttachmentUnavailable()
    }
    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope { throw AttachmentUnavailable() }
    func deleteDraft(id: String) async throws { throw AttachmentUnavailable() }
}

extension GmailService: NativeGmailDraftService {}

private extension GmailDraftEnvelope {
    func rememberVersion(_ accountID: String, _ store: MailPersistenceController) throws {
        guard let version = message?.id, !version.isEmpty else { throw DraftCreateDispatchError.invalidResponse }
        try store.setMetaValue(accountID: accountID, key: "draft_version:" + id, value: version)
    }
}

protocol NativeMailboxActionQueue: Sendable {
    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail?

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account
    ) async throws

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt

    /// Drains any actions already queued (e.g. left over from a previous
    /// run) for `account`. Called every heartbeat tick, before sync.
    func drainReadyActions(account: Account) async
}

extension NativeMailboxActionQueue {
    func enqueueSend(
        _ email: OutgoingEmail,
        account: Account,
        executeAfter: Date,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        throw ZenMailExplicitOperationError.unsupported
    }

    func cancelPendingSend(accountID: String, actionID: String) async throws -> OutgoingEmail? {
        throw ZenMailExplicitOperationError.unsupported
    }

    func enqueueAndRun(
        kind: NativeActionKind,
        targetID: String,
        dedupeKey: String,
        payload: NativeUserActionPayload,
        account: Account,
        requestID: UUID
    ) async throws -> NativeQueuedActionReceipt {
        throw ZenMailExplicitOperationError.unsupported
    }

    /// Default no-op so test doubles that only exercise `enqueueAndRun`
    /// don't also need to implement draining. `NativeActionQueue` provides
    /// the real implementation used in production.
    func drainReadyActions(account: Account) async {}
}

extension NativeActionQueue: NativeMailboxActionQueue {}

private struct UnavailableNativeGmailAccountService: NativeGmailAccountService {
    let error: NativeZenMailEngineError

    func fetchProfile() async throws -> GTLRGmail_Profile {
        throw error
    }

    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse {
        throw error
    }

    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage {
        throw error
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw error
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        throw error
    }
}

private struct UnavailableNativeGmailActionService: NativeGmailActionService {
    let error: NativeZenMailEngineError

    func batchModifyMessages(
        ids: [String],
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws {
        throw error
    }
}

/// Serializes optimistic persistence snapshots for one account/thread. Without
/// this gate, a rapid inverse action can snapshot the first optimistic value
/// before that action permanently fails, making the second rollback restore an
/// intermediate value instead of the pre-chain state.
private actor NativeMailboxMutationSequencer {
    private struct Key: Hashable {
        let accountID: Account.ID
        let threadID: MailThread.ID
    }

    private var occupied: Set<Key> = []
    private var waiters: [Key: [CheckedContinuation<Void, Never>]] = [:]

    func run<Value: Sendable>(
        accountID: Account.ID,
        threadID: MailThread.ID,
        operation: @Sendable () async throws -> Value
    ) async rethrows -> Value {
        let key = Key(accountID: accountID, threadID: threadID)
        await acquire(key)
        defer { release(key) }
        return try await operation()
    }

    private func acquire(_ key: Key) async {
        guard occupied.contains(key) else {
            occupied.insert(key)
            return
        }
        await withCheckedContinuation { continuation in
            waiters[key, default: []].append(continuation)
        }
    }

    private func release(_ key: Key) {
        guard var queued = waiters[key], !queued.isEmpty else {
            occupied.remove(key)
            waiters[key] = nil
            return
        }
        let next = queued.removeFirst()
        waiters[key] = queued.isEmpty ? nil : queued
        next.resume()
    }
}

struct NativeGmailSmokeSnapshot: Equatable, Sendable {
    let accountEmail: String
    let profileEmail: String
    let labelIDs: [String]
}

private enum DraftCreateDispatchError: Error {
    case invalidResponse
}

private enum DraftCreateReconciliationError: Error {
    case incomplete
    case waitingForGrace
}

private enum DraftCreateReconciliationResult {
    case recovered(DraftRecord)
    case createEligible
}

/// Production implementation of the app-facing `ZenMailEngine` contract.
///
/// This object composes account-scoped Gmail adapters, persistence, synchronization, durable
/// actions, draft/send services, diagnostics, and event delivery. It is `@unchecked
/// Sendable` because its mutable collaborators enforce their own actor/queue boundaries; callers
/// must still use the async contract and must not reach through it to those collaborators.
final class NativeZenMailEngine: ZenMailEngine, @unchecked Sendable {
    let unreadThreadCountIsAuthoritative = true
    private static let draftCreateReconciliationMatchLimit = 2_000
    private static let draftCreateReconciliationGrace: TimeInterval = 30
    private static let credentialAliasesMetaKey = "oauth_credential_aliases"
    static let outgoingAttachmentAccountCleanupMetaKeyPrefix = "outgoing_attachment_account_cleanup:"

    private struct OutgoingAttachmentAccountCleanupMarker: Codable {
        let accountID: String
        let status: String
        var credentialEmails: [String]?
    }

    private struct OutgoingAttachmentDraftCleanupMarker: Codable {
        let draftID: String
        let status: String
    }

    private enum LegacyInboxProjectionRepairState: Equatable {
        case needsWork
        case complete
        case deferred
    }

    private let persistence: MailPersistenceController
    private let oauthClient: NativeOAuthClient
    private let gmailIdle: GmailIdle?
    private let tokenStore: OAuthTokenStore
    private let gmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService
    private let syncEventObserverRegistrar: @Sendable (@escaping @Sendable (EngineEvent) -> Void) -> Void
    private let emitEvent: @Sendable (EngineEvent) -> Void
    private let syncEngine: NativeMailSyncEngine
    private let mailIntelligenceProvider: any MailIntelligenceProviding
    private let intelligenceCoordinator: MailIntelligenceCoordinator
    private let actionQueue: any NativeMailboxActionQueue
    private let mailboxMutationSequencer = NativeMailboxMutationSequencer()
    private let draftAutosaveCoordinator: DraftAutosaveCoordinator
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let attachmentFileStore: AttachmentFileStore
    private let outgoingAttachmentStore: OutgoingAttachmentStagingStore
    private let identityCacheWriter: @Sendable (String, [SendAsIdentity]) throws -> Void
    private let syncScheduler: NativeSyncScheduler
    private let domainAvatarService: DomainAvatarService
    private let removePersistedAccount: @Sendable (Account.ID) throws -> Account.ID?
    private let removeOutgoingAttachmentAccount: @Sendable (Account.ID) throws -> Void
    private let removeOutgoingAttachmentDraft: @Sendable (Account.ID, String) throws -> Void
    private let attachmentIDReplacer: @Sendable (AttachmentRepairRecord, String) throws -> Void
    private let accountLifecycle: AccountLifecycleBarrier
    private let removeStoredTokens: @Sendable (String) async throws -> Void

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
        let resolvedOAuthClient = oauthClient ?? NativeOAuthClient(
            tokenStore: tokenStore,
            accountLifecycle: accountLifecycle
        )
        self.oauthClient = resolvedOAuthClient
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
        self.removeOutgoingAttachmentDraft = removeOutgoingAttachmentDraft ?? { accountID, draftID in
            try outgoingAttachmentStore.removeDraft(accountID: accountID, draftID: draftID)
        }
        self.attachmentIDReplacer = attachmentIDReplacer ?? { record, freshID in
            try persistence.replaceAttachmentID(record: record, freshID: freshID)
        }
        self.identityCacheWriter = identityCacheWriter ?? { accountID, identities in
            try persistence.replaceIdentities(accountID: accountID, identities: identities)
        }
        let broadcaster = SyncEventBroadcaster()
        let resolvedMailIntelligenceProvider = mailIntelligenceProvider
            ?? FoundationModelsMailIntelligence()
        let intelligenceCoordinator = MailIntelligenceCoordinator(
            provider: resolvedMailIntelligenceProvider,
            persistence: persistence,
            classificationEnabled: {
                let rawValue = try? persistence.metaValue(
                    accountID: "",
                    key: "ai_classification_enabled"
                )
                return rawValue.map { ["1", "true", "yes", "on"].contains($0.lowercased()) }
                    ?? false
            },
            onClassification: { accountID, threadID in
                broadcaster.emit(EngineEvent(
                    kind: .emailUpdated,
                    accountID: accountID,
                    threadID: threadID,
                    newCount: nil
                ))
            }
        )
        self.mailIntelligenceProvider = resolvedMailIntelligenceProvider
        self.intelligenceCoordinator = intelligenceCoordinator
        self.emitEvent = { event in
            broadcaster.emit(event)
        }
        let resolvedGmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService
        if let gmailServiceFactory {
            resolvedGmailServiceFactory = gmailServiceFactory
        } else if oauthClient == nil {
            resolvedGmailServiceFactory = { account in
                GmailService(account: account, tokenStore: tokenStore)
            }
        } else {
            resolvedGmailServiceFactory = { _ in
                UnavailableNativeGmailAccountService(
                    error: .customOAuthRequiresExplicitGmailServiceFactory
                )
            }
        }
        self.gmailServiceFactory = resolvedGmailServiceFactory
        self.draftAutosaveCoordinator = DraftAutosaveCoordinator(
            scheduler: draftAutosaveScheduler,
            localDelayMilliseconds: draftAutosaveLocalDelayMilliseconds,
            remoteDelayMilliseconds: draftAutosaveRemoteDelayMilliseconds,
            persistLocal: { key, snapshot in
                let lease: AccountLifecycleBarrier.Lease
                do {
                    lease = try await accountLifecycle.acquire(accountID: key.accountID)
                } catch {
                    throw ZenMailExplicitOperationError.accountNotFound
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
                    throw ZenMailExplicitOperationError.accountNotFound
                }
                do {
                    guard snapshot.request.draftID == key.draftID,
                          let account = try persistence.accounts().first(where: {
                              $0.id == key.accountID
                          }) else {
                        throw ZenMailExplicitOperationError.resourceNotFound
                    }
                    _ = try await Self.synchronizeDraftRemote(
                        key: key,
                        account: account,
                        persistence: persistence,
                        gmailServiceFactory: resolvedGmailServiceFactory,
                        outgoingAttachmentStore: outgoingAttachmentStore,
                        requestID: UUID(),
                        now: now(),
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
                    accountID: accountID,
                    threadID: nil,
                    newCount: nil
                ))
            }
        )
        if let actionQueue {
            self.actionQueue = actionQueue
        } else {
            let networkPath = NetworkPathSnapshot()
            self.actionQueue = NativeActionQueue(
                persistence: persistence,
                serviceFactory: { account in
                    let service = resolvedGmailServiceFactory(account)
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
                        gmailServiceFactory: resolvedGmailServiceFactory,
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

        let resolvedSyncEngine: NativeMailSyncEngine
        if let syncEngine {
            resolvedSyncEngine = syncEngine
        } else if syncEventObserverRegistrar == nil {
            resolvedSyncEngine = NativeMailSyncEngine(
                persistence: persistence,
                serviceFactory: resolvedGmailServiceFactory,
                intelligenceCoordinator: intelligenceCoordinator,
                onEvent: { event in
                    broadcaster.emit(event)
                }
            )
        } else {
            resolvedSyncEngine = NativeMailSyncEngine(
                persistence: persistence,
                serviceFactory: resolvedGmailServiceFactory,
                intelligenceCoordinator: intelligenceCoordinator
            )
        }
        self.syncEngine = resolvedSyncEngine

        if let syncEventObserverRegistrar {
            syncEventObserverRegistrar { event in
                broadcaster.emit(event)
            }
        } else {
            if syncEngine != nil {
                let semaphore = DispatchSemaphore(value: 0)
                Task {
                    await resolvedSyncEngine.observeEvents { event in
                        broadcaster.emit(event)
                    }
                    semaphore.signal()
                }
                semaphore.wait()
            }
        }
        self.syncEventObserverRegistrar = { callback in
            broadcaster.register(callback)
        }
    }

    convenience init() throws {
        let tokenStore = OAuthTokenStore()
        let accountLifecycle = AccountLifecycleBarrier()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            accountLifecycle: accountLifecycle
        )
        let persistence = try MailPersistenceController()
        self.init(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailIdle: GmailIdle(bearer: { account, force in
                try await oauthClient.idleBearer(email: account.email, forceRefresh: force)
            }),
            gmailServiceFactory: { account in
                GmailService(
                    account: account,
                    tokenStore: tokenStore,
                    tokenRefresher: { email in try await oauthClient.refreshAccessToken(email: email) }
                )
            },
            accountLifecycle: accountLifecycle
        )
    }

    convenience init(inMemory: Bool) throws {
        let tokenStore = OAuthTokenStore()
        let accountLifecycle = AccountLifecycleBarrier()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            accountLifecycle: accountLifecycle
        )
        let persistence = try MailPersistenceController(inMemory: inMemory)
        self.init(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailServiceFactory: { account in
                GmailService(
                    account: account,
                    tokenStore: tokenStore,
                    tokenRefresher: { email in try await oauthClient.refreshAccessToken(email: email) }
                )
            },
            accountLifecycle: accountLifecycle
        )
    }

    func start() async throws {
        scheduleAttachmentCachePrune()
        try persistence.performLaunchRecovery()
        do {
            try await reconcilePendingOutgoingAttachmentAccountCleanup()
        } catch {
            ZenLog.send.error("outgoing attachment account cleanup recovery failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        for account in try persistence.accounts() {
            do { try await syncEngine.replayPendingNotices(accountID: account.id) }
            catch { ZenLog.sync.error("Could not restore pending notifications") }
            do {
                try reconcilePendingOutgoingDraftCleanup(account: account)
            } catch {
                ZenLog.send.error("outgoing draft cleanup recovery failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        for id in try persistence.resetRunningActionsToPending() {
            var event = EngineEvent(kind: .actionRejected, accountID: id, threadID: nil, newCount: nil)
            event.rejectedActionKind = .send
            emitEvent(event)
        }
        if let queue = actionQueue as? NativeActionQueue {
            await queue.schedulePendingActions(accounts: try persistence.accounts()) { [weak self] id in
                guard let self, !(await self.syncScheduler.isPaused(accountID: id)),
                      let account = try? self.explicitAccount(id: id) else { return }
                // A removal fences new work and waits for any in-flight lease.
                try? await self.withAccountWork(account) {
                    await self.actionQueue.drainReadyActions(account: account)
                }
            }
        }
        scheduleContactIndexBackfill()
        scheduleProjectionAndRecoveryMaintenance()
        await syncScheduler.start(accountsProvider: { [weak self] in
            guard let self else { return [] }
            return try self.persistence.accounts()
        }, idle: gmailIdle) { [weak self] account in
            guard let self else { throw CancellationError() }
            // Per-tick heartbeat, in load-bearing order: pending local
            // mutations must reach Gmail before sync pulls state, or sync
            // re-imports the pre-action server state. Expired snoozes are
            // woken between drain and sync so their re-added INBOX label
            // lands before sync re-reads labels. A snooze-sweep failure
            // must never cost the user their mail sync.
            await actionQueue.drainReadyActions(account: account)
            _ = await scheduleDraftRecoveryHeartbeat(accountID: account.id)
            do {
                try await unsnoozeExpired(account: account)
            } catch {
                if !(error is CancellationError) {
                    ZenLog.sync.error("expired snooze sweep failed for \(account.email, privacy: .private(mask: .hash)): \(String(describing: type(of: error)), privacy: .public)")
                }
            }
            var syncCompleted = false
            do {
                try await syncEngine.sync(account: account)
                if try persistence.metaValue(accountID: account.id, key: NativeMailSyncEngine.historyRepairKey) != nil {
                    await syncScheduler.continueRepair(account.id)
                }
                syncCompleted = true
            } catch GmailServiceError.reauthRequired(let email) {
                guard email == account.email else {
                    throw GmailServiceError.reauthRequired(email)
                }
                // This closure is executing inside `currentRun`; the external
                // pause API intentionally awaits that task and would self-lock.
                await syncScheduler.pauseFromCurrentRun(accountID: account.id)
                emitEvent(EngineEvent(
                    kind: .reauthRequired,
                    accountID: account.id,
                    threadID: nil,
                    newCount: nil
                ))
            }
            if syncCompleted {
                do {
                    try await processDueFollowUpReminders(account: account, now: now())
                } catch {
                    if !(error is CancellationError) {
                        ZenLog.sync.error(
                            "follow-up reminder sweep failed for \(account.email, privacy: .private(mask: .hash)): \(String(describing: type(of: error)), privacy: .public)"
                        )
                    }
                }
            }
        }
    }

    /// Queues a bounded draft-recovery page on the coordinator's per-key
    /// drains. This method intentionally completes before any Gmail request
    /// finishes so draft repair cannot delay the normal mailbox heartbeat.
    @discardableResult
    func scheduleDraftRecoveryHeartbeat(accountID: String) async -> Int {
        guard let account = try? explicitAccount(id: accountID) else { return 0 }
        let persistence = persistence
        return await draftAutosaveCoordinator.scheduleRecoveryHeartbeat(
            accountID: accountID,
            limit: 20,
            loadBatch: { accountID, cursor, limit in
                try persistence.draftRecoveryBatch(
                    accountID: accountID,
                    after: cursor,
                    limit: limit
                )
            },
            recoverSelected: { [weak self] token in
                let key = token.key
                guard let self, key.accountID == account.id else { return }
                try await self.withAccountWork(account) {
                    guard let draft = try self.persistence.draftForRecovery(
                        accountID: key.accountID,
                        draftID: key.draftID
                    ), DraftRecoveryKind(draft) == token.kind else { return }
                    let service = try self.draftService(for: account)
                    guard await self.draftAutosaveCoordinator.validateRecoveryExecution(
                        token,
                        currentKind: DraftRecoveryKind(draft)
                    ) else { return }
                    if draft.syncState == .tombstoned
                        || draft.syncState == .deletePending {
                        try await Self.recoverTerminalDraft(
                            draft,
                            account: account,
                            service: service,
                            persistence: self.persistence,
                            outgoingAttachmentStore: self.outgoingAttachmentStore
                        )
                    } else if [DraftSyncState.creating, .createUncertain, .dirty].contains(
                        draft.syncState
                    ) {
                        _ = try await Self.synchronizeDraftRemote(
                            key: key,
                            account: account,
                            persistence: self.persistence,
                            gmailServiceFactory: self.gmailServiceFactory,
                            draftService: service,
                            outgoingAttachmentStore: self.outgoingAttachmentStore,
                            requestID: UUID(),
                            now: self.now(),
                            clock: self.now
                        )
                    }
                }
            }
        )
    }

    private func scheduleAttachmentCachePrune() {
        let store = attachmentFileStore
        let cutoff = now().addingTimeInterval(-30 * 86_400)
        Task.detached(priority: .utility) {
            do {
                try store.pruneCache(olderThan: cutoff)
            } catch {
                ZenLog.sync.error(
                    "attachment cache prune failed: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

    private func scheduleContactIndexBackfill() {
        let persistence = persistence
        Task.detached(priority: .utility) {
            let processInfo = ProcessInfo.processInfo
            guard !processInfo.isLowPowerModeEnabled else { return }
            switch processInfo.thermalState {
            case .serious, .critical:
                return
            case .nominal, .fair:
                break
            @unknown default:
                return
            }
            do {
                for account in try persistence.accounts() {
                    try persistence.backfillContactIndexIfNeeded(accountID: account.id)
                    await Task.yield()
                }
            } catch {
                ZenLog.sync.error("contact index backfill failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Projection migrations and recovery scans are local/repair work, not a
    /// reason to wake the Gmail heartbeat every few seconds. Run them at utility
    /// priority in bounded passes and let user-triggered action APIs retain the
    /// immediate network path.
    private func scheduleProjectionAndRecoveryMaintenance() {
        let persistence = persistence
        let gmailServiceFactory = gmailServiceFactory
        let outgoingAttachmentStore = outgoingAttachmentStore
        let emitEvent = emitEvent
        Task.detached(priority: .utility) { [weak self] in
            do {
                guard let self else { return }
                var legacyInboxRepairState = LegacyInboxProjectionRepairState.needsWork
                while !Task.isCancelled {
                    let processInfo = ProcessInfo.processInfo
                    guard !processInfo.isLowPowerModeEnabled else { return }
                    switch processInfo.thermalState {
                    case .serious, .critical:
                        return
                    case .nominal, .fair:
                        break
                    @unknown default:
                        return
                    }
                    if case .needsWork = legacyInboxRepairState {
                        legacyInboxRepairState = await self.reconcileLegacyInboxProjectionRepair()
                    }
                    // Avoid a utility-loop retry storm while Gmail is offline.
                    // A later launch/background-maintenance pass retries the
                    // untouched compatibility cursor before any index work.
                    if legacyInboxRepairState == .deferred { break }
                    let projectionComplete = try persistence.advanceThreadProjectionMigration()
                    let mailboxIndexProgress: MailboxIndexMigrationProgress
                    if legacyInboxRepairState == .complete {
                        mailboxIndexProgress = try persistence.advanceMailboxIndexMigrationProgress()
                    } else {
                        // Cached INBOX labels are ambiguous until Gmail has
                        // reconciled every legacy candidate. Do not let a
                        // local index backfill expose them while offline.
                        mailboxIndexProgress = MailboxIndexMigrationProgress(
                            isComplete: false,
                            hasProtectedRows: false
                        )
                    }
                    if projectionComplete,
                       legacyInboxRepairState == .complete,
                       mailboxIndexProgress.isComplete {
                        break
                    }
                    if legacyInboxRepairState == .complete,
                       mailboxIndexProgress.hasProtectedRows {
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50), tolerance: .milliseconds(25))
                }
                for account in try persistence.accounts() {
                    try self.reconcilePendingOutgoingDraftCleanup(account: account)
                    try await NativeSendService(
                        persistence: persistence,
                        gmailServiceFactory: gmailServiceFactory,
                        attachmentStagingStore: outgoingAttachmentStore,
                        onEvent: emitEvent
                    ).reconcilePendingSentMessages(account: account)
                }
            } catch {
                if !(error is CancellationError) {
                    ZenLog.sync.error("utility recovery maintenance failed: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
    }

    /// Reconciles one bounded compatibility page against Gmail's current
    /// metadata. The marker remains untouched on any unknown/offline response;
    /// persistence advances it only in the final conditional apply transaction.
    private func reconcileLegacyInboxProjectionRepair() async -> LegacyInboxProjectionRepairState {
        do {
            let batch = try persistence.legacyInboxProjectionRepairBatch()
            guard !batch.isComplete else { return .complete }
            guard !batch.candidates.isEmpty else { return .deferred }
            let accountsByID = Dictionary(
                uniqueKeysWithValues: try persistence.accounts().map { ($0.id, $0) }
            )
            var remoteStates = [LegacyInboxProjectionRemoteState]()
            remoteStates.reserveCapacity(batch.candidates.count)
            for candidate in batch.candidates {
                guard let account = accountsByID[candidate.accountID] else {
                    // A removed account no longer has a remote source to
                    // reconcile. Treat the residual cache row as missing.
                    remoteStates.append(.missing)
                    continue
                }
                do {
                    let state = try await withAccountWork(account) {
                        try await self.syncEngine.legacyInboxProjectionRemoteState(
                            threadID: candidate.threadID,
                            account: account
                        )
                    }
                    remoteStates.append(state)
                } catch let error as ZenMailExplicitOperationError
                    where error == .accountNotFound {
                    remoteStates.append(.missing)
                }
            }

            let result = try persistence.applyLegacyInboxProjectionRepairBatch(
                batch,
                remoteStates: remoteStates
            )
            for thread in result.updatedThreads {
                emitEvent(EngineEvent(
                    kind: .emailUpdated,
                    accountID: thread.accountID,
                    threadID: thread.threadID,
                    newCount: nil
                ))
            }
            return result.didAdvanceCursor ? .needsWork : .deferred
        } catch is CancellationError {
            return .deferred
        } catch {
            ZenLog.sync.error(
                "legacy inbox projection reconciliation deferred: \(String(describing: type(of: error)), privacy: .public)"
            )
            return .deferred
        }
    }

    func performBackgroundMaintenance() async {
        let store = attachmentFileStore
        let cutoff = now().addingTimeInterval(-30 * 86_400)
        do {
            try store.pruneCache(olderThan: cutoff)
        } catch {
            ZenLog.sync.error("background attachment maintenance failed")
        }

        // Finished actions stay a week for status reads and receipts; the batch delete is bounded,
        // so it runs even when the heavier maintenance below defers.
        let actionCutoff = now().addingTimeInterval(-7 * 86_400)
        do {
            for account in try persistence.accounts() {
                try persistence.pruneFinishedUserActions(accountID: account.id, olderThan: actionCutoff)
            }
        } catch {
            ZenLog.sync.error("background action pruning failed")
        }

        let processInfo = ProcessInfo.processInfo
        guard BackgroundMaintenanceEligibility.shouldRun(
            isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled,
            thermalState: processInfo.thermalState
        ) else { return }
        do {
            let legacyInboxRepairState = await reconcileLegacyInboxProjectionRepair()
            for account in try persistence.accounts() {
                try persistence.backfillContactIndexIfNeeded(accountID: account.id)
                _ = try persistence.advanceThreadProjectionMigration()
                if legacyInboxRepairState == .complete {
                    _ = try persistence.advanceMailboxIndexMigrationProgress()
                }
                try reconcilePendingOutgoingDraftCleanup(account: account)
                try await NativeSendService(
                    persistence: persistence,
                    gmailServiceFactory: gmailServiceFactory,
                    attachmentStagingStore: outgoingAttachmentStore,
                    onEvent: emitEvent
                ).reconcilePendingSentMessages(account: account)
            }
        } catch {
            ZenLog.sync.error("background maintenance failed")
        }
    }

    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        return try persistence.threadProjection(accountID: activeAccountID, mailbox: mailbox)
    }

    /// Reads one system-mailbox page directly from the local SQLite projection.
    ///
    /// This override is the production performance boundary: unlike the
    /// protocol's array-backed default, it never materializes the complete
    /// mailbox before slicing the requested page.
    ///
    /// - Parameters:
    ///   - mailbox: System mailbox to query for the active account.
    ///   - direction: Newest edge or adjacent keyset cursor.
    ///   - limit: Maximum number of rows to return.
    /// - Returns: A bounded newest-to-oldest page and continuation flag.
    /// - Throws: Persistence failures.
    func threadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return MailThreadPage(threads: [], hasMore: false)
        }
        let account = try explicitAccount(id: activeAccountID)
        let localPage = try persistence.threadProjectionPage(
            accountID: activeAccountID,
            mailbox: mailbox,
            direction: direction,
            limit: limit
        )
        guard let scope = remoteScope(for: mailbox) else { return localPage }
        return try await demandPage(
            localPage: localPage,
            direction: direction,
            limit: limit,
            account: account,
            scope: scope,
            reload: {
                try self.persistence.threadProjectionPage(
                    accountID: activeAccountID,
                    mailbox: mailbox,
                    direction: direction,
                    limit: limit
                )
            }
        )
    }

    func localThreadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return MailThreadPage(threads: [], hasMore: false)
        }
        let page = try persistence.threadProjectionPage(
            accountID: activeAccountID,
            mailbox: mailbox,
            direction: direction,
            limit: limit
        )
        // Consult only the persisted cursor. An exact-size cached page
        // does not imply Gmail reached the end.
        guard case .newest = direction, !page.hasMore, let scope = remoteScope(for: mailbox) else { return page }
        let more = try await syncEngine.remoteThreadPageHasMore(accountID: activeAccountID, scope: scope)
        return MailThreadPage(threads: page.threads, hasMore: more)
    }

    func threads(labelID: String, accountID: String) async throws -> [MailThread] {
        _ = try explicitAccount(id: accountID)
        return try persistence.threadProjection(accountID: accountID, labelID: labelID)
    }

    /// Reads one account-label page directly from the local SQLite projection.
    ///
    /// - Parameters:
    ///   - labelID: Gmail label identifier scoped to `accountID`.
    ///   - accountID: Explicit account that owns the label.
    ///   - direction: Newest edge or adjacent keyset cursor.
    ///   - limit: Maximum number of rows to return.
    /// - Returns: A bounded newest-to-oldest page and continuation flag.
    /// - Throws: Account validation, label validation, or persistence failures.
    func threadPage(
        labelID: String,
        accountID: String,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        let account = try explicitAccount(id: accountID)
        let localPage = try persistence.threadProjectionPage(
            accountID: accountID,
            labelID: labelID,
            direction: direction,
            limit: limit
        )
        return try await demandPage(
            localPage: localPage,
            direction: direction,
            limit: limit,
            account: account,
            scope: .label(labelID, includeSpamTrash: false),
            reload: {
                try self.persistence.threadProjectionPage(
                    accountID: accountID,
                    labelID: labelID,
                    direction: direction,
                    limit: limit
                )
            }
        )
    }

    /// Uses Gmail's authoritative Inbox label count when available without
    /// forcing every Inbox page into the local cache.
    ///
    /// - Parameter mailbox: System mailbox to count for the active account.
    /// - Returns: Complete unread count, or zero before an account is active.
    /// - Throws: Persistence failures.
    func localUnreadInboxCount(accountID: String) async throws -> Int? {
        try persistence.unreadThreadCount(accountID: accountID, mailbox: .inbox)
    }

    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        guard let activeAccountID = try persistence.activeAccountID() else { return 0 }
        let localCount = try persistence.unreadThreadCount(
            accountID: activeAccountID,
            mailbox: mailbox
        )
        guard mailbox == .inbox else { return localCount }

        do {
            let account = try explicitAccount(id: activeAccountID)
            let label = try await gmailServiceFactory(account).fetchLabel(id: "INBOX")
            guard let unread = label.threadsUnread?.intValue, unread >= 0 else {
                return localCount
            }
            return unread
        } catch {
            ZenLog.sync.error(
                "authoritative Inbox unread count unavailable; using local cache: \(String(describing: type(of: error)), privacy: .public)"
            )
            return localCount
        }
    }

    private func hydrate(_ threadID: String, account: Account) async throws {
        try await withAccountWork(account) {
            try await syncEngine.hydrateThread(id: threadID, account: account)
        }
    }

    func messages(threadID: String) async throws -> [MailMessage] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        if try persistence.threadRequiresContentHydration(
            accountID: activeAccountID,
            threadID: threadID
        ) {
            try await hydrate(threadID, account: explicitAccount(id: activeAccountID))
        }
        return try persistence.messageProjection(accountID: activeAccountID, threadID: threadID)
    }

    func readingPane(threadID: String) async throws -> ReadingPaneSnapshot {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return ReadingPaneSnapshot(messages: [], attachmentsByMessageID: [:])
        }
        if try persistence.threadRequiresContentHydration(
            accountID: activeAccountID,
            threadID: threadID
        ) {
            try await hydrate(threadID, account: explicitAccount(id: activeAccountID))
        }
        return try persistence.readingPaneProjection(
            accountID: activeAccountID,
            threadID: threadID
        )
    }

    func locallyAvailableReadingPane(
        threadID: String
    ) async throws -> ReadingPaneSnapshot? {
        guard let activeAccountID = try persistence.activeAccountID(),
              try persistence.threadHasCompleteLocalContent(
                  accountID: activeAccountID,
                  threadID: threadID
              )
        else { return nil }
        var snapshot = try persistence.readingPaneProjection(
            accountID: activeAccountID,
            threadID: threadID
        )
        snapshot.requiresContentRefresh = try persistence.threadRequiresContentHydration(
            accountID: activeAccountID,
            threadID: threadID
        )
        return snapshot
    }

    func thread(id: String, accountID: String) async throws -> MailThread? {
        _ = try explicitAccount(id: accountID)
        return try persistence.threadProjection(accountID: accountID, threadID: id)
    }

    func threads(ids: [String], accountID: String) async throws -> [MailThread] {
        _ = try explicitAccount(id: accountID)
        return try persistence.threadProjections(accountID: accountID, threadIDs: ids)
    }

    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage] {
        let account = try explicitAccount(id: accountID)
        guard try persistence.threadExists(accountID: accountID, threadID: threadID) else {
            throw ZenMailExplicitOperationError.resourceNotFound
        }
        if try persistence.threadRequiresContentHydration(
            accountID: accountID,
            threadID: threadID
        ) {
            try await hydrate(threadID, account: account)
        }
        return try persistence.messageProjection(accountID: accountID, threadID: threadID, limit: limit)
    }

    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage? {
        _ = try explicitAccount(id: accountID)
        guard try persistence.threadExists(accountID: accountID, threadID: threadID) else {
            throw ZenMailExplicitOperationError.resourceNotFound
        }
        return try persistence.latestMessageProjection(accountID: accountID, threadID: threadID)
    }

    func domainAvatar(email: String, senderName: String?) async throws -> String {
        try await domainAvatarService.avatar(email: email, senderName: senderName)
    }

    func attachments(messageID: String) async throws -> [MessageAttachment] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        return try persistence.attachments(accountID: activeAccountID, messageID: messageID)
    }

    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] {
        _ = try explicitAccount(id: accountID)
        return try persistence.attachments(accountID: accountID, messageID: messageID)
    }

    func attachmentData(messageID: String, attachmentID: String) async throws -> Data {
        guard let account = try activeAccount() else { throw GmailServiceError.missingAccount }
        return try await attachmentData(messageID: messageID, attachmentID: attachmentID, accountID: account.id)
    }

    func attachmentData(messageID: String, attachmentID: String, accountID: String) async throws -> Data {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try await resolvedAttachmentData(
                messageID: messageID,
                attachmentID: attachmentID,
                account: account
            ).data
        }
    }

    func downloadAttachment(messageID: String, attachmentID: String, filename: String) async throws -> String {
        guard let account = try activeAccount() else { throw GmailServiceError.missingAccount }
        return try await downloadAttachment(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: account.id
        )
    }

    func downloadAttachment(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            if let record = try persistence.attachmentRepairRecord(
                accountID: account.id,
                messageID: messageID,
                attachmentID: attachmentID
            ), let cachedPath = try attachmentFileStore.reusableCachedFilePath(
                accountID: account.id,
                messageID: messageID,
                attachmentID: attachmentID,
                filename: filename,
                expectedByteCount: record.sizeBytes
            ) {
                return cachedPath
            }
            let resolved = try await resolvedAttachmentData(
                messageID: messageID,
                attachmentID: attachmentID,
                account: account
            )
            return try attachmentFileStore.writeCache(
                resolved.data,
                accountID: account.id,
                messageID: messageID,
                attachmentID: resolved.attachmentID,
                filename: filename
            )
        }
    }

    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String) async throws -> String {
        guard let account = try activeAccount() else { throw GmailServiceError.missingAccount }
        return try await saveAttachmentToDownloads(
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            accountID: account.id
        )
    }

    func saveAttachmentToDownloads(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let resolved = try await resolvedAttachmentData(
                messageID: messageID,
                attachmentID: attachmentID,
                account: account
            )
            return try attachmentFileStore.writeDownload(resolved.data, filename: filename)
        }
    }

    private func resolvedAttachmentData(
        messageID: String,
        attachmentID: String,
        account: Account
    ) async throws -> (data: Data, attachmentID: String) {
        let service = gmailServiceFactory(account)
        guard let record = try persistence.attachmentRepairRecord(
            accountID: account.id,
            messageID: messageID,
            attachmentID: attachmentID
        ) else {
            let data = try await service.fetchAttachment(messageID: messageID, attachmentID: attachmentID)
            return (data, attachmentID)
        }

        let repairStatus: Int
        do {
            let data = try await service.fetchAttachment(messageID: messageID, attachmentID: attachmentID)
            return (data, attachmentID)
        } catch let error as GmailServiceError {
            guard case .requestFailed(let failure) = error,
                  failure.statusCode == 400 || failure.statusCode == 404 else {
                throw error
            }
            repairStatus = failure.statusCode
        }

        ZenLog.sync.notice("attachment repair started status=\(repairStatus, privacy: .public)")
        try Task.checkCancellation()
        let rawMessage: GmailRawMessage
        do {
            rawMessage = try await service.fetchRawMessage(id: messageID)
        } catch let error as CancellationError {
            throw error
        } catch {
            ZenLog.sync.error("attachment repair raw fetch failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
        try Task.checkCancellation()
        let freshID: String
        do {
            let parsed = try GmailMessageParser().parse(rawMessage)
            freshID = try replacementAttachmentID(in: parsed.attachments, for: record)
        } catch {
            ZenLog.sync.error("attachment repair selection failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }

        try Task.checkCancellation()
        let data: Data
        do {
            data = try await service.fetchAttachment(messageID: messageID, attachmentID: freshID)
        } catch let error as CancellationError {
            throw error
        } catch {
            ZenLog.sync.error("attachment repair retry failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }

        try Task.checkCancellation()
        do {
            try attachmentIDReplacer(record, freshID)
        } catch let error as CancellationError {
            throw error
        } catch {
            ZenLog.sync.error("attachment repair persistence failed type=\(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
        ZenLog.sync.notice("attachment repair completed")
        return (data, freshID)
    }

    private func replacementAttachmentID(
        in candidates: [ParsedAttachment],
        for record: AttachmentRepairRecord
    ) throws -> String {
        let filenameAndMIME: (ParsedAttachment) -> Bool = { candidate in
            candidate.filename == record.filename
                && candidate.mimeType.caseInsensitiveCompare(record.mimeType) == .orderedSame
        }
        let selected: ParsedAttachment
        if let storedCID = MailContentID.normalizedIdentifier(record.contentID) {
            let cidMatches = candidates.filter {
                MailContentID.normalizedIdentifier($0.contentID) == storedCID
            }
            if cidMatches.count == 1 {
                selected = cidMatches[0]
            } else if cidMatches.count > 1 {
                let tied = cidMatches.filter(filenameAndMIME)
                guard tied.count == 1 else { throw AttachmentRepairError.ambiguous }
                selected = tied[0]
            } else {
                selected = try uniqueFilenameAndMIMECandidate(candidates.filter(filenameAndMIME))
            }
        } else {
            selected = try uniqueFilenameAndMIMECandidate(candidates.filter(filenameAndMIME))
        }
        guard !selected.attachmentId.isEmpty else { throw AttachmentRepairError.emptyFreshID }
        guard selected.attachmentId != record.attachmentID else { throw AttachmentRepairError.unchangedID }
        return selected.attachmentId
    }

    private func uniqueFilenameAndMIMECandidate(
        _ candidates: [ParsedAttachment]
    ) throws -> ParsedAttachment {
        guard !candidates.isEmpty else { throw AttachmentRepairError.noMatch }
        guard candidates.count == 1 else { throw AttachmentRepairError.ambiguous }
        return candidates[0]
    }

    func archive(threadID: String) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await archive(threadID: threadID, accountID: account.id, requestID: UUID())
        } catch ZenMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func archive(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .archive,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: nil
        )
    }

    func markRead(threadID: String) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await markRead(threadID: threadID, accountID: account.id, requestID: UUID())
        } catch ZenMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func markRead(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .markRead,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: nil
        )
    }

    func markUnread(threadID: String) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await markUnread(threadID: threadID, accountID: account.id, requestID: UUID())
        } catch ZenMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func markUnread(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .markUnread,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: nil
        )
    }

    func snooze(threadID: String, until: Int64) async throws {
        guard let account = try activeAccount() else { return }
        do {
            _ = try await snooze(threadID: threadID, until: until, accountID: account.id, requestID: UUID())
        } catch ZenMailExplicitOperationError.resourceNotFound {
            return
        }
    }

    func snooze(threadID: String, until: Int64, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .snooze,
            threadID: threadID,
            accountID: accountID,
            requestID: requestID,
            until: until
        )
    }

    func setFollowUpReminder(
        threadID: String,
        dueAt: Int64?,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await mailboxMutationSequencer.run(accountID: accountID, threadID: threadID) {
            let account = try self.explicitAccount(id: accountID)
            return try await self.withAccountWork(account) {
                guard try self.persistence.threadExists(accountID: accountID, threadID: threadID) else {
                    throw ZenMailExplicitOperationError.resourceNotFound
                }
                if let dueAt {
                    try self.persistence.upsertFollowUpReminder(FollowUpReminder(
                        accountID: accountID,
                        threadID: threadID,
                        createdAt: self.now(),
                        dueAt: Date(timeIntervalSince1970: TimeInterval(dueAt)),
                        senderIdentity: account.email
                    ))
                } else {
                    try self.persistence.removeFollowUpReminder(
                        accountID: accountID,
                        threadID: threadID
                    )
                }
                return .accepted
            }
        }
    }

    func trash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .trash, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func untrash(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .untrash, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func markSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .markSpam, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func unmarkSpam(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .unmarkSpam, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func star(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .star, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func unstar(threadID: String, accountID: String, requestID: UUID) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .unstar, threadID: threadID, accountID: accountID, requestID: requestID, until: nil
        )
    }

    func applyLabel(
        threadID: String, labelID: String, accountID: String, requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .applyLabel, threadID: threadID, accountID: accountID,
            requestID: requestID, until: nil, labelID: labelID
        )
    }

    func removeLabel(
        threadID: String, labelID: String, accountID: String, requestID: UUID
    ) async throws -> NativeMailboxActionResult {
        try await runMailboxAction(
            kind: .removeLabel, threadID: threadID, accountID: accountID,
            requestID: requestID, until: nil, labelID: labelID
        )
    }

    /// Sweeps `account`'s expired snoozes: clears the local snooze state so
    /// the thread re-enters the inbox projection immediately, enqueues the
    /// remote `.unsnooze` (Gmail `batchModify addLabelIDs: ["INBOX"]` +
    /// `removeSnoozedItem`), and emits `.emailUnsnoozed` for the UI. Called
    /// from the sync heartbeat, so it takes an explicit `account` rather than
    /// relying on the active account. Idempotent: once a thread's
    /// SnoozedItem row is removed (by the `.unsnooze` executor), it no longer
    /// matches the expired-scan, so re-running this is a no-op for it.
    func unsnoozeExpired(account: Account, now: Date = Date()) async throws {
        try persistence.reapExpiredOrphanedSnoozes(accountID: account.id, now: now)
        let expiredThreadIDs = try persistence.expiredSnoozedThreadIDs(accountID: account.id, now: now)
        for threadID in expiredThreadIDs {
            let messageIDs = try persistence.messageIDsForThread(accountID: account.id, threadID: threadID)
            guard !messageIDs.isEmpty else { continue }
            let requestID = UUID()
            let payload = NativeUserActionPayload(threadID: threadID, messageIDs: messageIDs, until: nil)
            _ = try persistence.stageMailboxIntent(
                accountID: account.id,
                kind: .unsnooze,
                dedupeKey: "unsnooze:\(threadID)",
                payload: payload,
                operationRequestID: requestID
            )
            _ = try await actionQueue.enqueueAndRun(
                kind: .unsnooze,
                targetID: threadID,
                dedupeKey: "unsnooze:\(threadID)",
                payload: payload,
                account: account,
                requestID: requestID
            )
            emitEvent(EngineEvent(kind: .emailUnsnoozed, accountID: account.id, threadID: threadID, newCount: nil))
        }
    }

    /// Runs only after a successful account sync, so a newly arrived reply is
    /// observed before deciding to resurface the thread. The local projection
    /// updates before the existing unsnooze queue reaches Gmail; if queueing
    /// itself fails, the exact prior labels and marker are restored.
    func processDueFollowUpReminders(account: Account, now: Date) async throws {
        let reminders = try persistence.dueFollowUpReminders(
            accountID: account.id,
            now: now,
            limit: 25
        )
        for reminder in reminders {
            try Task.checkCancellation()
            let messages = try persistence.messageProjection(
                accountID: account.id,
                threadID: reminder.threadID
            )
            if FollowUpReminderPolicy.hasNewerInboundReply(reminder, messages: messages) {
                try persistence.removeFollowUpReminder(
                    accountID: account.id,
                    threadID: reminder.threadID
                )
                continue
            }
            let messageIDs = try persistence.messageIDsForThread(
                accountID: account.id,
                threadID: reminder.threadID
            )
            guard !messageIDs.isEmpty else {
                try persistence.removeFollowUpReminder(
                    accountID: account.id,
                    threadID: reminder.threadID
                )
                continue
            }
            let requestID = UUID()
            guard let rollback = try persistence.prepareFollowUpResurface(
                reminder,
                messageIDs: messageIDs,
                requestID: requestID
            ) else {
                try persistence.removeFollowUpReminder(
                    accountID: account.id,
                    threadID: reminder.threadID
                )
                continue
            }
            do {
                _ = try await actionQueue.enqueueAndRun(
                    kind: .unsnooze,
                    targetID: reminder.threadID,
                    dedupeKey: "unsnooze:\(reminder.threadID)",
                    payload: .init(
                        threadID: reminder.threadID,
                        messageIDs: messageIDs,
                        until: nil
                    ),
                    account: account,
                    requestID: requestID
                )
                try persistence.removeFollowUpReminder(
                    accountID: account.id,
                    threadID: reminder.threadID,
                    clearResurfacedFlag: false
                )
                emitEvent(EngineEvent(
                    kind: .emailUnsnoozed,
                    accountID: account.id,
                    threadID: reminder.threadID,
                    newCount: nil
                ))
            } catch {
                try persistence.rollbackFollowUpResurface(rollback)
                throw error
            }
        }
    }

    func startOAuth() async throws -> OAuthRequest {
        try await oauthClient.startOAuth()
    }

    func startOAuth(access: GoogleMailboxAccess) async throws -> OAuthRequest {
        try await oauthClient.startOAuth(access: access)
    }

    private func withCalendar<T: Sendable>(_ id: String, _ operation: (GoogleCalendarClient) async throws -> T) async throws -> T {
        let account = try explicitAccount(id: id)
        return try await withAccountWork(account) {
            let client = GoogleCalendarClient(accountID: id, transport: URLSessionGmailHTTPTransport()) { [oauthClient] force in
                try await oauthClient.calendarBearer(email: account.email, forceRefresh: force)
            }
            return try await operation(client)
        }
    }

    func calendarSources(accountID: String) async throws -> [ScheduleSource] {
        try await withCalendar(accountID) { try await $0.sources() }
    }

    func events(in source: ScheduleSource, during interval: DateInterval) async throws -> [ScheduleEvent] {
        try await withCalendar(source.accountID) { try await $0.events(in: source, during: interval) }
    }

    func changeEvent(_ change: ScheduleChange) async throws {
        try await withCalendar(change.source.accountID) { try await $0.apply(change) }
    }

    func googleAccess(accountID: Account.ID) async throws -> GoogleMailboxAccess {
        let account = try explicitAccount(id: accountID)
        return try await oauthClient.access(for: account.email)
    }

    func finishOAuth(callbackURL: String) async throws -> Account {
        let account = try await oauthClient.finishOAuth(callbackURL: callbackURL)
        try persistence.upsertAccount(account, makeActive: true)
        await accountLifecycle.reactivate(accountID: account.id, email: account.email)
        await syncScheduler.accountChanged(account.id)
        return account
    }

    func finishReconnectOAuth(callbackURL: String, expectedAccountID: Account.ID) async throws -> Account {
        let existingAccount = try explicitAccount(id: expectedAccountID)
        return try await withAccountWork(existingAccount) {
            let account: Account
            do {
                account = try await oauthClient.finishReconnectOAuth(
                    callbackURL: callbackURL,
                    expectedAccountID: expectedAccountID,
                    beforeTokenStore: { email in
                        try registerCredentialAlias(accountID: expectedAccountID, email: email)
                    }
                )
            } catch NativeOAuthClientError.accountMismatch {
                throw ZenMailEngineReconnectError.accountMismatch
            }
            if normalizedEmail(account.email) != normalizedEmail(existingAccount.email) {
                try await removeStoredTokens(existingAccount.email)
            }
            try persistence.upsertAccount(account, makeActive: false)
            try clearCredentialAliases(accountID: expectedAccountID)
            return account
        }
    }

    func accounts() async throws -> [Account] {
        try persistence.accounts()
    }

    func switchAccount(id: String) async throws {
        guard try persistence.accounts().contains(where: { $0.id == id }) else {
            throw MailPersistenceError.accountNotFound(id: id)
        }
        let previousAccountID = try persistence.activeAccountID()
        if let previousAccountID, previousAccountID != id {
            await draftAutosaveCoordinator.fenceAccount(previousAccountID)
        }
        try persistence.setActiveAccount(id: id)
    }

    func activeAccountID() async throws -> String? {
        try persistence.activeAccountID()
    }

    func resumeSync(accountID: Account.ID) async throws {
        try await syncScheduler.resumeAndTrigger(accountID: accountID)
    }

    func removeAccount(id: Account.ID) async throws -> AccountRemovalResult {
        let existingAccounts = try persistence.accounts()
        guard let account = existingAccounts.first(where: { $0.id == id }) else {
            return AccountRemovalResult(
                accounts: existingAccounts,
                activeAccountID: try persistence.activeAccountID(),
                removed: false
            )
        }

        var removal: AccountLifecycleBarrier.Removal
        do {
            removal = try await accountLifecycle.beginRemoval(accountID: id)
        } catch {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        do {
            try await syncScheduler.pause(accountID: id)
            guard !(await draftAutosaveCoordinator.hasUnflushedChanges(id)),
                  try !persistence.hasUnfinishedWork(accountID: id) else { throw AccountHasUnfinishedWork() }
            if let queue = actionQueue as? NativeActionQueue { await queue.cancelDeadline(id) }
            let drainedAccount = try persistence.accounts().first(where: { $0.id == id })
            let credentialAliases = try credentialAliases(accountID: id)
            let allAccounts = try persistence.accounts()
            let protectedEmails = Set(allAccounts.filter { $0.id != id }.map { normalizedEmail($0.email) })
            let safeCredentialEmails = Set(
                [account.email, drainedAccount?.email].compactMap { $0 } + credentialAliases
            ).filter { !protectedEmails.contains(normalizedEmail($0)) }
            for email in safeCredentialEmails {
                removal = try await accountLifecycle.extendRemoval(removal, email: email)
            }
            let cleanupMarkerKey = Self.outgoingAttachmentAccountCleanupMetaKeyPrefix + id
            try persistence.setMetaValue(
                accountID: "",
                key: cleanupMarkerKey,
                value: try outgoingAttachmentAccountCleanupMarkerValue(accountID: id, emails: safeCredentialEmails.sorted())
            )
            let activeAccountID = try removePersistedAccount(id)
            do {
                try await purgeRemovedAccount(id, emails: safeCredentialEmails.sorted())
                try persistence.deleteMetaValue(accountID: "", key: cleanupMarkerKey)
            } catch {
                ZenLog.send.error("outgoing attachment cleanup failed after account removal: \(String(describing: type(of: error)), privacy: .public)")
            }
            let remainingAccounts = existingAccounts.filter { $0.id != id }
            await syncScheduler.clearPause(accountID: id)
            do {
                try await syncScheduler.triggerNow()
            } catch {
                ZenLog.sync.error("post-removal sync trigger failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            emitEvent(EngineEvent(
                kind: .emailUpdated,
                accountID: activeAccountID,
                threadID: nil,
                newCount: nil
            ))
            await accountLifecycle.finishRemoval(removal, removed: true)
            return AccountRemovalResult(
                accounts: remainingAccounts,
                activeAccountID: activeAccountID,
                removed: true
            )
        } catch {
            if let accountStillExists = try? persistence.accounts().contains(where: { $0.id == id }),
               accountStillExists {
                try? persistence.deleteMetaValue(
                    accountID: "",
                    key: Self.outgoingAttachmentAccountCleanupMetaKeyPrefix + id
                )
            }
            await syncScheduler.clearPause(accountID: id)
            await accountLifecycle.finishRemoval(removal, removed: false)
            await syncScheduler.accountChanged(id)
            throw error
        }
    }

    func reconcilePendingOutgoingAttachmentAccountCleanup() async throws {
        let existingAccountIDs = Set(try persistence.accounts().map(\.id))
        var firstError: Error?
        for obligation in try persistence.metaValues(
            accountID: "",
            keyPrefix: Self.outgoingAttachmentAccountCleanupMetaKeyPrefix
        ) {
            guard let marker = try? JSONDecoder().decode(
                OutgoingAttachmentAccountCleanupMarker.self,
                from: Data(obligation.value.utf8)
            ), marker.status == "pendingRemoval"
            else {
                ZenLog.send.error("invalid outgoing attachment account cleanup marker retained")
                continue
            }
            do {
                if !existingAccountIDs.contains(marker.accountID) {
                    try await purgeRemovedAccount(marker.accountID, emails: marker.credentialEmails ?? [])
                }
                try persistence.deleteMetaValue(accountID: "", key: obligation.key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    private func purgeRemovedAccount(_ id: String, emails: [String]) async throws {
        let retained = Set(try persistence.accounts().map { normalizedEmail($0.email) })
        for email in emails where !retained.contains(normalizedEmail(email)) {
            try await removeStoredTokens(email)
        }
        try attachmentFileStore.removePreviews(accountID: id)
        try removeOutgoingAttachmentAccount(id)
    }

    private func outgoingAttachmentAccountCleanupMarkerValue(accountID: String, emails: [String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(OutgoingAttachmentAccountCleanupMarker(
            accountID: accountID,
            status: "pendingRemoval", credentialEmails: emails
        ))
        return String(decoding: data, as: UTF8.self)
    }

    func searchContacts(query: String) async throws -> [Contact] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        return try persistence.contacts(accountID: activeAccountID, query: query, limit: 20)
    }

    func cachedSearch(query: String, accountID: String) async throws -> [MailThread] {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try persistence.searchThreadProjection(accountID: accountID, query: query, limit: 50)
        }
    }

    func searchThreads(query: String, pageToken: String?) async throws -> SearchPage {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return SearchPage(threads: [], nextPageToken: nil)
        }
        return try await searchThreads(query: query, pageToken: pageToken, limit: Int.max, accountID: activeAccountID)
    }

    func searchThreads(query: String, pageToken: String?, limit: Int, accountID: String) async throws -> SearchPage {
        let account = try explicitAccount(id: accountID)
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SearchPage(threads: [], nextPageToken: nil)
        }
        return try await withAccountWork(account) {
            try await syncEngine.searchThreads(
                query: query,
                pageToken: pageToken,
                limit: limit,
                account: account
            )
        }
    }

    func labels(accountID: String) async throws -> [GmailLabel] {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let response = try await gmailServiceFactory(account).fetchLabels()
            return (response.labels ?? [])
                .compactMap { label -> GmailLabel? in
                    guard label.type == "user",
                          let id = label.identifier,
                          let name = label.name,
                          !id.isEmpty,
                          !name.isEmpty,
                          id.utf8.count <= 1_024,
                          name.utf8.count <= 4_096 else { return nil }
                    return GmailLabel(id: id, name: name)
                }
                .sorted {
                    let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                    return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
                }
                .prefix(10_000)
                .map { $0 }
        }
    }

    /// Fetches optional label chrome separately so the sidebar can publish the
    /// label list immediately instead of waiting on one detail request per row.
    func labelDetails(_ label: GmailLabel, accountID: String) async throws -> GmailLabel {
        let account = try explicitAccount(id: accountID)
        let details = try await withAccountWork(account) {
            try await gmailServiceFactory(account).fetchLabel(id: label.id)
        }
        let unreadCount = max(0, details.threadsUnread?.intValue ?? 0)
        let colorHex = details.color?.backgroundColor.flatMap { value -> String? in
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let digits = normalized.hasPrefix("#") ? String(normalized.dropFirst()) : normalized
            guard digits.count == 6, UInt64(digits, radix: 16) != nil else { return nil }
            return "#\(digits)"
        }
        let name = details.name.flatMap { $0.isEmpty ? nil : $0 } ?? label.name
        return GmailLabel(
            id: label.id,
            name: name,
            colorHex: colorHex,
            unreadThreadCount: unreadCount
        )
    }

    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        let account = try explicitAccount(id: accountID)
        let created = try await withAccountWork(account) {
            try await gmailServiceFactory(account).createLabel(
                name: name,
                backgroundColor: backgroundColor,
                textColor: textColor
            )
        }
        guard let id = created.identifier, !id.isEmpty else {
            throw ZenMailExplicitOperationError.unsupported
        }
        return GmailLabel(
            id: id,
            name: created.name.flatMap { $0.isEmpty ? nil : $0 } ?? name,
            colorHex: created.color?.backgroundColor ?? backgroundColor,
            unreadThreadCount: max(0, created.threadsUnread?.intValue ?? 0)
        )
    }

    func updateLabelColor(
        _ label: GmailLabel,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        let account = try explicitAccount(id: accountID)
        let updated = try await withAccountWork(account) {
            try await gmailServiceFactory(account).updateLabelColor(
                id: label.id,
                backgroundColor: backgroundColor,
                textColor: textColor
            )
        }
        return GmailLabel(
            id: label.id,
            name: updated.name.flatMap { $0.isEmpty ? nil : $0 } ?? label.name,
            colorHex: updated.color?.backgroundColor ?? backgroundColor,
            unreadThreadCount: updated.threadsUnread.map { max(0, $0.intValue) }
                ?? label.unreadThreadCount
        )
    }

    func deleteLabel(_ label: GmailLabel, accountID: String) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try await gmailServiceFactory(account).deleteLabel(id: label.id)
        }
    }

    func parseSnoozeDate(_ input: String) async throws -> SnoozeOption? {
        let phrase = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let now = now()
        let date: Date
        let label: String

        switch phrase {
        case "later today":
            date = SnoozePresets.laterToday(from: now, calendar: calendar)
            guard date > now, calendar.isDate(date, inSameDayAs: now) else {
                return nil
            }
            label = "Later today"
        case "tomorrow":
            date = SnoozePresets.tomorrowMorning(from: now, calendar: calendar)
            label = "Tomorrow morning"
        case "this weekend":
            date = SnoozePresets.thisWeekend(from: now, calendar: calendar)
            label = "This weekend"
        case "next week":
            date = SnoozePresets.nextWeek(from: now, calendar: calendar)
            label = "Next week"
        default:
            if let relative = relativeSnoozeDate(phrase, from: now) {
                date = relative.date
                label = relative.label
            } else if let weekday = Self.weekdays[phrase],
                      let parsedDate = calendar.nextDate(
                        after: now,
                        matching: DateComponents(hour: 8, minute: 0, second: 0, weekday: weekday),
                        matchingPolicy: .nextTime,
                        repeatedTimePolicy: .first,
                        direction: .forward
                      ) {
                date = parsedDate
                label = phrase.capitalized
            } else {
                return nil
            }
        }

        return SnoozeOption(
            timestamp: Int64(date.timeIntervalSince1970),
            label: label,
            detail: date.formatted(date: .abbreviated, time: .shortened)
        )
    }

    private func relativeSnoozeDate(_ phrase: String, from now: Date) -> (date: Date, label: String)? {
        let parts = phrase.split(separator: " ")
        guard parts.count == 3,
              parts[0] == "in",
              let value = Int(parts[1]),
              value > 0
        else { return nil }

        let component: Calendar.Component
        let singular: String
        switch parts[2] {
        case "hour", "hours":
            component = .hour
            singular = "hour"
        case "day", "days":
            component = .day
            singular = "day"
        default:
            return nil
        }
        guard let date = calendar.date(byAdding: component, value: value, to: now) else { return nil }
        let unit = value == 1 ? singular : "\(singular)s"
        return (date, "In \(value) \(unit)")
    }

    private static let weekdays: [String: Int] = [
        "sunday": 1,
        "monday": 2,
        "tuesday": 3,
        "wednesday": 4,
        "thursday": 5,
        "friday": 6,
        "saturday": 7,
    ]

    func pendingActionCount(accountID: String) async throws -> Int {
        _ = try explicitAccount(id: accountID)
        return try persistence.activeActionCount(accountID: accountID)
    }

    func metaValue(key: String) async throws -> String? {
        try persistence.metaValue(accountID: "", key: key)
    }

    func setMetaValue(key: String, value: String) async throws {
        try persistence.setMetaValue(accountID: "", key: key, value: value)
    }

    func aiSettings() async throws -> AISettings {
        AISettings(
            classificationEnabled: truthy(try persistence.metaValue(accountID: "", key: "ai_classification_enabled")),
            summariesEnabled: truthy(try persistence.metaValue(accountID: "", key: "ai_summaries_enabled"))
        )
    }

    func mailIntelligenceAvailability() -> MailIntelligenceAvailability {
        mailIntelligenceProvider.availability
    }

    /// Streams cumulative on-device summary snapshots and persists only a
    /// successfully completed final snapshot. Abandoned or failed streams
    /// leave the immutable Gmail message projection untouched.
    func summarizeMessage(
        messageID: String,
        threadID: String,
        accountID: String
    ) -> AsyncThrowingStream<String, Error> {
        let provider = mailIntelligenceProvider
        let persistence = persistence
        return AsyncThrowingStream { continuation in
            let task = Task(priority: .userInitiated) {
                do {
                    guard try persistence.accounts().contains(where: { $0.id == accountID }) else {
                        throw ZenMailExplicitOperationError.accountNotFound
                    }
                    guard let message = try persistence.messageProjection(
                        accountID: accountID,
                        threadID: threadID
                    ).first(where: { $0.id == messageID || $0.gmailMessageID == messageID }) else {
                        throw ZenMailExplicitOperationError.resourceNotFound
                    }
                    if let cached = message.summaryText, !cached.isEmpty {
                        continuation.yield(cached)
                        continuation.finish()
                        return
                    }
                    guard Self.truthyMetaValue(
                        try persistence.metaValue(accountID: "", key: "ai_summaries_enabled")
                    ) else {
                        throw MailIntelligenceError.summariesDisabled
                    }
                    guard provider.availability == .available else {
                        throw MailIntelligenceError.unavailable(provider.availability)
                    }

                    let bodyText = message.bodyText ?? ""
                    let languageInput = MailIntelligenceInput.summary(
                        subject: message.subject,
                        bodyText: bodyText
                    )
                    let languageCode = NLLanguageRecognizer.dominantLanguage(
                        for: "\(languageInput.subject)\n\(languageInput.bodyText)"
                    )?.rawValue
                    var finalSnapshot: String?
                    for try await snapshot in provider.summarize(
                        subject: message.subject,
                        bodyText: bodyText,
                        languageCode: languageCode
                    ) {
                        try Task.checkCancellation()
                        finalSnapshot = snapshot
                        continuation.yield(snapshot)
                    }
                    try Task.checkCancellation()
                    if let finalSnapshot,
                       !finalSnapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        try persistence.persistIntelligenceSummary(
                            finalSnapshot,
                            accountID: accountID,
                            gmailMessageID: message.gmailMessageID ?? message.id
                        )
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func completeTutorial(choices: [String: String]) async throws {
        try persistence.completeTutorial(choices: choices)
    }

    func setAISetting(key: String, value: String) async throws {
        try persistence.setMetaValue(accountID: "", key: key, value: value)
    }

    func identities() async throws -> [SendAsIdentity] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        guard let account = try activeAccount() else {
            return []
        }
        return try await withAccountWork(account) {
            let identities: [SendAsIdentity]
            do {
                identities = try await gmailServiceFactory(account).fetchSendAsIdentities()
            } catch {
                if !(error is CancellationError) {
                    ZenLog.sync.error("identity refresh failed; using cached identities: \(String(describing: type(of: error)), privacy: .public)")
                }
                return try persistence.identities(accountID: activeAccountID)
            }
            try identityCacheWriter(activeAccountID, identities)
            return identities
        }
    }

    func updateSignature(email: String, signatureHTML: String) async throws {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return
        }
        try await updateSignature(
            email: email,
            signatureHTML: signatureHTML,
            accountID: activeAccountID
        )
    }

    func updateSignature(
        email: String,
        signatureHTML: String,
        accountID: Account.ID
    ) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            let identity = try await gmailServiceFactory(account).updateSignature(
                email: email,
                signatureHTML: signatureHTML
            )
            try persistence.upsertIdentity(accountID: accountID, identity: identity)
        }
    }

    func vacationSettings() async throws -> VacationSettings {
        guard let account = try activeAccount() else {
            return VacationSettings()
        }
        return try await gmailServiceFactory(account).fetchVacationSettings()
    }

    func updateVacationSettings(_ settings: VacationSettings) async throws {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return
        }
        try await updateVacationSettings(settings, accountID: activeAccountID)
    }

    func updateVacationSettings(
        _ settings: VacationSettings,
        accountID: Account.ID
    ) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try await gmailServiceFactory(account).updateVacationSettings(settings)
        }
    }

    func acknowledgeNotice(_ event: EngineEvent) async {
        guard let version = event.noticeVersion, let id = event.threadID, let accountID = event.accountID else { return }
        do {
            try persistence.deleteMetaValue(accountID: accountID, key: MailPersistenceController.pendingNoticePrefix + id,
                                            matching: version)
        } catch { ZenLog.sync.error("Notification acknowledgement could not be saved") }
    }

    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {
        syncEventObserverRegistrar(onEvent)
    }

    func debugFetchActiveAccountSmokeData() async throws -> NativeGmailSmokeSnapshot {
        guard let activeAccountID = try persistence.activeAccountID() else {
            throw GmailServiceError.missingAccount
        }
        guard let account = try persistence.accounts().first(where: { $0.id == activeAccountID }) else {
            throw GmailServiceError.missingAccount
        }

        let service = gmailServiceFactory(account)
        let profile = try await service.fetchProfile()
        let labels = try await service.fetchLabels()
        return NativeGmailSmokeSnapshot(
            accountEmail: account.email,
            profileEmail: profile.emailAddress ?? "",
            labelIDs: (labels.labels ?? []).compactMap(\.identifier)
        )
    }

    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        guard let account = try activeAccount() else {
            throw GmailServiceError.missingAccount
        }
        return try await send(email, accountID: account.id)
    }

    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let preparation = try await prepareDraftForSendIfNeeded(email, accountID: accountID)
            do {
                return try await NativeSendService(
                    persistence: persistence,
                    gmailServiceFactory: gmailServiceFactory,
                    attachmentStagingStore: outgoingAttachmentStore,
                    onEvent: emitEvent
                ).send(
                    email,
                    account: account,
                    allowImmediateDraftCleanup: preparation.allowsKnownDraftTransport
                )
            } catch {
                await releaseSendFenceIfDispatchDidNotStart(
                    accountID: accountID,
                    draftID: preparation.draftID
                )
                throw error
            }
        }
    }

    func scheduleSend(
        _ email: OutgoingEmail,
        executeAfter: Date,
        accountID: String,
        requestID: UUID
    ) async throws -> PendingSendReceipt {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let preparation = try await prepareDraftForSendIfNeeded(email, accountID: accountID)
            do {
                let receipt = try await actionQueue.enqueueSend(
                    email,
                    account: account,
                    executeAfter: executeAfter,
                    requestID: requestID
                )
                switch receipt.status {
                case .failedPermanent, .cancelled:
                    throw ZenMailExplicitOperationError.previousActionFailed
                case .pending, .running, .retrying, .completed:
                    break
                }
                return PendingSendReceipt(
                    actionID: receipt.actionID,
                    executeAfter: executeAfter,
                    pending: receipt.status != .completed
                )
            } catch {
                await releaseSendFenceIfDispatchDidNotStart(
                    accountID: accountID,
                    draftID: preparation.draftID
                )
                throw error
            }
        }
    }

    func outbox(accountID: String) async throws -> [OutboxEntry] {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) { try persistence.outbox(accountID: accountID) }
    }

    func recoverUnconfirmedSend(actionID: String, accountID: String) async throws -> OutgoingEmail {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let email = try persistence.releaseUnconfirmedSend(accountID: accountID, actionID: actionID)
            if let id = email.draftID {
                _ = await draftAutosaveCoordinator.releaseSendFence(accountID: accountID, draftID: id)
            }
            return email
        }
    }

    func cancelScheduledSend(actionID: String, accountID: String) async throws -> OutgoingEmail? {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let email = try await actionQueue.cancelPendingSend(
                accountID: account.id,
                actionID: actionID
            )
            if let draftID = email?.draftID {
                _ = await draftAutosaveCoordinator.releaseSendFence(
                    accountID: account.id,
                    draftID: draftID
                )
            }
            return email
        }
    }

    private struct DraftSendPreparation {
        let draftID: String?
        let allowsKnownDraftTransport: Bool
    }

    private func prepareDraftForSendIfNeeded(
        _ email: OutgoingEmail,
        accountID: String
    ) async throws -> DraftSendPreparation {
        guard let draftID = email.draftID, !draftID.isEmpty else {
            return DraftSendPreparation(draftID: nil, allowsKnownDraftTransport: false)
        }
        let existing = try persistence.draftForRecovery(
            accountID: accountID,
            draftID: draftID
        )
        let request = DraftSaveRequest(
            draftID: draftID,
            mode: existing?.mode ?? (email.threadID == nil ? .compose : .reply),
            threadID: email.threadID,
            replyToRFCMessageID: email.replyToRFCMessageID,
            to: email.to,
            cc: email.cc,
            bcc: email.bcc,
            subject: email.subject,
            bodyHTML: email.bodyHTML,
            attachments: email.attachments
        )
        let allowsKnownDraftTransport = await draftAutosaveCoordinator.prepareForSend(
            request,
            accountID: accountID
        )
        do {
            _ = try persistence.stageDraftSnapshot(
                accountID: accountID,
                request: request,
                now: now()
            )
        } catch {
            _ = await draftAutosaveCoordinator.releaseSendFence(
                accountID: accountID,
                draftID: draftID
            )
            throw error
        }
        return DraftSendPreparation(
            draftID: draftID,
            allowsKnownDraftTransport: allowsKnownDraftTransport
        )
    }

    private func releaseSendFenceIfDispatchDidNotStart(
        accountID: String,
        draftID: String?
    ) async {
        guard let draftID else { return }
        let reservationKey = MailPersistenceController.sentDraftReservationMetaKeyPrefix + draftID
        guard (try? persistence.metaValue(accountID: accountID, key: reservationKey)) == nil
        else { return }
        _ = await draftAutosaveCoordinator.releaseSendFence(
            accountID: accountID,
            draftID: draftID
        )
    }

    func stageOutgoingAttachment(
        data: Data,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try outgoingAttachmentStore.stage(
                data,
                filename: filename,
                mimeType: mimeType,
                accountID: accountID,
                draftID: draftID
            )
        }
    }

    func stageForwardedAttachment(
        _ attachment: MessageAttachment,
        filename: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try OutgoingAttachmentPolicy.validateSourceBytes([
                OutgoingAttachment(
                    id: attachment.id,
                    filename: filename,
                    mimeType: attachment.mimeType,
                    byteCount: attachment.sizeBytes
                ),
            ])
            try Task.checkCancellation()
            if let cachedURL = attachmentFileStore.cachedFileURL(
                accountID: accountID,
                messageID: attachment.messageID,
                attachmentID: attachment.id,
                filename: filename,
                expectedByteCount: attachment.sizeBytes
            ) {
                do {
                    return try outgoingAttachmentStore.stage(
                        fileURL: cachedURL,
                        filename: filename,
                        mimeType: attachment.mimeType,
                        accountID: accountID,
                        draftID: draftID,
                        expectedByteCount: attachment.sizeBytes
                    )
                } catch let error as OutgoingAttachmentError where error == .corrupt || error == .unavailable {
                    // The cache may be replaced after cachedFileURL validates
                    // it. Its own failure must not prevent the authoritative
                    // account-scoped Gmail fetch below from recovering.
                }
            }

            // A miss intentionally reuses the stale-ID repair path from the
            // ordinary attachment surface, while the captured account keeps
            // this fetch isolated from concurrent account switches.
            let resolved = try await resolvedAttachmentData(
                messageID: attachment.messageID,
                attachmentID: attachment.id,
                account: account
            )
            try Task.checkCancellation()
            return try outgoingAttachmentStore.stage(
                resolved.data,
                filename: filename,
                mimeType: attachment.mimeType,
                accountID: accountID,
                draftID: draftID
            )
        }
    }

    func discardStagedOutgoingAttachment(
        _ attachment: OutgoingAttachment,
        accountID: String,
        draftID: String
    ) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try outgoingAttachmentStore.remove(attachment, accountID: accountID, draftID: draftID)
        }
    }

    func discardStagedOutgoingDraft(accountID: String, draftID: String) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try removeOutgoingAttachmentDraft(accountID, draftID)
        }
    }

    func reconcilePendingOutgoingDraftCleanup(accountID: String) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try reconcilePendingOutgoingDraftCleanup(account: account)
        }
    }

    private func reconcilePendingOutgoingDraftCleanup(account: Account) throws {
        var firstError: Error?
        for obligation in try persistence.metaValues(
            accountID: account.id,
            keyPrefix: MailPersistenceController.outgoingAttachmentDraftCleanupMetaKeyPrefix
        ) {
            guard let marker = try? JSONDecoder().decode(
                OutgoingAttachmentDraftCleanupMarker.self,
                from: Data(obligation.value.utf8)
            ), marker.status == "pendingDeleteCleanup"
            else {
                ZenLog.send.error("invalid outgoing draft cleanup marker retained")
                continue
            }
            do {
                try removeOutgoingAttachmentDraft(account.id, marker.draftID)
                try persistence.deleteMetaValue(accountID: account.id, key: obligation.key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    func stageOutgoingAttachment(
        fileURL: URL,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) async throws -> OutgoingAttachment {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try outgoingAttachmentStore.stage(
                fileURL: fileURL,
                filename: filename,
                mimeType: mimeType,
                accountID: accountID,
                draftID: draftID
            )
        }
    }

    func beginDraftAutosave(
        accountID: String,
        draftID: String,
        slot: DraftEditorSlot,
        takeover: Bool = false
    ) async -> DraftAutosaveBeginResult {
        guard !draftID.isEmpty,
              (try? explicitAccount(id: accountID)) != nil else { return .unavailable }
        return await draftAutosaveCoordinator.begin(
            accountID: accountID,
            draftID: draftID,
            slot: slot,
            takeover: takeover
        )
    }

    func stageDraftAutosave(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        await draftAutosaveCoordinator.stage(snapshot, in: session)
    }

    func observeDraftAutosaveStatus(
        for session: DraftAutosaveSession
    ) async -> AsyncStream<DraftAutosaveStatus> {
        await draftAutosaveCoordinator.observeStatus(for: session)
    }

    func flushDraftAutosave(
        _ session: DraftAutosaveSession
    ) async -> DraftAutosaveLocalFlushResult {
        await draftAutosaveCoordinator.flushLocal(session)
    }

    func fenceDraftAutosaves(accountID: String) async {
        await draftAutosaveCoordinator.fenceAccount(accountID)
    }

    func requestDraftLifecycleFlush() async {
        _ = await draftAutosaveCoordinator.requestLifecycleLocalFlush()
    }

    func updateMailConnectivity(online: Bool?, sleeping: Bool?) async {
        await syncScheduler.connectivity(online: online, sleeping: sleeping)
    }

    func requestReconnectSync() async {
        do { try await syncScheduler.triggerNow() }
        catch is CancellationError { }
        catch { ZenLog.sync.error("Reconnect sync failed") }
    }

    func requestDraftWakeRecovery() async {
        await requestReconnectSync()
        guard let accounts = try? persistence.accounts() else { return }
        for account in accounts {
            _ = await scheduleDraftRecoveryHeartbeat(accountID: account.id)
        }
    }

    func prepareDraftAutosaveForSend(
        _ snapshot: DraftAutosaveSnapshot,
        in session: DraftAutosaveSession
    ) async -> Bool {
        await draftAutosaveCoordinator.prepareForSend(snapshot, in: session)
    }

    func retireDraftAutosave(
        _ session: DraftAutosaveSession,
        reason: DraftAutosaveRetirementReason
    ) async -> Bool {
        let fenceReason: DraftAutosaveFenceReason = reason == .send ? .send : .delete
        return await draftAutosaveCoordinator.fence(session, reason: fenceReason)
    }

    func saveDraft(_ draft: DraftSaveRequest) async throws -> DraftRecord {
        guard let account = try activeAccount() else {
            throw GmailServiceError.missingAccount
        }
        let key = DraftAutosaveKey(accountID: account.id, draftID: draft.draftID)
        return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
            try await self.withAccountWork(account) {
                try await self.saveDraft(draft, account: account)
            }
        }
    }

    private func saveDraft(_ draft: DraftSaveRequest, account: Account) async throws -> DraftRecord {
        if let existing = try persistence.draft(accountID: account.id, draftID: draft.draftID),
            existing.syncState == .creating || existing.syncState == .createUncertain
        {
            return try persistence.stageDraftSnapshot(
                accountID: account.id,
                request: draft,
                now: now()
            )
        }
        let local = try persistence.upsertDraft(
            accountID: account.id,
            request: draft,
            syncState: .dirty
        )
        guard local.syncState != .deletePending else {
            return local
        }
        do {
            return try await syncDraft(id: local.draftID, account: account)
        } catch {
            if !(error is CancellationError) {
                ZenLog.sync.error("draft sync failed; keeping local draft: \(String(describing: type(of: error)), privacy: .public)")
            }
            return try persistence.draft(accountID: account.id, draftID: local.draftID) ?? local
        }
    }

    func draft(id: String) async throws -> DraftRecord? {
        guard let account = try activeAccount() else {
            return nil
        }
        return try persistence.draft(accountID: account.id, draftID: id)
    }

    func draft(id: String, accountID: String) async throws -> DraftRecord? {
        _ = try explicitAccount(id: accountID)
        return try persistence.draft(accountID: accountID, draftID: id)
    }

    func draft(threadID: String, accountID: String) async throws -> DraftRecord? {
        let account = try explicitAccount(id: accountID)
        if let local = try persistence.draft(accountID: accountID, threadID: threadID) {
            return local
        }
        guard try persistence.threadProjection(
            accountID: accountID,
            threadID: threadID
        )?.isDraft == true else {
            return nil
        }
        return try await withAccountWork(account) {
            try await importGmailDraft(threadID: threadID, account: account)
        }
    }

    /// Turns a Gmail-created draft into the durable editor model ZenMail uses
    /// for autosave. Gmail's thread sync only yields a message projection; the
    /// separate Draft resource id is required to update that same remote draft
    /// instead of accidentally creating a duplicate on the first keystroke.
    private func importGmailDraft(threadID: String, account: Account) async throws -> DraftRecord? {
        let service = try draftService(for: account)
        guard let envelope = try await remoteDraft(
            threadID: threadID,
            service: service
        ), let rawMessage = envelope.message,
           rawMessage.threadId == threadID,
           rawMessage.labelsForSync.contains("DRAFT") else {
            return nil
        }

        let resolved = try await service.resolveBody(rawMessage)
        let parsed = try GmailMessageParser().parse(resolved)
        guard parsed.bodyAvailable else { throw GmailMessageParserError.missingPayload }
        let localDraftID = "gmail:\(envelope.id)"
        var stagedAttachments: [OutgoingAttachment] = []
        do {
            for (index, attachment) in parsed.attachments.enumerated() {
                let filename = attachment.filename.isEmpty
                    ? "attachment-\(index + 1)"
                    : attachment.filename
                stagedAttachments.append(try await stageForwardedAttachment(
                    MessageAttachment(
                        id: attachment.attachmentId,
                        messageID: rawMessage.id,
                        filename: filename,
                        mimeType: attachment.mimeType,
                        sizeBytes: Int64(attachment.size),
                        contentID: attachment.contentID,
                        inline: attachment.isInline
                    ),
                    filename: filename,
                    accountID: account.id,
                    draftID: localDraftID
                ))
            }
            try OutgoingAttachmentPolicy.validateSourceBytes(stagedAttachments)

            let request = DraftSaveRequest(
                draftID: localDraftID,
                mode: parsed.inReplyTo == nil ? .compose : .reply,
                threadID: threadID,
                replyToRFCMessageID: parsed.inReplyTo,
                to: parsed.to.map(\.email),
                cc: parsed.cc.map(\.email),
                bcc: parsed.bcc.map(\.email),
                subject: parsed.subject,
                bodyHTML: MailHTMLSanitizer.sanitize(parsed.html),
                attachments: stagedAttachments
            )
            _ = try persistence.upsertDraft(
                accountID: account.id,
                request: request,
                syncState: .dirty
            )
            try envelope.rememberVersion(account.id, persistence)
            return try persistence.markDraftSynced(
                accountID: account.id,
                draftID: localDraftID,
                gmailDraftID: envelope.id,
                threadID: threadID
            )
        } catch {
            try? removeOutgoingAttachmentDraft(account.id, localDraftID)
            throw error
        }
    }

    /// Draft-list responses carry both the Draft id and nested Message thread
    /// id, so a bounded page walk can resolve Gmail drafts that have no RFC
    /// Message-ID header (the common case for drafts created in Gmail itself).
    private func remoteDraft(
        threadID: String,
        service: any NativeGmailDraftService
    ) async throws -> GmailDraftEnvelope? {
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        var candidateCount = 0
        repeat {
            let page = try await service.listRawDraftPage(pageToken: pageToken)
            candidateCount += page.drafts.count
            guard candidateCount <= Self.draftCreateReconciliationMatchLimit else {
                throw DraftCreateReconciliationError.incomplete
            }
            if let summary = page.drafts.first(where: { $0.message?.threadId == threadID }) {
                let fetched = try await service.fetchRawDraft(id: summary.id)
                guard fetched.id == summary.id else {
                    throw DraftCreateReconciliationError.incomplete
                }
                return fetched
            }
            if let nextPageToken = page.nextPageToken {
                guard !nextPageToken.isEmpty,
                      seenPageTokens.insert(nextPageToken).inserted else {
                    throw DraftCreateReconciliationError.incomplete
                }
                pageToken = nextPageToken
            } else {
                pageToken = nil
            }
        } while pageToken != nil
        return nil
    }

    func createDraft(
        _ draft: DraftSaveRequest,
        accountID: String,
        requestID: UUID
    ) async throws -> DraftRecord {
        let account = try explicitAccount(id: accountID)
        let key = DraftAutosaveKey(accountID: accountID, draftID: draft.draftID)
        return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
            try await self.withAccountWork(account) {
                try await self.createDraft(draft, account: account, requestID: requestID)
            }
        }
    }

    private func createDraft(
        _ draft: DraftSaveRequest,
        account: Account,
        requestID: UUID
    ) async throws -> DraftRecord {
        let accountID = account.id
        let coordinated = persistence.hasInProgressMailOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: "createDraft"
        )
        let existing = try persistence.draft(accountID: accountID, draftID: draft.draftID)
        if coordinated,
           let existing,
           existing.gmailDraftID != nil,
           existing.syncState == .synced || existing.syncState == .dirty {
            // Recovery may resume after the remote identifier was associated
            // but before the operation receipt was finalized. The durable row
            // is already authoritative; never dispatch another create.
            return existing
        }
        // Resolve the capability before reserving. A missing draft transport is
        // a proven pre-dispatch failure and must not manufacture uncertainty.
        _ = try draftService(for: account)

        let currentTime = now()
        let prepared: DraftRemoteCreateReservation?
        if let existing,
           existing.syncState == .creating || existing.syncState == .createUncertain {
            if !coordinated, Self.draftSaveRequest(from: existing) != draft {
                _ = try persistence.stageDraftSnapshot(
                    accountID: accountID,
                    request: draft,
                    now: currentTime
                )
            }
            prepared = nil
        } else {
            prepared = try persistence.prepareDraftCreateReservation(
                accountID: accountID,
                request: draft,
                requestID: requestID,
                now: currentTime
            )
        }

        do {
            return try await Self.synchronizeDraftRemote(
                key: DraftAutosaveKey(accountID: accountID, draftID: draft.draftID),
                account: account,
                persistence: persistence,
                gmailServiceFactory: gmailServiceFactory,
                outgoingAttachmentStore: outgoingAttachmentStore,
                requestID: requestID,
                now: currentTime,
                clock: now,
                preparedCreate: prepared,
                deferCreateCompletion: coordinated
            )
        } catch {
            let persisted = try? persistence.draft(
                accountID: accountID,
                draftID: draft.draftID
            )
            if persisted?.syncState == .creating || persisted?.syncState == .createUncertain {
                if coordinated {
                    throw NativeDraftCreateError.uncertain
                }
                throw ZenMailExplicitOperationError.reconciliationRequired
            }
            throw error
        }
    }

    func updateDraft(
        _ draft: DraftSaveRequest,
        accountID: String,
        requestID: UUID
    ) async throws -> DraftRecord {
        let account = try explicitAccount(id: accountID)
        let key = DraftAutosaveKey(accountID: accountID, draftID: draft.draftID)
        return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
            try await self.withAccountWork(account) {
                try await self.updateDraft(draft, account: account)
            }
        }
    }

    private func updateDraft(
        _ draft: DraftSaveRequest,
        account: Account
    ) async throws -> DraftRecord {
        let accountID = account.id
        let local = try persistence.prepareDraftUpdate(accountID: accountID, request: draft)
        guard let gmailDraftID = local.gmailDraftID else {
            return local
        }
        do {
            let built = try buildDraftMIME(local, account: account)
            let envelope = try await draftService(for: account).replaceDraft(
                gmailDraftID, raw: built.rawBase64URL, threadID: local.threadID,
                accountID: account.id, store: persistence
            )
            return try persistence.markDraftSynced(
                accountID: accountID,
                draftID: local.draftID,
                gmailDraftID: envelope.id,
                threadID: envelope.message?.threadId
            )
        } catch is GmailServiceError {
            return local
        } catch is CancellationError {
            return local
        }
    }

    func deleteDraft(id: String) async throws {
        guard let account = try activeAccount() else {
            return
        }
        let key = DraftAutosaveKey(accountID: account.id, draftID: id)
        _ = await draftAutosaveCoordinator.fenceActiveDraft(key, reason: .delete)
        try persistence.tombstoneDraft(accountID: account.id, draftID: id)
        do {
            try await draftAutosaveCoordinator.performDirectOperation(for: key) {
                try await self.withAccountWork(account) {
                    guard let draft = try self.persistence.draftForRecovery(
                        accountID: account.id,
                        draftID: id
                    ) else { return }
                    try await Self.recoverTerminalDraft(
                        draft,
                        account: account,
                        service: try self.draftService(for: account),
                        persistence: self.persistence,
                        outgoingAttachmentStore: self.outgoingAttachmentStore,
                        now: self.now()
                    )
                }
            }
        } catch {
            // The local terminal boundary is the user-visible success. The
            // durable row remains available for bounded heartbeat cleanup.
        }
    }

    func deleteDraft(
        id: String,
        accountID: String,
        requestID: UUID
    ) async throws -> NativeDraftDeletionResult {
        let account = try explicitAccount(id: accountID)
        let key = DraftAutosaveKey(accountID: accountID, draftID: id)
        _ = await draftAutosaveCoordinator.fenceActiveDraft(key, reason: .delete)
        let coordinated = persistence.hasInProgressMailOperation(
            accountID: accountID,
            requestID: requestID,
            operationID: "deleteDraft"
        )
        let preparation = try persistence.prepareDraftDelete(
            accountID: accountID,
            draftID: id,
            requestID: requestID
        )
        do {
            return try await draftAutosaveCoordinator.performDirectOperation(for: key) {
                try await self.withAccountWork(account) {
                    guard let draft = try self.persistence.draftForRecovery(
                        accountID: accountID,
                        draftID: id
                    ) else {
                        throw ZenMailExplicitOperationError.resourceNotFound
                    }
                    let disposition = try await Self.cleanTerminalDraftsRemotely(
                        draft,
                        account: account,
                        service: try self.draftService(for: account),
                        persistence: self.persistence,
                        now: self.now()
                    )
                    if !coordinated {
                        try self.persistence.completeDraftTerminalRecovery(
                            accountID: accountID,
                            draftID: id,
                            deleteDisposition: disposition
                        )
                        try? self.outgoingAttachmentStore.removeDraft(
                            accountID: accountID,
                            draftID: id
                        )
                    }
                    if preparation == .localTombstoned {
                        return .localTombstoned
                    }
                    return disposition == .remoteDeleted ? .remoteDeleted : .remoteAlreadyAbsent
                }
            }
        } catch is CancellationError {
            throw NativeDraftDeletionError.cancelled
        } catch {
            throw NativeDraftDeletionError.transient
        }
    }

    private func runMailboxAction(
        kind: NativeActionKind,
        threadID: String,
        accountID: String,
        requestID: UUID,
        until: Int64?,
        labelID: String? = nil
    ) async throws -> NativeMailboxActionResult {
        try await mailboxMutationSequencer.run(accountID: accountID, threadID: threadID) {
            try await self.performMailboxAction(
                kind: kind,
                threadID: threadID,
                accountID: accountID,
                requestID: requestID,
                until: until,
                labelID: labelID
            )
        }
    }

    private func performMailboxAction(
        kind: NativeActionKind,
        threadID: String,
        accountID: String,
        requestID: UUID,
        until: Int64?,
        labelID: String? = nil
    ) async throws -> NativeMailboxActionResult {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            guard try persistence.threadProjection(accountID: accountID, threadID: threadID) != nil else {
                throw ZenMailExplicitOperationError.resourceNotFound
            }
            let messageIDs = try persistence.messageIDsForThread(
                accountID: accountID,
                threadID: threadID,
                limit: 1_001
            )
            guard !messageIDs.isEmpty else { throw ZenMailExplicitOperationError.threadHasNoMessages }
            guard messageIDs.count <= 1_000 else { throw ZenMailExplicitOperationError.tooManyThreadMessages }
            if kind == .applyLabel || kind == .removeLabel, labelID == nil {
                throw ZenMailExplicitOperationError.unsupported
            }
            let dedupeKey = [kind.rawValue, threadID, labelID].compactMap { $0 }.joined(separator: ":")
            let payload = NativeUserActionPayload(
                threadID: threadID,
                messageIDs: messageIDs,
                until: until,
                labelID: labelID
            )
            // The visible change and its durable intent commit together; a sync write can never
            // land between them and briefly undo the press.
            guard try persistence.stageMailboxIntent(
                accountID: accountID,
                kind: kind,
                dedupeKey: dedupeKey,
                payload: payload,
                operationRequestID: requestID
            )?.didChangeThread == true else {
                return try mailboxResult(
                    for: persistence.latestActionStatus(accountID: accountID, kind: kind, targetID: threadID)
                )
            }
            let receipt = try await actionQueue.enqueueAndRun(
                kind: kind,
                targetID: threadID,
                dedupeKey: dedupeKey,
                payload: payload,
                account: account,
                requestID: requestID
            )
            return try mailboxResult(for: receipt.status)
        }
    }

    private func mailboxResult(for status: ActionStatus?) throws -> NativeMailboxActionResult {
        switch status {
        case .pending, .running, .retrying:
            return .accepted
        case .completed:
            return .completed
        case .failedPermanent, .cancelled:
            throw ZenMailExplicitOperationError.previousActionFailed
        case nil:
            return .alreadyInDesiredState
        }
    }

    private func explicitAccount(id: String) throws -> Account {
        guard let account = try persistence.accounts().first(where: { $0.id == id }) else {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        return account
    }

    private func remoteScope(for mailbox: Mailbox) -> NativeRemoteThreadScope? {
        switch mailbox {
        case .allMail:
            .allMail
        case .inbox:
            .label("INBOX", includeSpamTrash: false)
        case .sent:
            .label("SENT", includeSpamTrash: false)
        case .starred:
            .label("STARRED", includeSpamTrash: false)
        case .drafts:
            .label("DRAFT", includeSpamTrash: false)
        case .spam:
            .label("SPAM", includeSpamTrash: true)
        case .trash:
            .label("TRASH", includeSpamTrash: true)
        case .snoozed:
            nil
        }
    }

    /// Extends a local keyset page when the user reaches its older edge.
    /// All Mail advances its remote frontier across duplicate or excluded
    /// system-mailbox rows so they cannot mask missing archived mail. At most
    /// two Gmail pages are consumed before subsequent history waits for the
    /// next scroll.
    private func demandPage(
        localPage: MailThreadPage,
        direction: MailThreadPageDirection,
        limit: Int,
        account: Account,
        scope: NativeRemoteThreadScope,
        reload: () throws -> MailThreadPage
    ) async throws -> MailThreadPage {
        var page = localPage
        var remoteHasMore = try await syncEngine.remoteThreadPageHasMore(
            accountID: account.id,
            scope: scope
        )

        switch direction {
        case .newer:
            return page
        case .newest where !page.threads.isEmpty:
            return MailThreadPage(
                threads: page.threads,
                hasMore: page.hasMore || remoteHasMore
            )
        case .newest, .older:
            break
        }

        let advancesAllMailFrontier: Bool
        if case .older = direction {
            advancesAllMailFrontier = scope == .allMail
        } else {
            advancesAllMailFrontier = false
        }

        var attempts = 0
        while (page.threads.count < limit || advancesAllMailFrontier),
              remoteHasMore,
              attempts < 2 {
            let beforeCount = page.threads.count
            let result = try await withAccountWork(account) {
                try await syncEngine.loadRemoteThreadPage(
                    account: account, scope: scope, pageSize: min(max(limit, 1), 50)
                )
            }
            remoteHasMore = result.hasMore
            page = try reload()
            attempts += 1
            if result.insertedCount > 0 || page.threads.count > beforeCount { break }
        }

        return MailThreadPage(
            threads: page.threads,
            hasMore: page.hasMore || remoteHasMore
        )
    }

    private func withAccountWork<Value: Sendable>(
        _ account: Account,
        operation: () async throws -> Value
    ) async throws -> Value {
        let lease: AccountLifecycleBarrier.Lease
        do {
            lease = try await accountLifecycle.acquire(accountID: account.id)
        } catch {
            throw ZenMailExplicitOperationError.accountNotFound
        }
        do {
            let value = try await operation()
            await accountLifecycle.release(lease)
            return value
        } catch {
            await accountLifecycle.release(lease)
            throw error
        }
    }

    private func activeAccount() throws -> Account? {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return nil
        }
        return try persistence.accounts().first(where: { $0.id == activeAccountID })
    }

    private func truthy(_ value: String?) -> Bool {
        Self.truthyMetaValue(value)
    }

    private static func truthyMetaValue(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["1", "true", "yes", "on"].contains(value.lowercased())
    }

    private func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func registerCredentialAlias(accountID: Account.ID, email: String) throws {
        let normalized = normalizedEmail(email)
        guard try !persistence.accounts().contains(where: {
            $0.id != accountID && normalizedEmail($0.email) == normalized
        }) else {
            throw CredentialAliasRegistrationError.emailOwnedByAnotherAccount
        }
        var aliases = try credentialAliases(accountID: accountID)
        aliases.append(normalized)
        let data = try JSONEncoder().encode(Array(Set(aliases)).sorted())
        try persistence.setMetaValue(
            accountID: accountID,
            key: Self.credentialAliasesMetaKey,
            value: String(decoding: data, as: UTF8.self)
        )
    }

    private func credentialAliases(accountID: Account.ID) throws -> [String] {
        guard let value = try persistence.metaValue(
            accountID: accountID,
            key: Self.credentialAliasesMetaKey
        ) else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(value.utf8))
    }

    private func clearCredentialAliases(accountID: Account.ID) throws {
        try persistence.setMetaValue(
            accountID: accountID,
            key: Self.credentialAliasesMetaKey,
            value: "[]"
        )
    }

    private func draftService(for account: Account) throws -> any NativeGmailDraftService {
        let service = gmailServiceFactory(account)
        guard let draftService = service as? any NativeGmailDraftService else {
            throw NativeZenMailEngineError.customGmailServiceFactoryRequiresExplicitDraftService
        }
        return draftService
    }

    private static func synchronizeDraftRemote(
        key: DraftAutosaveKey,
        account: Account,
        persistence: MailPersistenceController,
        gmailServiceFactory: @Sendable (Account) -> any NativeGmailAccountService,
        draftService preparedDraftService: (any NativeGmailDraftService)? = nil,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        requestID: UUID,
        now: Date,
        clock: @escaping @Sendable () -> Date,
        preparedCreate: DraftRemoteCreateReservation? = nil,
        deferCreateCompletion: Bool = false
    ) async throws -> DraftRecord {
        guard key.accountID == account.id,
              var draft = try persistence.draft(
                  accountID: key.accountID,
                  draftID: key.draftID
              ) else {
            throw ZenMailExplicitOperationError.resourceNotFound
        }
        let draftService: any NativeGmailDraftService
        if let preparedDraftService {
            draftService = preparedDraftService
        } else {
            let service = gmailServiceFactory(account)
            guard let resolved = service as? any NativeGmailDraftService else {
                throw NativeZenMailEngineError.customGmailServiceFactoryRequiresExplicitDraftService
            }
            draftService = resolved
        }

        if draft.syncState == .creating, preparedCreate == nil {
            draft = try persistence.markInterruptedDraftCreateUncertain(
                accountID: key.accountID,
                draftID: key.draftID,
                now: now
            )
        }
        if draft.syncState == .createUncertain {
            switch try await reconcileUncertainDraftCreate(
                draft,
                account: account,
                service: draftService,
                persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore,
                clock: clock
            ) {
            case .recovered(let recovered):
                return recovered
            case .createEligible:
                guard let eligible = try persistence.draft(
                    accountID: key.accountID,
                    draftID: key.draftID
                ) else {
                    throw ZenMailExplicitOperationError.resourceNotFound
                }
                draft = eligible
            }
        }

        if let gmailDraftID = draft.gmailDraftID {
            let sentSnapshot = draftSaveRequest(from: draft)
            let built = try buildDraftMIME(
                draft,
                account: account,
                persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore
            )
            let envelope = try await draftService.replaceDraft(
                gmailDraftID, raw: built.rawBase64URL, threadID: draft.threadID,
                accountID: account.id, store: persistence
            )
            guard !envelope.id.isEmpty else { throw DraftCreateDispatchError.invalidResponse }
            return try completedDraftRecord(persistence.completeDraftRemoteSave(
                accountID: key.accountID,
                sentSnapshot: sentSnapshot,
                gmailDraftID: envelope.id,
                threadID: envelope.message?.threadId,
                now: now
            ))
        }

        let reservation: DraftRemoteCreateReservation
        if let preparedCreate {
            guard preparedCreate.draft.draftID == key.draftID,
                  preparedCreate.draft.syncState == .creating else {
                throw ZenMailExplicitOperationError.reconciliationRequired
            }
            reservation = preparedCreate
        } else {
            reservation = try persistence.reserveDraftRemoteCreate(
                accountID: key.accountID,
                draftID: key.draftID,
                requestID: requestID,
                now: now
            )
        }
        let sentSnapshot = draftSaveRequest(from: reservation.draft)
        let built: BuiltOutgoingMessage
        do {
            built = try buildDraftMIME(
                reservation.draft,
                account: account,
                persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore
            )
        } catch {
            _ = try persistence.rollbackDraftCreate(
                accountID: key.accountID,
                draftID: key.draftID,
                requestID: requestID,
                now: now
            )
            throw error
        }

        let envelope: GmailDraftEnvelope
        do {
            envelope = try await draftService.createDraft(
                raw: built.rawBase64URL,
                threadID: reservation.draft.threadID
            )
            guard !envelope.id.isEmpty else { throw DraftCreateDispatchError.invalidResponse }
        } catch {
            if isDefiniteCreateRejection(error) {
                _ = try persistence.rollbackDraftCreate(
                    accountID: key.accountID,
                    draftID: key.draftID,
                    requestID: requestID,
                    now: now
                )
            } else if !deferCreateCompletion {
                _ = try persistence.markDraftCreateUncertain(
                    accountID: key.accountID,
                    draftID: key.draftID,
                    requestID: requestID,
                    now: now
                )
            }
            throw error
        }

        try envelope.rememberVersion(account.id, persistence)
        if reservation.requiresDuplicateCleanup {
            let obligated = try persistence.recordDraftCreateCleanupObligation(
                accountID: key.accountID,
                draftID: key.draftID,
                requestID: requestID,
                gmailDraftID: envelope.id,
                threadID: envelope.message?.threadId,
                now: clock()
            )
            switch try await reconcileUncertainDraftCreate(
                obligated,
                account: account,
                service: draftService,
                persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore,
                clock: clock
            ) {
            case .recovered(let recovered):
                return recovered
            case .createEligible:
                throw DraftCreateReconciliationError.incomplete
            }
        }

        let completed: DraftRecord
        if deferCreateCompletion {
            completed = DraftRecord(
                draftID: reservation.draft.draftID,
                mode: reservation.draft.mode,
                threadID: envelope.message?.threadId ?? reservation.draft.threadID,
                replyToRFCMessageID: reservation.draft.replyToRFCMessageID,
                gmailDraftID: envelope.id,
                to: reservation.draft.to,
                cc: reservation.draft.cc,
                bcc: reservation.draft.bcc,
                subject: reservation.draft.subject,
                bodyHTML: reservation.draft.bodyHTML,
                syncState: .synced,
                updatedAt: clock(),
                createdAt: reservation.draft.createdAt,
                attachments: reservation.draft.attachments
            )
        } else {
            completed = try completedDraftRecord(persistence.completeDraftRemoteSave(
                accountID: key.accountID,
                sentSnapshot: sentSnapshot,
                gmailDraftID: envelope.id,
                threadID: envelope.message?.threadId,
                now: clock()
            ))
        }
        return completed
    }

    private static func reconcileUncertainDraftCreate(
        _ draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        clock: @escaping @Sendable () -> Date
    ) async throws -> DraftCreateReconciliationResult {
        if let knownDraftID = draft.gmailDraftID, !knownDraftID.isEmpty {
            return .recovered(try await reconcilePostCreateCleanup(
                knownDraftID: knownDraftID,
                draft: draft,
                account: account,
                service: service,
                persistence: persistence,
                outgoingAttachmentStore: outgoingAttachmentStore,
                clock: clock
            ))
        }
        let messageID = DraftLifecycleMessageID.make(
            accountID: account.id,
            draftID: draft.draftID,
            createdAt: draft.createdAt
        )
        let exactMatches = try await exactDraftMatches(
            rfcMessageID: messageID,
            service: service
        )
        let lookupCompletedAt = clock()
        guard let retained = exactMatches.first else {
            switch try persistence.recordDraftCreateNoMatch(
                accountID: account.id,
                draftID: draft.draftID,
                now: lookupCompletedAt,
                graceInterval: draftCreateReconciliationGrace
            ) {
            case .waiting:
                throw DraftCreateReconciliationError.waitingForGrace
            case .createEligible:
                return .createEligible
            }
        }

        // The RFC ID survives edits. After losing a create response, adopt
        // a single identical copy without issuing a destructive PUT.
        guard exactMatches.count == 1, let raw = retained.message,
              let newest = try persistence.draft(accountID: account.id, draftID: draft.draftID),
              newest.attachments.isEmpty else {
            throw ZenMailExplicitOperationError.reconciliationRequired
        }
        let parsed = try GmailMessageParser().parse(try await service.resolveBody(raw))
        guard parsed.bodyAvailable, parsed.attachments.isEmpty,
              parsed.to.map(\.email) == newest.to, parsed.cc.map(\.email) == newest.cc,
              parsed.bcc.map(\.email) == newest.bcc, parsed.subject == newest.subject,
              parsed.html == newest.bodyHTML, parsed.inReplyTo == newest.replyToRFCMessageID
        else { throw ZenMailExplicitOperationError.reconciliationRequired }
        try retained.rememberVersion(account.id, persistence)
        let completed = try completedDraftRecord(persistence.completeDraftRemoteSave(
            accountID: account.id,
            sentSnapshot: draftSaveRequest(from: newest),
            gmailDraftID: retained.id,
            threadID: raw.threadId,
            now: clock()
        ))
        return .recovered(completed)
    }

    private static func reconcilePostCreateCleanup(
        knownDraftID: String,
        draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        clock: @escaping @Sendable () -> Date
    ) async throws -> DraftRecord {
        let messageID = DraftLifecycleMessageID.make(
            accountID: account.id,
            draftID: draft.draftID,
            createdAt: draft.createdAt
        )
        let exactMatches = try await exactDraftMatches(
            rfcMessageID: messageID,
            service: service
        )
        for duplicate in exactMatches where duplicate.id != knownDraftID {
            guard try await service.ownsDraft(duplicate.id, accountID: account.id, store: persistence) else { continue }
            try await service.deleteDraft(id: duplicate.id)
            try persistence.deleteMetaValue(accountID: account.id, key: "draft_version:" + duplicate.id)
        }
        guard let newest = try persistence.draft(
            accountID: account.id,
            draftID: draft.draftID
        ) else {
            throw ZenMailExplicitOperationError.resourceNotFound
        }
        let sentSnapshot = draftSaveRequest(from: newest)
        let built = try buildDraftMIME(
            newest,
            account: account,
            persistence: persistence,
            outgoingAttachmentStore: outgoingAttachmentStore,
        )
        let envelope = try await service.replaceDraft(
            knownDraftID, raw: built.rawBase64URL, threadID: newest.threadID,
            accountID: account.id, store: persistence
        )
        guard envelope.id == knownDraftID, !envelope.id.isEmpty else {
            throw DraftCreateDispatchError.invalidResponse
        }
        return try completedDraftRecord(persistence.completeDraftRemoteSave(
            accountID: account.id,
            sentSnapshot: sentSnapshot,
            gmailDraftID: knownDraftID,
            threadID: envelope.message?.threadId,
            now: clock()
        ))
    }

    private static func exactDraftMatches(
        rfcMessageID: String,
        service: any NativeGmailDraftService
    ) async throws -> [GmailDraftEnvelope] {
        var candidateIDs: [String] = []
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        repeat {
            let page = try await service.listRawDraftPage(
                rfcMessageID: rfcMessageID,
                pageToken: pageToken
            )
            guard candidateIDs.count + page.drafts.count
                    < draftCreateReconciliationMatchLimit else {
                throw DraftCreateReconciliationError.incomplete
            }
            for candidate in page.drafts {
                guard !candidate.id.isEmpty else {
                    throw DraftCreateReconciliationError.incomplete
                }
                candidateIDs.append(candidate.id)
            }
            if let nextPageToken = page.nextPageToken {
                guard !nextPageToken.isEmpty,
                      seenPageTokens.insert(nextPageToken).inserted else {
                    throw DraftCreateReconciliationError.incomplete
                }
                pageToken = nextPageToken
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        var exact: [GmailDraftEnvelope] = []
        for candidateID in Set(candidateIDs).sorted() {
            let fetched = try await service.fetchRawDraft(id: candidateID)
            guard fetched.id == candidateID, !fetched.id.isEmpty else {
                throw DraftCreateReconciliationError.incomplete
            }
            let fetchedMessageID = fetched.message?.payload?.headers?.first(where: {
                $0.name.caseInsensitiveCompare("Message-ID") == .orderedSame
            })?.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if fetchedMessageID == rfcMessageID {
                exact.append(fetched)
            }
        }
        return exact.sorted { $0.id < $1.id }
    }

    static func recoverTerminalDraft(
        _ draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore,
        now: Date = Date()
    ) async throws {
        let disposition = try await cleanTerminalDraftsRemotely(
            draft,
            account: account,
            service: service,
            persistence: persistence,
            now: now
        )
        try persistence.completeDraftTerminalRecovery(
            accountID: account.id,
            draftID: draft.draftID,
            deleteDisposition: disposition
        )
        try? outgoingAttachmentStore.removeDraft(
            accountID: account.id,
            draftID: draft.draftID
        )
    }

    static func cleanTerminalDraftsRemotely(
        _ draft: DraftRecord,
        account: Account,
        service: any NativeGmailDraftService,
        persistence: MailPersistenceController,
        now: Date = Date()
    ) async throws -> MailOperationDeleteDraftDisposition {
        let messageID = DraftLifecycleMessageID.make(
            accountID: account.id,
            draftID: draft.draftID,
            createdAt: draft.createdAt
        )
        // Complete the lookup before deleting anything. A page failure or the
        // safety cap therefore leaves the full terminal obligation durable.
        let matches: [GmailDraftEnvelope]
        do {
            matches = try await exactDraftMatches(
                rfcMessageID: messageID,
                service: service
            )
        } catch is AttachmentUnavailable {
            // Compatibility for narrow injected draft services. Production
            // Gmail services always execute the complete Message-ID lookup.
            matches = []
        }
        if matches.isEmpty,
           draft.gmailDraftID == nil,
           draft.terminalCreateMayBeUnresolved {
            guard try persistence.recordTerminalDraftNoMatch(
                accountID: account.id,
                draftID: draft.draftID,
                now: now,
                graceInterval: draftCreateReconciliationGrace
            ) == .cleanupEligible else {
                throw DraftCreateReconciliationError.waitingForGrace
            }
        }
        var draftIDs = Set(matches.map(\.id))
        if let gmailDraftID = draft.gmailDraftID, !gmailDraftID.isEmpty {
            draftIDs.insert(gmailDraftID)
        }
        var deletedAtLeastOne = false
        for draftID in draftIDs.sorted() {
            // Unknown or replaced revisions belong to the other editor.
            guard try await service.ownsDraft(draftID, accountID: account.id, store: persistence) else { continue }
            do {
                try await service.deleteDraft(id: draftID)
                try persistence.deleteMetaValue(accountID: account.id, key: "draft_version:" + draftID)
                deletedAtLeastOne = true
            } catch let GmailServiceError.requestFailed(failure)
                where failure.statusCode == 404 {
                continue
            }
        }
        return deletedAtLeastOne ? .remoteDeleted : .remoteAlreadyAbsent
    }

    private static func completedDraftRecord(
        _ result: DraftRemoteCompletionResult
    ) throws -> DraftRecord {
        switch result {
        case .synchronized(let record),
             .identifierAssociatedButNewerLocalContent(let record),
             .terminal(let record):
            return record
        case .missing:
            throw ZenMailExplicitOperationError.resourceNotFound
        }
    }

    private static func draftSaveRequest(from draft: DraftRecord) -> DraftSaveRequest {
        DraftSaveRequest(
            draftID: draft.draftID,
            mode: draft.mode,
            threadID: draft.threadID,
            replyToRFCMessageID: draft.replyToRFCMessageID,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            bodyHTML: draft.bodyHTML,
            attachments: draft.attachments
        )
    }

    private static func isDefiniteCreateRejection(_ error: Error) -> Bool {
        guard let serviceError = error as? GmailServiceError else { return false }
        switch serviceError {
        case .missingAccount, .missingTokens, .tokenLookupFailed,
             .invalidMaxResults, .invalidBatchModifyMessageCount, .invalidRequest,
             .reauthRequired:
            return true
        case .requestFailed(let failure):
            switch failure.outcome {
            case .success, .retryAfter:
                return false
            case .authFailed, .clockMismatch, .permanentFailure:
                return true
            }
        case .invalidPayload, .transportFailed:
            return false
        }
    }

    private func syncDraft(id: String, account: Account) async throws -> DraftRecord {
        try await Self.synchronizeDraftRemote(
            key: DraftAutosaveKey(accountID: account.id, draftID: id),
            account: account,
            persistence: persistence,
            gmailServiceFactory: gmailServiceFactory,
            outgoingAttachmentStore: outgoingAttachmentStore,
            requestID: UUID(),
            now: now(),
            clock: now
        )
    }

    private func buildDraftMIME(_ draft: DraftRecord, account: Account) throws -> BuiltOutgoingMessage {
        try Self.buildDraftMIME(
            draft,
            account: account,
            persistence: persistence,
            outgoingAttachmentStore: outgoingAttachmentStore
        )
    }

    private static func buildDraftMIME(
        _ draft: DraftRecord,
        account: Account,
        persistence: MailPersistenceController,
        outgoingAttachmentStore: OutgoingAttachmentStagingStore
    ) throws -> BuiltOutgoingMessage {
        let existingReferences: [String]
        if let threadID = draft.threadID {
            existingReferences = try persistence.messageProjection(
                accountID: account.id,
                threadID: threadID
            ).last?.references ?? []
        } else {
            existingReferences = []
        }
        let email = OutgoingEmail(
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            bodyHTML: draft.bodyHTML,
            replyToRFCMessageID: draft.replyToRFCMessageID,
            threadID: draft.threadID,
            attachments: draft.attachments
        )
        return try MailMIMEBuilder.build(
            AuthenticatedOutgoingEmail(
                email,
                sender: try NativeSendService.authenticatedAccountSender(for: account)
            ),
            existingReferences: existingReferences,
            now: Date(),
            idSeed: UUID(),
            rfcMessageID: DraftLifecycleMessageID.make(
                accountID: account.id,
                draftID: draft.draftID,
                createdAt: draft.createdAt
            ),
            attachmentFileURL: { attachment in
                try outgoingAttachmentStore.fileURL(
                    for: attachment,
                    accountID: account.id,
                    draftID: draft.draftID
                )
            }
        )
    }
}

struct AttachmentFileStore: Sendable {
    let cacheDirectory: URL
    let downloadsDirectory: URL

    static func defaultStore() -> AttachmentFileStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return AttachmentFileStore(
            cacheDirectory: support.appending(path: "ZenMail/Attachments"),
            downloadsDirectory: downloads
        )
    }

    func writeCache(
        _ data: Data,
        accountID: String,
        messageID: String,
        attachmentID: String,
        filename: String
    ) throws -> String {
        let url = cacheURL(
            accountID: accountID,
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename
        )
        let fileManager = FileManager.default
        try PrivateFilesystemScope.createPrivateDirectory(
            at: url.deletingLastPathComponent(),
            fileManager: fileManager
        )
        try data.write(to: url, options: .atomic)
        do {
            try PrivateFilesystemScope.protectPrivateFile(at: url, fileManager: fileManager)
            try quarantine(url)
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
        return url.path
    }

    /// Returns a verified cache hit for click-to-open after ensuring older
    /// cache entries also carry current email-attachment provenance.
    func reusableCachedFilePath(
        accountID: String,
        messageID: String,
        attachmentID: String,
        filename: String,
        expectedByteCount: Int64
    ) throws -> String? {
        guard let url = cachedFileURL(
            accountID: accountID,
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            expectedByteCount: expectedByteCount
        ) else { return nil }
        do {
            let values = try url.resourceValues(forKeys: [.quarantinePropertiesKey])
            if values.quarantineProperties == nil {
                try quarantine(url)
            }
            return url.path
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func cachedFileURL(
        accountID: String,
        messageID: String,
        attachmentID: String,
        filename: String,
        expectedByteCount: Int64
    ) -> URL? {
        guard expectedByteCount >= 0 else { return nil }
        let url = cacheURL(
            accountID: accountID,
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename
        )
        // `isRegularFile` explicitly excludes directories and symbolic links.
        // The staging clone independently uses CLONE_NOFOLLOW to close the
        // final-component race between validation and the clone operation.
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              Int64(size) == expectedByteCount else {
            return nil
        }
        return url
    }

    func writeDownload(_ data: Data, filename: String) throws -> String {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let url = uniqueDownloadURL(for: filename)
        try data.write(to: url, options: .atomic)
        do {
            try quarantine(url)
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
        return url.path
    }

    /// Deletes regular cache files older than `cutoff`. Directory entries and
    /// symbolic links are never treated as cached attachment bytes.
    func pruneCache(olderThan cutoff: Date) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: cacheDirectory.path) else { return }
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        guard let enumerator = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        ) else { return }

        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  modified < cutoff
            else { continue }
            try fileManager.removeItem(at: url)
        }
    }

    private func uniqueDownloadURL(for filename: String) -> URL {
        let basename = safeBasename(filename)
        let first = downloadsDirectory.appending(path: basename)
        guard FileManager.default.fileExists(atPath: first.path) else { return first }

        let ext = first.pathExtension
        let stem = first.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = downloadsDirectory.appending(path: name)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private func quarantine(_ url: URL) throws {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment,
            kLSQuarantineAgentNameKey as String: "SwiftMail",
        ]
        var mutableURL = url
        do {
            try mutableURL.setResourceValues(values)
        } catch let error as NSError {
            throw AttachmentFileStoreError.quarantineFailed(error.code)
        }
    }

    private func safeBasename(_ filename: String) -> String {
        let raw = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw == "." || raw == ".." || raw.hasSuffix("/") {
            return "attachment"
        }
        let basename = URL(fileURLWithPath: filename).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return basename.isEmpty || basename == "." || basename == ".." ? "attachment" : basename
    }

    private func cacheExtension(_ filename: String) -> String? {
        let rawExtension = URL(fileURLWithPath: safeBasename(filename)).pathExtension
        let safeBytes = rawExtension.utf8.filter { byte in
            switch byte {
            case 45, 48...57, 65...90, 95, 97...122:
                true
            default:
                false
            }
        }
        let pathExtension = String(decoding: safeBytes.prefix(32), as: UTF8.self)
        return pathExtension.isEmpty ? nil : pathExtension
    }

    func removePreviews(accountID: String) throws {
        let folder = cacheDirectory.appending(path: PrivateFilesystemScope.component(for: accountID))
        do { try FileManager.default.removeItem(at: folder) }
        catch CocoaError.fileNoSuchFile { }
    }

    private func cacheURL(accountID: String, messageID: String, attachmentID: String, filename: String) -> URL {
        let accountDirectory = cacheDirectory.appending(
            path: PrivateFilesystemScope.component(for: accountID),
            directoryHint: .isDirectory
        )
        // Gmail attachment identifiers can exceed 400 bytes. Hash the remote
        // identity so the cache file always fits macOS's 255-byte name limit,
        // while retaining a short extension so Quick Look can infer the type.
        let identity = PrivateFilesystemScope.component(
            for: "\(messageID)\u{0}\(attachmentID)"
        )
        let name = cacheExtension(filename).map { "\(identity).\($0)" } ?? identity
        return accountDirectory.appending(path: name, directoryHint: .notDirectory)
    }

}

enum AttachmentFileStoreError: Error, Equatable {
    case quarantineFailed(Int)
}

enum AttachmentRepairError: Error, Equatable, Sendable {
    case noMatch
    case ambiguous
    case emptyFreshID
    case unchangedID
}

extension AttachmentRepairError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noMatch: "Attachment repair found no matching MIME part."
        case .ambiguous: "Attachment repair found multiple matching MIME parts."
        case .emptyFreshID: "Attachment repair found an empty attachment identifier."
        case .unchangedID: "Attachment repair found only the stale attachment identifier."
        }
    }
}

private final class SyncEventBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [@Sendable (EngineEvent) -> Void] = []

    func register(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        lock.lock()
        observers.append(observer)
        lock.unlock()
    }

    func emit(_ event: EngineEvent) {
        lock.lock()
        let observers = observers
        lock.unlock()
        for observer in observers {
            observer(event)
        }
    }
}

private enum CredentialAliasRegistrationError: Error {
    case emailOwnedByAnotherAccount
}

enum NativeZenMailEngineError: Error, Equatable {
    case notImplemented
    case customOAuthRequiresExplicitGmailServiceFactory
    case customGmailServiceFactoryRequiresExplicitActionQueue
    case customGmailServiceFactoryRequiresExplicitSendService
    case customGmailServiceFactoryRequiresExplicitDraftService
}

extension NativeZenMailEngineError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notImplemented:
            "This native engine path is not implemented yet."
        case .customOAuthRequiresExplicitGmailServiceFactory:
            "Custom OAuth injection requires an explicit gmailServiceFactory."
        case .customGmailServiceFactoryRequiresExplicitActionQueue:
            "Custom gmailServiceFactory injection requires an explicit actionQueue."
        case .customGmailServiceFactoryRequiresExplicitSendService:
            "Custom gmailServiceFactory injection requires an explicit send service."
        case .customGmailServiceFactoryRequiresExplicitDraftService:
            "Custom gmailServiceFactory injection requires an explicit draft service."
        }
    }
}

private extension NativeSyncScheduler {
    static func live() -> NativeSyncScheduler {
        NativeSyncScheduler(
            isFocused: { ApplicationActivityState.shared.isFocused },
            isVisible: { ApplicationActivityState.shared.isVisible },
            isEnergyConstrained: {
                let processInfo = ProcessInfo.processInfo
                if processInfo.isLowPowerModeEnabled { return true }
                switch processInfo.thermalState {
                case .serious, .critical: return true
                case .nominal, .fair: return false
                @unknown default: return true
                }
            }
        )
    }
}
