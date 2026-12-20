// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Settings Store Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

/// Configurable fake engine that records settings calls. `nonisolated(unsafe)`
/// is fine here: SettingsStore is @MainActor, so all mutations are serialized.
private final class FakeSettingsEngine: ZenMailEngine, @unchecked Sendable {
    nonisolated(unsafe) var metaValues: [String: String] = [:]
    nonisolated(unsafe) var aiValues: [String: String] = [:]
    nonisolated(unsafe) var storedIdentities: [SendAsIdentity] = []
    nonisolated(unsafe) var identityLoadGate: SettingsIdentityLoadGate?
    nonisolated(unsafe) var signatureWriteGate: SettingsWriteGate?
    nonisolated(unsafe) var vacationWriteGate: SettingsWriteGate?
    nonisolated(unsafe) var failNextWrite = false
    nonisolated(unsafe) var intelligenceAvailability: MailIntelligenceAvailability = .available

    nonisolated(unsafe) var savedSignatures: [(email: String, html: String)] = []
    nonisolated(unsafe) var savedSignatureAccountIDs: [Account.ID] = []
    nonisolated(unsafe) var savedVacations: [VacationSettings] = []
    nonisolated(unsafe) var savedVacationAccountIDs: [Account.ID] = []
    nonisolated(unsafe) var accountsCalls = 0

    // Mail surface — unused by SettingsStore.
    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { OAuthRequest(authURL: "", callbackScheme: "") }
    func finishOAuth(callbackURL: String) async throws -> Account {
        Account(id: "", email: "", displayName: nil, avatarColor: "")
    }
    func accounts() async throws -> [Account] { accountsCalls += 1; return [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    // Settings surface.
    private func failIfRequested() throws {
        if failNextWrite {
            failNextWrite = false
            throw FakeError.writeFailed
        }
    }

    func aiSettings() async throws -> AISettings {
        AISettings(
            classificationEnabled: aiValues["ai_classification_enabled"] == "1",
            summariesEnabled: aiValues["ai_summaries_enabled"] == "1"
        )
    }
    func setAISetting(key: String, value: String) async throws {
        try failIfRequested()
        aiValues[key] = value
    }
    func mailIntelligenceAvailability() -> MailIntelligenceAvailability {
        intelligenceAvailability
    }
    func identities() async throws -> [SendAsIdentity] {
        guard let identityLoadGate else { return storedIdentities }
        return await identityLoadGate.load(storedIdentities)
    }
    func updateSignature(email: String, signatureHTML: String) async throws {
        if let signatureWriteGate { await signatureWriteGate.wait() }
        try failIfRequested()
        savedSignatures.append((email, signatureHTML))
    }
    func updateSignature(email: String, signatureHTML: String, accountID: Account.ID) async throws {
        if let signatureWriteGate { await signatureWriteGate.wait() }
        try failIfRequested()
        savedSignatureAccountIDs.append(accountID)
        savedSignatures.append((email, signatureHTML))
    }
    func updateVacationSettings(_ settings: VacationSettings) async throws {
        if let vacationWriteGate { await vacationWriteGate.wait() }
        try failIfRequested()
        savedVacations.append(settings)
    }
    func updateVacationSettings(_ settings: VacationSettings, accountID: Account.ID) async throws {
        if let vacationWriteGate { await vacationWriteGate.wait() }
        try failIfRequested()
        savedVacationAccountIDs.append(accountID)
        savedVacations.append(settings)
    }
    func metaValue(key: String) async throws -> String? { metaValues[key] }
    func setMetaValue(key: String, value: String) async throws {
        try failIfRequested()
        metaValues[key] = value
    }

    enum FakeError: Error { case writeFailed }
}

private actor SettingsWriteGate {
    private var entered = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilEntered() async {
        while !entered { await Task.yield() }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
@Test func undoSendDefaultsToTenSecondsAndRejectsUnsupportedPersistedValues() async {
    let missingStore = SettingsStore(engine: FakeSettingsEngine())
    await missingStore.loadGeneral()
    #expect(missingStore.undoSendDelaySeconds == 10)

    let invalidEngine = FakeSettingsEngine()
    invalidEngine.metaValues["undo_send_delay_seconds"] = "15"
    let invalidStore = SettingsStore(engine: invalidEngine)
    await invalidStore.loadGeneral()
    #expect(invalidStore.undoSendDelaySeconds == 10)
}

@MainActor
@Test func undoSendLoadsAndPersistsOnlySupportedDurations() async {
    let engine = FakeSettingsEngine()
    engine.metaValues["undo_send_delay_seconds"] = "20"
    let store = SettingsStore(engine: engine)

    await store.loadGeneral()
    #expect(store.undoSendDelaySeconds == 20)

    await store.setUndoSendDelaySeconds(5).value
    #expect(store.undoSendDelaySeconds == 5)
    #expect(engine.metaValues["undo_send_delay_seconds"] == "5")

    await store.setUndoSendDelaySeconds(15).value
    #expect(store.undoSendDelaySeconds == 5)
    #expect(engine.metaValues["undo_send_delay_seconds"] == "5")
}

@MainActor
@Test func defaultMailAppActionRefreshesDocumentedHandlerState() async {
    let manager = DefaultMailAppManagerSpy()
    let store = SettingsStore(engine: FakeSettingsEngine(), defaultMailAppManager: manager)

    await store.loadGeneral()
    #expect(!store.isDefaultMailApp)

    await store.makeDefaultMailApp()
    #expect(manager.makeDefaultCalls == 1)
    #expect(store.isDefaultMailApp)
    #expect(store.lastError == nil)
}

@MainActor
@Test func notificationAndSoundPreferencesRemainIndependentPerAccount() async {
    let engine = FakeSettingsEngine()
    engine.metaValues["notifications_enabled:account-a"] = "0"
    engine.metaValues["notification_sound_enabled:account-a"] = "1"
    engine.metaValues["notifications_enabled:account-b"] = "1"
    engine.metaValues["notification_sound_enabled:account-b"] = "0"
    let store = SettingsStore(engine: engine)

    await store.loadNotificationPreferences(accountIDs: ["account-a", "account-b"])
    #expect(store.notificationPreference(accountID: "account-b").sound == false)
    await store.activateNotificationAccount("account-a")
    #expect(!store.notificationEnabled)
    #expect(store.notificationSoundEnabled)

    await store.activateNotificationAccount("account-b")
    #expect(store.notificationEnabled)
    #expect(!store.notificationSoundEnabled)

    await store.setNotificationSoundEnabled(true).value
    #expect(engine.metaValues["notification_sound_enabled:account-b"] == "1")
    await store.activateNotificationAccount("account-a")
    #expect(store.notificationSoundEnabled)
}

@MainActor
@Test func onboardingCompletionPersistsInBackendMeta() async throws {
    let engine = FakeSettingsEngine()
    let store = SettingsStore(engine: engine)
    await store.loadOnboarding()
    #expect(store.onboardingCompleted == false)

    try await store.finishOnboarding(choices: [:])

    #expect(store.onboardingCompleted)
    #expect(engine.metaValues["onboarding_completed"] == "1")
}

@MainActor
@Test func onboardingResetPersistsInBackendMeta() async throws {
    let engine = FakeSettingsEngine()
    engine.metaValues["onboarding_completed"] = "1"
    let store = SettingsStore(engine: engine)
    try await store.finishOnboarding(choices: [:])

    await store.resetOnboarding()

    #expect(store.onboardingCompleted == false)
    #expect(engine.metaValues["onboarding_completed"] == "0")
}

@MainActor
@Test func shouldShowOnboardingOnlyReflectsSettledBackendState() async throws {
    // Before the async meta read lands, onboardingCompleted defaults false —
    // shouldShowOnboarding must stay false too, or every already-onboarded
    // user briefly sees the onboarding screen (and loses keys to
    // handleOnboarding) on cold launch.
    let unsetEngine = FakeSettingsEngine()
    let unsetStore = SettingsStore(engine: unsetEngine)
    #expect(unsetStore.shouldShowOnboarding == false)

    await unsetStore.loadOnboarding()
    #expect(unsetStore.shouldShowOnboarding) // meta unset/0 -> onboarding is genuinely pending

    let doneEngine = FakeSettingsEngine()
    doneEngine.metaValues["onboarding_completed"] = "1"
    let doneStore = SettingsStore(engine: doneEngine)
    #expect(doneStore.shouldShowOnboarding == false) // still not loaded yet

    await doneStore.loadOnboarding()
    #expect(doneStore.shouldShowOnboarding == false) // meta says "1" -> never show

    try await doneStore.finishOnboarding(choices: [:])
    #expect(doneStore.shouldShowOnboarding == false)
}

@MainActor
@Test func accountRemovalConfirmationIsConsumedSynchronouslyBeforeDialogDismissal() async {
    let store = SettingsStore(engine: FakeSettingsEngine())
    let a = Account(id: "a", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    let b = Account(id: "b", email: "b@example.com", displayName: nil, avatarColor: "#505058")
    store.accounts = [a, b]
    store.requestAccountRemoval(a)
    #expect(store.pendingAccountRemoval == a)

    let removal = store.confirmAccountRemoval(a) { id in
        #expect(id == a.id)
        return [b]
    }

    // SwiftUI dismisses the dialog immediately after the button action. Its
    // Binding setter must not cancel an already-consumed destructive intent.
    store.cancelAccountRemoval()
    #expect(store.pendingAccountRemoval == nil)
    #expect(store.accountActionBusy)
    await removal?.value

    #expect(store.accounts == [b])
    #expect(store.pendingAccountRemoval == nil)
    #expect(store.accountActionError == nil)
}

@MainActor
@Test func failedAccountActionKeepsCacheAndUsesSafeError() async {
    let store = SettingsStore(engine: FakeSettingsEngine())
    let account = Account(id: "a", email: "private@example.com", displayName: nil, avatarColor: "#505058")
    store.accounts = [account]
    store.requestAccountRemoval(account)

    await store.confirmAccountRemoval(account) { _ in nil }?.value

    #expect(store.accounts == [account])
    #expect(store.pendingAccountRemoval == nil)
    #expect(store.accountActionError == "Couldn’t update accounts. Try again.")
    #expect(!(store.accountActionError?.contains(account.email) ?? true))
}

@MainActor
@Test func accountConfirmationCanBeCancelledWithoutChangingCache() {
    let store = SettingsStore(engine: FakeSettingsEngine())
    let account = Account(id: "a", email: "a@example.com", displayName: nil, avatarColor: "#505058")
    store.accounts = [account]
    store.requestAccountRemoval(account)

    store.cancelAccountRemoval()

    #expect(store.pendingAccountRemoval == nil)
    #expect(store.accounts == [account])
}

@MainActor
@Test func loadedAccountCacheSynchronizesFromAuthWithoutEngineIO() {
    let engine = FakeSettingsEngine()
    let store = SettingsStore(engine: engine)
    let account = Account(id: "added", email: "added@example.com", displayName: nil, avatarColor: "#505058")
    store.accountsLoaded = true

    store.synchronizeAccounts([account])

    #expect(store.accounts == [account])
    #expect(engine.accountsCalls == 0)
}

@MainActor
@Test func duplicateAddRequestsAreSuppressedWhileFirstActionIsInFlight() async {
    let store = SettingsStore(engine: FakeSettingsEngine())
    let gate = SettingsAccountGate()
    let calls = SettingsCallCounter()
    let first = Task { @MainActor in
        await store.addAccount {
            await calls.increment()
            await gate.wait()
            return []
        }
    }
    await gate.waitUntilEntered()

    await store.addAccount {
        await calls.increment()
        return []
    }
    #expect(await calls.value == 1)

    await gate.open()
    await first.value
}

private actor SettingsAccountGate {
    private var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func waitUntilEntered() async { while !entered { await Task.yield() } }
    func open() { continuation?.resume(); continuation = nil }
}

private actor SettingsCallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

// MARK: - AI

@MainActor
@Test func splitInboxDefaultsToGmailAndMigratesTheExistingAIChoice() async {
    let defaultStore = SettingsStore(engine: FakeSettingsEngine())
    await defaultStore.loadGeneral()
    #expect(defaultStore.splitInbox.mode == .gmail)

    let legacyEngine = FakeSettingsEngine()
    legacyEngine.metaValues["ai_classification_enabled"] = "1"
    let migratedStore = SettingsStore(engine: legacyEngine)
    await migratedStore.loadGeneral()
    #expect(migratedStore.splitInbox.mode == .ai)
}

@MainActor
@Test func splitInboxModePersistsAndGatesNewAIClassification() async {
    let engine = FakeSettingsEngine()
    let store = SettingsStore(engine: engine)

    await store.setSplitInboxMode(.ai).value
    #expect(store.splitInbox.mode == .ai)
    #expect(engine.metaValues["split_inbox_mode"] == "ai")
    #expect(engine.aiValues["ai_classification_enabled"] == "1")

    await store.setSplitInboxMode(.off).value
    #expect(engine.metaValues["split_inbox_mode"] == "off")
    #expect(engine.aiValues["ai_classification_enabled"] == "0")
}

@MainActor
@Test func selectedAISplitsPersistInTaxonomyOrderAndReload() async {
    let engine = FakeSettingsEngine()
    let store = SettingsStore(engine: engine)

    for category in SplitInboxSettings.defaultAICategories {
        await store.setSplitInboxAICategory(category, enabled: false).value
    }
    await store.setSplitInboxAICategory(.newsletters, enabled: true).value
    await store.setSplitInboxAICategory(.priority, enabled: true).value

    #expect(engine.metaValues["split_inbox_ai_categories"] == "priority,newsletters")

    let reloaded = SettingsStore(engine: engine)
    await reloaded.loadGeneral()
    #expect(reloaded.splitInbox.aiCategories == [.priority, .newsletters])
}

@MainActor
@Test func summariesTogglePersistsBackendKey() async {
    let engine = FakeSettingsEngine()
    let store = SettingsStore(engine: engine)
    await store.setSummariesEnabled(true).value
    #expect(engine.aiValues["ai_summaries_enabled"] == "1")
}

@MainActor
@Test func aiPaneUsesTheEngineAvailabilityProjection() {
    let engine = FakeSettingsEngine()
    engine.intelligenceAvailability = .appleIntelligenceDisabled
    let store = SettingsStore(engine: engine)

    #expect(store.mailIntelligenceAvailability == .appleIntelligenceDisabled)
}

// MARK: - Signature

@MainActor
@Test func saveSignatureUpdatesCachedIdentity() async {
    let engine = FakeSettingsEngine()
    engine.storedIdentities = [
        SendAsIdentity(email: "me@swiftmail.example", displayName: "Me", signatureHTML: "<p>old</p>", isPrimary: true)
    ]
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")
    await store.load(.signature)
    let ok = await store.saveSignature(email: "me@swiftmail.example", html: "<p>new</p>")
    #expect(ok)
    // Cache must reflect the save, or switching identities and back would
    // resurrect the stale signature (the pane hydrates from this cache).
    #expect(store.identities.first?.signatureHTML == "<p>new</p>")
    #expect(engine.savedSignatures.first?.html == "<p>new</p>")
    #expect(engine.savedSignatureAccountIDs == ["account-a"])
}

@MainActor
@Test func oldAccountSignatureSaveCannotPublishSuccessAfterAccountSwitch() async {
    let engine = FakeSettingsEngine()
    let gate = SettingsWriteGate()
    engine.signatureWriteGate = gate
    engine.storedIdentities = [
        SendAsIdentity(email: "shared@example.com", displayName: "Account A", signatureHTML: "<p>A</p>", isPrimary: true)
    ]
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")
    await store.loadIdentities()

    let save = Task { @MainActor in
        await store.saveSignature(email: "shared@example.com", html: "<p>A saved</p>")
    }
    await gate.waitUntilEntered()

    store.handleActiveAccountChange(id: "account-b")
    store.identities = [
        SendAsIdentity(email: "shared@example.com", displayName: "Account B", signatureHTML: "<p>B</p>", isPrimary: true)
    ]
    store.identitiesLoaded = true
    store.lastError = "Account B state"
    await gate.open()

    // The Gmail write still belongs to account A, but its completion must not
    // mutate account B's cache or trigger a saved flash in account B's pane.
    #expect(await save.value == false)
    #expect(engine.savedSignatures.first?.html == "<p>A saved</p>")
    #expect(
        engine.savedSignatureAccountIDs == ["account-a"],
        "Switching panes must not redirect account A's in-flight Gmail write to account B"
    )
    #expect(store.identities.first?.signatureHTML == "<p>B</p>")
    #expect(store.lastError == "Account B state")
}

@MainActor
@Test func oldAccountSignatureSaveCannotPublishFailureAfterAccountSwitch() async {
    let engine = FakeSettingsEngine()
    let gate = SettingsWriteGate()
    engine.signatureWriteGate = gate
    engine.failNextWrite = true
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")

    let save = Task { @MainActor in
        await store.saveSignature(email: "a@example.com", html: "<p>A</p>")
    }
    await gate.waitUntilEntered()

    store.handleActiveAccountChange(id: "account-b")
    store.lastError = "Account B state"
    await gate.open()

    #expect(await save.value == false)
    #expect(store.lastError == "Account B state")
}

@MainActor
@Test func identityInvalidationClearsAliasesBeforeTheNextAccountRefresh() async {
    let engine = FakeSettingsEngine()
    engine.storedIdentities = [
        SendAsIdentity(email: "old-account@example.com", displayName: nil, signatureHTML: "", isPrimary: true)
    ]
    let store = SettingsStore(engine: engine)
    await store.loadIdentities()

    store.handleActiveAccountChange(id: "account-b")

    #expect(store.identities.isEmpty)
    #expect(store.identitiesLoaded == false)
}

@MainActor
@Test func oldAccountIdentityLoadCannotRepopulateAliasesAfterAccountSwitch() async {
    let engine = FakeSettingsEngine()
    let gate = SettingsIdentityLoadGate()
    engine.identityLoadGate = gate
    engine.storedIdentities = [
        SendAsIdentity(email: "old@example.com", displayName: nil, signatureHTML: "", isPrimary: true)
    ]
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")
    let oldLoad = Task { @MainActor in await store.loadIdentities() }
    await gate.waitUntilFirstLoadEntered()

    store.handleActiveAccountChange(id: "account-b")
    engine.storedIdentities = [
        SendAsIdentity(email: "new@example.com", displayName: nil, signatureHTML: "", isPrimary: true)
    ]
    await store.loadIdentities()
    await gate.releaseFirstLoad()
    await oldLoad.value

    #expect(store.identities.map(\.email) == ["new@example.com"])
}

private actor SettingsIdentityLoadGate {
    private var callCount = 0
    private var firstEntered = false
    private var firstContinuation: CheckedContinuation<[SendAsIdentity], Never>?

    func load(_ value: [SendAsIdentity]) async -> [SendAsIdentity] {
        callCount += 1
        guard callCount == 1 else { return value }
        firstEntered = true
        return await withCheckedContinuation { firstContinuation = $0 }
    }

    func waitUntilFirstLoadEntered() async {
        while !firstEntered { await Task.yield() }
    }

    func releaseFirstLoad() {
        firstContinuation?.resume(returning: [
            SendAsIdentity(email: "old@example.com", displayName: nil, signatureHTML: "", isPrimary: true)
        ])
        firstContinuation = nil
    }
}

@MainActor
@Test func saveSignatureFailureReportsError() async {
    let engine = FakeSettingsEngine()
    engine.failNextWrite = true
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")
    let ok = await store.saveSignature(email: "me@swiftmail.example", html: "<p>x</p>")
    #expect(ok == false)
    #expect(store.lastError != nil)
}

// MARK: - Vacation

@MainActor
@Test func oldAccountVacationSaveCannotPublishSuccessAfterAccountSwitch() async {
    let engine = FakeSettingsEngine()
    let gate = SettingsWriteGate()
    engine.vacationWriteGate = gate
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")
    let accountASettings = VacationSettings(
        enabled: true,
        subject: "Account A away",
        bodyHTML: "",
        contactsOnly: false,
        domainOnly: false,
        startDate: nil,
        endDate: nil
    )

    let save = Task { @MainActor in await store.saveVacation(accountASettings) }
    await gate.waitUntilEntered()

    store.handleActiveAccountChange(id: "account-b")
    let accountBSettings = VacationSettings(
        enabled: false,
        subject: "Account B away",
        bodyHTML: "",
        contactsOnly: false,
        domainOnly: false,
        startDate: nil,
        endDate: nil
    )
    store.vacation = accountBSettings
    store.vacationLoaded = true
    store.lastError = "Account B state"
    await gate.open()

    #expect(await save.value == false)
    #expect(engine.savedVacations == [accountASettings])
    #expect(
        engine.savedVacationAccountIDs == ["account-a"],
        "The vacation responder must be persisted to the account whose pane initiated the save"
    )
    #expect(store.vacation == accountBSettings)
    #expect(store.lastError == "Account B state")
}

@MainActor
@Test func oldAccountVacationSaveCannotPublishFailureAfterAccountSwitch() async {
    let engine = FakeSettingsEngine()
    let gate = SettingsWriteGate()
    engine.vacationWriteGate = gate
    engine.failNextWrite = true
    let store = SettingsStore(engine: engine)
    store.handleActiveAccountChange(id: "account-a")

    let save = Task { @MainActor in await store.saveVacation(VacationSettings()) }
    await gate.waitUntilEntered()

    store.handleActiveAccountChange(id: "account-b")
    store.lastError = "Account B state"
    await gate.open()

    #expect(await save.value == false)
    #expect(store.lastError == "Account B state")
}

// MARK: - Onboarding choices

@MainActor
@Test func onboardingChoicesPersistToBackendMeta() async throws {
    let engine = FakeSettingsEngine()
    let store = SettingsStore(engine: engine)

    try await store.finishOnboarding(choices: [
        "onboarding_goal": "protect",
        "onboarding_workflow": "keyboard",
        "ai_classification_enabled": "1",
        "ai_summaries_enabled": "1",
        "split_inbox_mode": "ai",
    ])

    #expect(store.ai.classificationEnabled)
    #expect(store.ai.summariesEnabled)
    #expect(store.splitInbox.mode == .ai)
    #expect(engine.metaValues["onboarding_completed"] == "1")
    #expect(engine.metaValues["onboarding_goal"] == "protect")
    #expect(engine.metaValues["onboarding_workflow"] == "keyboard")
    #expect(engine.metaValues["ai_classification_enabled"] == "1")
    #expect(engine.metaValues["ai_summaries_enabled"] == "1")
    #expect(engine.metaValues["split_inbox_mode"] == "ai")
}

// MARK: - Diagnostics reporting

@MainActor
@Test func diagnosticsAvailabilityIsExplicitAtConstruction() {
    let unavailable = SettingsStore(engine: FakeSettingsEngine())
    #expect(unavailable.diagnosticsAvailable == false)
    #expect(unavailable.diagnosticsExportBusy == false)
    #expect(unavailable.diagnosticsExportError == "Diagnostics export is unavailable on this Mac.")
    #expect(unavailable.retainedDiagnosticsURL == nil)

    let available = SettingsStore(
        engine: FakeSettingsEngine(),
        diagnosticsExporter: SettingsDiagnosticsExporterSpy { URL(fileURLWithPath: "/unused.aar") }
    )
    #expect(available.diagnosticsAvailable)
    #expect(available.diagnosticsExportError == nil)
}

@MainActor
@Test func exportDiagnosticsSetsBusyImmediatelyAndSuppressesDuplicateRequests() async {
    let gate = SettingsExportGate()
    let exporter = SettingsDiagnosticsExporterSpy { try await gate.wait() }
    let store = SettingsStore(
        engine: FakeSettingsEngine(),
        diagnosticsExporter: exporter
    )

    let first = Task { @MainActor in await store.exportDiagnostics() }
    await waitUntil { exporter.callCount == 1 }
    #expect(store.diagnosticsExportBusy)

    await store.exportDiagnostics()
    #expect(exporter.callCount == 1)

    let archive = URL(fileURLWithPath: "/tmp/ZenMail-Diagnostics.aar")
    await gate.succeed(with: archive)
    _ = await first.value
    #expect(store.diagnosticsExportBusy == false)
    #expect(store.retainedDiagnosticsURL == archive)
}

@MainActor
@Test func exportFailureRedactsUnderlyingDetails() async {
    let exporter = SettingsDiagnosticsExporterSpy {
        throw SettingsDiagnosticsTestError.failure("/Users/alice/private/token-secret")
    }
    let store = SettingsStore(
        engine: FakeSettingsEngine(),
        diagnosticsExporter: exporter
    )
    store.lastError = "keep me"

    await store.exportDiagnostics()

    #expect(store.retainedDiagnosticsURL == nil)
    #expect(store.diagnosticsExportError == "The diagnostics archive could not be created.")
    #expect(store.diagnosticsExportError?.contains("alice") == false)
    #expect(store.diagnosticsExportBusy == false)
    #expect(store.lastError == "keep me")
}

@MainActor
@Test func cancellationClearsBusyWithoutInventingFailure() async {
    let store = SettingsStore(
        engine: FakeSettingsEngine(),
        diagnosticsExporter: SettingsDiagnosticsExporterSpy { throw CancellationError() }
    )

    await store.exportDiagnostics()

    #expect(store.diagnosticsExportBusy == false)
    #expect(store.diagnosticsExportError == nil)
}

@MainActor
@Test func retainedArchiveDisplayNameNeverIncludesItsPath() async {
    let archive = URL(fileURLWithPath: "/Users/alice/Library/Application Support/ZenMail/Diagnostics/Exports/ZenMail-Diagnostics-123.aar")
    let store = SettingsStore(
        engine: FakeSettingsEngine(),
        diagnosticsExporter: SettingsDiagnosticsExporterSpy { archive }
    )

    await store.exportDiagnostics()

    #expect(store.retainedDiagnosticsFileName == "ZenMail-Diagnostics-123.aar")
    #expect(!store.retainedDiagnosticsFileName.contains("/"))
}

@MainActor
@Test func appCompositionInjectsLiveDiagnosticsWithoutChangingEngineSuccess() async throws {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "SettingsDiagnosticsComposition-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appending(path: "ZenMail-Diagnostics.aar")
    let exporter = SettingsDiagnosticsExporterSpy { archive }
    let environment = try DiagnosticsEnvironment.make(
        applicationSupportURL: root,
        exporterFactory: { _, _ in exporter }
    ).get()

    let store = ZenMailNativeApp.makeSettingsStore(
        engine: FakeSettingsEngine(),
        diagnostics: .success(environment)
    )
    await store.exportDiagnostics()

    #expect(store.diagnosticsAvailable)
    #expect(store.retainedDiagnosticsURL == archive)
}

@MainActor
@Test func diagnosticsCompositionFailureLeavesMailSettingsUsableButReportingUnavailable() {
    let store = ZenMailNativeApp.makeSettingsStore(
        engine: FakeSettingsEngine(),
        diagnostics: .failure(.applicationSupportUnavailable)
    )

    #expect(store.diagnosticsAvailable == false)
    #expect(store.diagnosticsExportError == "Diagnostics export is unavailable on this Mac.")
}

@Test func generalSettingsExportsLocalDiagnostics() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let settingsView = try String(
        contentsOf: root.appending(path: "Sources/ZenMailNative/Views/SettingsView.swift"),
        encoding: .utf8
    )
    let app = try String(
        contentsOf: root.appending(path: "Sources/ZenMailNative/App/ZenMailNativeApp.swift"),
        encoding: .utf8
    )

    let generalStart = try #require(settingsView.range(of: "private struct GeneralPane: View"))
    let accountsStart = try #require(settingsView.range(of: "// MARK: - Accounts", range: generalStart.upperBound..<settingsView.endIndex))
    let general = String(settingsView[generalStart.lowerBound..<accountsStart.lowerBound])

    #expect(general.contains("SettingsCard("))
    #expect(general.contains("SecondaryButton("))
    #expect(general.contains("title: \"Export…\""))
    #expect(general.contains("disabled: settings.diagnosticsExportBusy || !settings.diagnosticsAvailable"))
    #expect(general.contains("Task { @MainActor in"))
    #expect(general.contains("await settings.exportDiagnostics()"))
    #expect(general.contains("InlineError(message: settings.diagnosticsExportError)"))
    #expect(general.contains("settings.retainedDiagnosticsFileName"))
    #expect(!general.contains("retainedDiagnosticsURL"))
    #expect(!general.contains("ProgressView"))
    #expect(!general.contains("NSSharingService"))
    #expect(!general.contains("DiagnosticBundleExporter"))
    #expect(!general.contains("AppleArchive"))
    #expect(general.components(separatedBy: "Export…").count == 2)

    #expect(app.contains("static func makeSettingsStore("))
    #expect(app.contains("diagnostics: DiagnosticsEnvironment.shared"))
    #expect(app.contains("diagnosticsExporter: environment.exporter"))
    #expect(!app.contains("engineResult.flatMap"))
}

@Test func accountSettingsUseNativeDestructiveConfirmationAndLocalOnlyCopy() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let settings = try String(
        contentsOf: root.appending(path: "Sources/ZenMailNative/Views/SettingsView.swift"),
        encoding: .utf8
    )
    let dropdown = try String(
        contentsOf: root.appending(path: "Sources/ZenMailNative/Views/AccountDropdown.swift"),
        encoding: .utf8
    )
    let content = try String(
        contentsOf: root.appending(path: "Sources/ZenMailNative/Views/ContentView.swift"),
        encoding: .utf8
    )
    let accountsStart = try #require(settings.range(of: "private struct AccountsPane: View"))
    let accountsEnd = try #require(settings.range(of: "// MARK: - Signature", range: accountsStart.upperBound..<settings.endIndex))
    let pane = String(settings[accountsStart.lowerBound..<accountsEnd.lowerBound])

    #expect(pane.contains("confirmationDialog("))
    #expect(pane.contains("presenting: settings.pendingAccountRemoval"))
    #expect(pane.contains("role: .destructive"))
    #expect(pane.contains("role: .cancel"))
    #expect(pane.contains("settings.confirmAccountRemoval(account) { id in"))
    #expect(!pane.contains("await settings.confirmAccountRemoval(account)"))
    #expect(pane.contains("cached mail from this Mac"))
    #expect(pane.contains("does not delete messages from Gmail"))
    #expect(pane.contains("title: \"Add Account\""))
    #expect(pane.contains("title: \"Remove\""))
    #expect(!pane.contains("ProgressView"))
    #expect(dropdown.contains("await auth.addAccount()"))
    #expect(!dropdown.contains("clearCaches()"))
    #expect(content.contains(".onChange(of: auth.activeAccountID)"))
    #expect(content.contains("store.handleActiveAccountChange(\n                id: newID,\n                email: auth.activeAccount?.email,"))
    #expect(content.contains("settings.synchronizeAccounts(auth.accounts)"))
    #expect(!content.contains("Task { @MainActor in await store.load(force: true) }"))
}

private final class SettingsDiagnosticsExporterSpy: DiagnosticsExporting, @unchecked Sendable {
    private let lock = NSLock()
    private var storedCallCount = 0
    private let operation: @Sendable () async throws -> URL

    var callCount: Int { lock.withLock { storedCallCount } }

    init(operation: @escaping @Sendable () async throws -> URL) {
        self.operation = operation
    }

    func exportDiagnostics() async throws -> URL {
        lock.withLock { storedCallCount += 1 }
        return try await operation()
    }
}

private actor SettingsExportGate {
    private var continuation: CheckedContinuation<URL, Error>?

    func wait() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func succeed(with url: URL) {
        continuation?.resume(returning: url)
        continuation = nil
    }
}

private enum SettingsDiagnosticsTestError: Error {
    case failure(String)
}

@MainActor
private final class DefaultMailAppManagerSpy: DefaultMailAppManaging {
    private(set) var makeDefaultCalls = 0
    private var isDefault = false

    func isDefaultMailApp() -> Bool { isDefault }

    func makeDefaultMailApp() async throws {
        makeDefaultCalls += 1
        isDefault = true
    }

    func openSystemSettings() async throws {}
}

@MainActor
private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
    while !condition() { await Task.yield() }
}
