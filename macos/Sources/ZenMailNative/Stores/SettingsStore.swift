// SPDX-License-Identifier: MIT

// Owns cached settings state and optimistic settings interactions for SwiftUI. All backend
// reads and writes go through the mail engine.

import Foundation
import Observation

private enum DiagnosticsReportingMessage {
    static let unavailable = "Diagnostics export is unavailable on this Mac."
    static let exportFailed = "The diagnostics archive could not be created."
}

/// Backing store for the settings pane. Each section loads lazily the first
/// time it is opened and stays cached for the session (INSTANCY: reopening a
/// section renders from cache, never a spinner). Mutations update local state
/// first and persist in the background, mirroring the Svelte stores.
@MainActor
@Observable
final class SettingsStore {
    static let undoSendDelayOptions = [0, 5, 10, 20]

    private let engine: ZenMailEngine
    private let diagnosticsExporter: (any DiagnosticsExporting)?
    private let defaultMailAppManager: any DefaultMailAppManaging
    private var accountSettingsGeneration = 0
    private var activeSettingsAccountID: Account.ID?

    // General
    var undoSendDelaySeconds = 10
    var splitInbox = SplitInboxSettings()
    var generalLoaded = false
    var onboardingCompleted = false
    var onboardingLoaded = false
    private(set) var activeNotificationAccountID: Account.ID?
    private var notificationPreferences: [Account.ID: (enabled: Bool, sound: Bool)] = [:]
    private(set) var isDefaultMailApp = false
    private(set) var defaultMailAppBusy = false

    var notificationEnabled: Bool {
        activeNotificationAccountID.flatMap { notificationPreferences[$0]?.enabled } ?? true
    }

    var notificationSoundEnabled: Bool {
        activeNotificationAccountID.flatMap { notificationPreferences[$0]?.sound } ?? true
    }

    // Accounts
    var accounts: [Account] = []
    var accountsLoaded = false
    private(set) var pendingAccountRemoval: Account?
    private(set) var accountActionBusy = false
    private(set) var accountActionError: String?

    // AI
    var ai = AISettings(classificationEnabled: false, summariesEnabled: false)
    var aiLoaded = false
    private(set) var mailIntelligenceAvailability: MailIntelligenceAvailability

    // Signature
    var identities: [SendAsIdentity] = []
    var identitiesLoaded = false

    // Vacation
    var vacation = VacationSettings()
    var vacationLoaded = false

    // Diagnostics reporting is intentionally separate from general settings
    // errors so exporting diagnostics cannot overwrite an unrelated result.
    private(set) var diagnosticsAvailable: Bool
    private(set) var diagnosticsExportBusy = false
    private(set) var diagnosticsExportError: String?
    private(set) var retainedDiagnosticsURL: URL?

    var retainedDiagnosticsFileName: String {
        retainedDiagnosticsURL?.lastPathComponent ?? ""
    }

    /// Human-readable message for the last failed action, shown inline in the
    /// active pane (the native shell has no toast system yet).
    var lastError: String?

    init(
        engine: ZenMailEngine,
        defaultMailAppManager: (any DefaultMailAppManaging)? = nil
    ) {
        self.engine = engine
        mailIntelligenceAvailability = engine.mailIntelligenceAvailability()
        self.defaultMailAppManager = defaultMailAppManager ?? SystemDefaultMailAppManager()
        diagnosticsExporter = nil
        diagnosticsAvailable = false
        diagnosticsExportError = DiagnosticsReportingMessage.unavailable
    }

    init(
        engine: ZenMailEngine,
        diagnosticsExporter: any DiagnosticsExporting,
        defaultMailAppManager: (any DefaultMailAppManaging)? = nil
    ) {
        self.engine = engine
        mailIntelligenceAvailability = engine.mailIntelligenceAvailability()
        self.defaultMailAppManager = defaultMailAppManager ?? SystemDefaultMailAppManager()
        self.diagnosticsExporter = diagnosticsExporter
        diagnosticsAvailable = true
        diagnosticsExportError = nil
    }

    /// True only once the backend meta has been read and says onboarding is
    /// still pending — prevents flashing the onboarding screen at returning
    /// users during the async meta load on cold launch.
    var shouldShowOnboarding: Bool {
        !AppLaunchEnvironment.isUITesting() && onboardingLoaded && !onboardingCompleted
    }

    /// Primary send-as identity's signature HTML (empty if none), used to
    /// prefill the compose and reply editors. Mirrors the Svelte
    /// `getSignatureHtml`: prefer the primary identity, else the first.
    var primarySignatureHTML: String {
        (identities.first { $0.isPrimary } ?? identities.first)?.signatureHTML ?? ""
    }

    // MARK: Section loading

    func load(_ section: SettingsSection) async {
        switch section {
        case .general: await loadGeneral()
        case .accounts: await loadAccounts()
        case .appearance: break // UserDefaults-backed, owned by AppUI
        case .signature: await loadIdentities()
        case .vacation: await loadVacation()
        case .ai: await loadAI()
        case .shortcuts: break // static reference
        }
    }

    func loadGeneral() async {
        guard !generalLoaded else { return }
        let undoValue = try? await engine.metaValue(key: "undo_send_delay_seconds")
        if let undoValue,
           let seconds = Int(undoValue),
           Self.undoSendDelayOptions.contains(seconds) {
            undoSendDelaySeconds = seconds
        } else {
            undoSendDelaySeconds = 10
        }
        let splitInboxModeValue = try? await engine.metaValue(key: "split_inbox_mode")
        let legacyClassificationValue = try? await engine.metaValue(key: "ai_classification_enabled")
        splitInbox.mode = splitInboxModeValue
            .flatMap(SplitInboxMode.init(rawValue:))
            ?? (legacyClassificationValue == "1" ? .ai : .gmail)
        if let categoriesValue = try? await engine.metaValue(key: "split_inbox_ai_categories") {
            splitInbox.aiCategories = Set(
                categoriesValue
                    .split(separator: ",")
                    .compactMap { MailIntelligenceCategory(rawValue: String($0)) }
                    .filter { $0 != .other }
            )
        }
        ai.classificationEnabled = splitInbox.mode == .ai
        generalLoaded = true
        isDefaultMailApp = defaultMailAppManager.isDefaultMailApp()
    }

    func loadOnboarding() async {
        guard !onboardingLoaded else { return }
        onboardingCompleted = (try? await engine.metaValue(key: "onboarding_completed")) == "1"
        onboardingLoaded = true
    }

    func activateNotificationAccount(_ accountID: Account.ID?) async {
        activeNotificationAccountID = accountID
        guard let accountID else { return }
        await loadNotificationPreference(accountID: accountID)
    }

    func loadNotificationPreferences(accountIDs: [Account.ID]) async {
        for accountID in accountIDs {
            await loadNotificationPreference(accountID: accountID)
        }
    }

    private func loadNotificationPreference(accountID: Account.ID) async {
        guard !accountID.isEmpty, accountID.utf8.count <= 1_024,
              notificationPreferences[accountID] == nil else { return }
        async let enabledValue = try? engine.metaValue(key: "notifications_enabled:\(accountID)")
        async let soundValue = try? engine.metaValue(key: "notification_sound_enabled:\(accountID)")
        notificationPreferences[accountID] = await (
            enabled: enabledValue != "0",
            sound: soundValue != "0"
        )
    }

    func notificationPreference(accountID: Account.ID) -> (enabled: Bool, sound: Bool) {
        notificationPreferences[accountID] ?? (true, true)
    }

    @discardableResult
    func setNotificationEnabled(_ enabled: Bool) -> Task<Void, Never> {
        setNotificationPreference(enabled: enabled, sound: nil)
    }

    @discardableResult
    func setNotificationSoundEnabled(_ enabled: Bool) -> Task<Void, Never> {
        setNotificationPreference(enabled: nil, sound: enabled)
    }

    private func setNotificationPreference(
        enabled: Bool?,
        sound: Bool?
    ) -> Task<Void, Never> {
        guard let accountID = activeNotificationAccountID else { return Task {} }
        var preference = notificationPreferences[accountID] ?? (true, true)
        if let enabled { preference.enabled = enabled }
        if let sound { preference.sound = sound }
        notificationPreferences[accountID] = preference
        return persist("update notifications") { [engine] in
            if let enabled {
                try await engine.setMetaValue(
                    key: "notifications_enabled:\(accountID)",
                    value: enabled ? "1" : "0"
                )
            }
            if let sound {
                try await engine.setMetaValue(
                    key: "notification_sound_enabled:\(accountID)",
                    value: sound ? "1" : "0"
                )
            }
        }
    }

    func loadAccounts() async {
        guard !accountsLoaded else { return }
        accounts = (try? await engine.accounts()) ?? []
        accountsLoaded = true
    }

    func requestAccountRemoval(_ account: Account) {
        guard !accountActionBusy, accounts.contains(where: { $0.id == account.id }) else { return }
        pendingAccountRemoval = account
        accountActionError = nil
    }

    func cancelAccountRemoval() {
        guard !accountActionBusy else { return }
        pendingAccountRemoval = nil
    }

    @discardableResult
    func confirmAccountRemoval(
        _ account: Account,
        using remove: @escaping @MainActor (Account.ID) async -> [Account]?
    ) -> Task<Void, Never>? {
        guard pendingAccountRemoval?.id == account.id, !accountActionBusy else { return nil }
        // Consume synchronously in the button action. SwiftUI may set the
        // dialog Binding to false before an unstructured Task begins.
        accountActionBusy = true
        pendingAccountRemoval = nil
        return Task { @MainActor [weak self] in
            guard let self else { return }
            defer { accountActionBusy = false }
            guard let updated = await remove(account.id) else {
                accountActionError = "Couldn’t update accounts. Try again."
                return
            }
            accounts = updated
            accountActionError = nil
        }
    }

    /// Mirrors already-authoritative AuthState after account lifecycle work;
    /// this method never performs persistence or Keychain I/O.
    func synchronizeAccounts(_ authoritativeAccounts: [Account]) {
        guard accountsLoaded else { return }
        accounts = authoritativeAccounts
    }

    func addAccount(using add: @MainActor () async -> [Account]?) async {
        guard !accountActionBusy else { return }
        accountActionBusy = true
        defer { accountActionBusy = false }
        guard let updated = await add() else {
            accountActionError = "Couldn’t update accounts. Try again."
            return
        }
        accounts = updated
        accountActionError = nil
    }

    func loadAI() async {
        // Model readiness can change after an on-device download completes;
        // refresh this projection each time the pane is opened.
        mailIntelligenceAvailability = engine.mailIntelligenceAvailability()
        guard !aiLoaded else { return }
        if let loaded = try? await engine.aiSettings() {
            ai = loaded
        }
        ai.classificationEnabled = splitInbox.mode == .ai
        aiLoaded = true
    }

    func loadIdentities() async {
        guard !identitiesLoaded else { return }
        let generation = accountSettingsGeneration
        let loaded = (try? await engine.identities()) ?? []
        guard generation == accountSettingsGeneration else { return }
        identities = loaded
        identitiesLoaded = true
    }

    /// Account changes synchronously clear every account-scoped settings cache.
    /// The generation guard prevents an older request from publishing after the
    /// active account has changed.
    func handleActiveAccountChange(id: Account.ID?) {
        guard id != activeSettingsAccountID else { return }
        accountSettingsGeneration &+= 1
        activeSettingsAccountID = id
        identities = []
        identitiesLoaded = false
        vacation = VacationSettings()
        vacationLoaded = false
    }

    func loadVacation() async {
        guard !vacationLoaded else { return }
        let generation = accountSettingsGeneration
        let loaded = try? await engine.vacationSettings()
        guard generation == accountSettingsGeneration else { return }
        if let loaded { vacation = loaded }
        vacationLoaded = true
    }

    // MARK: General

    @discardableResult
    func setUndoSendDelaySeconds(_ seconds: Int) -> Task<Void, Never> {
        guard Self.undoSendDelayOptions.contains(seconds) else { return Task {} }
        undoSendDelaySeconds = seconds
        return persist("update undo send") { [engine] in
            try await engine.setMetaValue(key: "undo_send_delay_seconds", value: String(seconds))
        }
    }

    func makeDefaultMailApp() async {
        guard !defaultMailAppBusy else { return }
        defaultMailAppBusy = true
        defer { defaultMailAppBusy = false }
        do {
            try await defaultMailAppManager.makeDefaultMailApp()
            isDefaultMailApp = defaultMailAppManager.isDefaultMailApp()
            lastError = nil
        } catch {
            lastError = "Couldn’t make SwiftMail the default email app."
        }
    }

    func openNotificationSystemSettings() async {
        do {
            try await defaultMailAppManager.openSystemSettings()
            lastError = nil
        } catch {
            lastError = "Couldn’t open System Settings."
        }
    }

    func finishOnboarding(choices: [String: String]) async throws {
        try await engine.completeTutorial(choices: choices)
        applyOnboardingChoices(choices)
        onboardingCompleted = true
        onboardingLoaded = true
        lastError = nil
    }

    private func applyOnboardingChoices(_ choices: [String: String]) {
        if let classificationPreference = choices["ai_classification_enabled"] {
            ai.classificationEnabled = classificationPreference == "1"
        }
        if let summaryPreference = choices["ai_summaries_enabled"] {
            ai.summariesEnabled = summaryPreference == "1"
        }
        if let mode = choices["split_inbox_mode"].flatMap(SplitInboxMode.init(rawValue:)) {
            splitInbox.mode = mode
        }
    }

    func resetOnboarding() async {
        onboardingCompleted = false
        onboardingLoaded = true
        do {
            try await engine.setMetaValue(key: "onboarding_completed", value: "0")
            lastError = nil
        } catch {
            lastError = "Failed to reset onboarding"
        }
    }

    @discardableResult
    func exportDiagnostics() async -> URL? {
        guard !diagnosticsExportBusy else { return nil }
        guard diagnosticsAvailable,
              let diagnosticsExporter else {
            diagnosticsExportError = DiagnosticsReportingMessage.unavailable
            return nil
        }

        diagnosticsExportBusy = true
        defer { diagnosticsExportBusy = false }

        let archiveURL: URL
        do {
            archiveURL = try await diagnosticsExporter.exportDiagnostics()
        } catch is CancellationError {
            diagnosticsExportError = nil
            return nil
        } catch {
            diagnosticsExportError = DiagnosticsReportingMessage.exportFailed
            return nil
        }

        retainedDiagnosticsURL = archiveURL
        diagnosticsExportError = nil
        guard !Task.isCancelled else { return nil }
        return archiveURL
    }

    // MARK: AI

    @discardableResult
    func setSplitInboxMode(_ mode: SplitInboxMode) -> Task<Void, Never> {
        splitInbox.mode = mode
        ai.classificationEnabled = mode == .ai
        return persist("update split inbox") { [engine] in
            try await engine.setMetaValue(key: "split_inbox_mode", value: mode.rawValue)
            try await engine.setAISetting(
                key: "ai_classification_enabled",
                value: mode == .ai ? "1" : "0"
            )
        }
    }

    @discardableResult
    func setSplitInboxAICategory(
        _ category: MailIntelligenceCategory,
        enabled: Bool
    ) -> Task<Void, Never> {
        guard category != .other else { return Task {} }
        if enabled {
            splitInbox.aiCategories.insert(category)
        } else {
            splitInbox.aiCategories.remove(category)
        }
        let value = MailIntelligenceCategory.allCases
            .filter { $0 != .other && splitInbox.aiCategories.contains($0) }
            .map(\.rawValue)
            .joined(separator: ",")
        return persist("update split inbox") { [engine] in
            try await engine.setMetaValue(key: "split_inbox_ai_categories", value: value)
        }
    }

    @discardableResult
    func setSummariesEnabled(_ enabled: Bool) -> Task<Void, Never> {
        ai.summariesEnabled = enabled
        return persist("update AI settings") { [engine] in
            try await engine.setAISetting(key: "ai_summaries_enabled", value: enabled ? "1" : "0")
        }
    }

    // MARK: Signature

    /// Persists a signature to Gmail. Returns false (and sets `lastError`) on failure.
    func saveSignature(email: String, html: String) async -> Bool {
        guard let accountID = activeSettingsAccountID else {
            lastError = "Sign in to save a signature"
            return false
        }
        let generation = accountSettingsGeneration
        do {
            try await engine.updateSignature(
                email: email,
                signatureHTML: html,
                accountID: accountID
            )
            guard generation == accountSettingsGeneration,
                  activeSettingsAccountID == accountID else { return false }
            if let index = identities.firstIndex(where: { $0.email == email }) {
                identities[index].signatureHTML = html
            }
            lastError = nil
            return true
        } catch {
            guard generation == accountSettingsGeneration,
                  activeSettingsAccountID == accountID else { return false }
            lastError = "Failed to save signature"
            return false
        }
    }

    // MARK: Vacation

    /// Persists vacation settings to Gmail. Returns false (and sets `lastError`) on failure.
    func saveVacation(_ settings: VacationSettings) async -> Bool {
        guard let accountID = activeSettingsAccountID else {
            lastError = "Sign in to save vacation settings"
            return false
        }
        let generation = accountSettingsGeneration
        do {
            try await engine.updateVacationSettings(settings, accountID: accountID)
            guard generation == accountSettingsGeneration,
                  activeSettingsAccountID == accountID else { return false }
            vacation = settings
            lastError = nil
            return true
        } catch {
            guard generation == accountSettingsGeneration,
                  activeSettingsAccountID == accountID else { return false }
            lastError = "Failed to save vacation settings"
            return false
        }
    }

    func toggleVacationEnabled() async {
        var updated = vacation
        updated.enabled.toggle()
        _ = await saveVacation(updated)
    }

    // MARK: Helpers

    /// Fire-and-forget persistence for optimistic toggles: local state is
    /// already updated; a failure only surfaces an inline error message.
    /// The task is returned so tests can await completion.
    private func persist(_ label: String, _ operation: @escaping @Sendable () async throws -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                try await operation()
            } catch {
                lastError = "Failed to \(label)"
            }
        }
    }
}
