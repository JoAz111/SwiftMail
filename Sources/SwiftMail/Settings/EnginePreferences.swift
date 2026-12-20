// SPDX-License-Identifier: MIT

import Foundation
import NaturalLanguage

extension NativeSwiftMailEngine {
    func pendingActionCount(accountID: String) async throws -> Int {
        _ = try explicitAccount(id: accountID)
        return try persistence.activeActionCount(accountID: accountID)
    }

    func metaValue(key: String) async throws -> String? {
        try persistence.metaValue(accountID: "", key: key)
    }

    func setMetaValue(key: String, value: String) async throws {
        try persistence.setMetaValue(accountID: "", key: key, value: value)
        for prefix in ["notifications_enabled:", "notification_sound_enabled:"] where key.hasPrefix(prefix) {
            let id = String(key.dropFirst(prefix.count))
            if let account = try? explicitAccount(id: id) {
                try await withAccountWork(account) {
                    try? await CalendarAlerts.reconcile(id, storage: CalendarStorage(db: persistence))
                }
            }
        }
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
                        throw SwiftMailExplicitOperationError.accountNotFound
                    }
                    guard let message = try persistence.messageProjection(
                        accountID: accountID,
                        threadID: threadID
                    ).first(where: { $0.id == messageID || $0.gmailMessageID == messageID }) else {
                        throw SwiftMailExplicitOperationError.resourceNotFound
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
                    AppLog.sync.error("identity refresh failed; using cached identities: \(String(describing: type(of: error)), privacy: .public)")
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
        } catch { AppLog.sync.error("Notification acknowledgement could not be saved") }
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
}
