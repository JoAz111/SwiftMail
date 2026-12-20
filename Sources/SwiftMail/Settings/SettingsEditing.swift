// SPDX-License-Identifier: MIT

import Foundation

extension SettingsStore {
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
    func persist(_ label: String, _ operation: @escaping @Sendable () async throws -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                try await operation()
            } catch {
                lastError = "Failed to \(label)"
            }
        }
    }
}
