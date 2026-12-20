// SPDX-License-Identifier: MIT

// Owns cached settings state and optimistic settings interactions for SwiftUI. All backend
// reads and writes go through the mail engine.

import Foundation
import Observation

enum DiagnosticsReportingMessage {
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

    let engine: ZenMailEngine
    let diagnosticsExporter: (any DiagnosticsExporting)?
    let defaultMailAppManager: any DefaultMailAppManaging
    var accountSettingsGeneration = 0
    var activeSettingsAccountID: Account.ID?

    // General
    var undoSendDelaySeconds = 10
    var splitInbox = SplitInboxSettings()
    var generalLoaded = false
    var onboardingCompleted = false
    var onboardingLoaded = false
    private(set) var activeNotificationAccountID: Account.ID?
    private var notificationPreferences: [Account.ID: (enabled: Bool, sound: Bool)] = [:]
    var isDefaultMailApp = false
    var defaultMailAppBusy = false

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
    var mailIntelligenceAvailability: MailIntelligenceAvailability

    // Signature
    var identities: [SendAsIdentity] = []
    var identitiesLoaded = false

    // Vacation
    var vacation = VacationSettings()
    var vacationLoaded = false

    // Diagnostics reporting is intentionally separate from general settings
    // errors so exporting diagnostics cannot overwrite an unrelated result.
    var diagnosticsAvailable: Bool
    var diagnosticsExportBusy = false
    var diagnosticsExportError: String?
    var retainedDiagnosticsURL: URL?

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
}
