// SPDX-License-Identifier: MIT
//
// This file defines the Mail Intelligence Coordinator service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

enum BackgroundMaintenanceEligibility {
    static func shouldRun(
        isLowPowerModeEnabled: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> Bool {
        guard !isLowPowerModeEnabled else { return false }
        switch thermalState {
        case .nominal, .fair:
            return true
        case .serious, .critical:
            return false
        @unknown default:
            return false
        }
    }
}

/// Turns post-sync snapshots into a single utility-priority inference queue.
/// Work is deliberately chained instead of merely actor-isolated: actors are
/// reentrant across `await`, while Foundation Models sessions permit only one
/// response at a time.
actor MailIntelligenceCoordinator {
    private let provider: any MailIntelligenceProviding
    private let persistence: MailPersistenceController
    private let classificationEnabled: @Sendable () -> Bool
    private let onClassification: @Sendable (String, String) -> Void
    private var classificationTail: Task<Void, Never>?

    init(
        provider: any MailIntelligenceProviding,
        persistence: MailPersistenceController,
        classificationEnabled: @escaping @Sendable () -> Bool,
        onClassification: @escaping @Sendable (String, String) -> Void = { _, _ in }
    ) {
        self.provider = provider
        self.persistence = persistence
        self.classificationEnabled = classificationEnabled
        self.onClassification = onClassification
    }

    /// Enqueues a newly received message and returns immediately. Sync
    /// durability never depends on optional intelligence work. Repeated
    /// history delivery collapses by the latest Gmail message ID, while a new
    /// reply can replace the thread's earlier category.
    func enqueueClassification(forNewMail snapshot: MailSyncThreadSnapshot) {
        guard classificationEnabled() else { return }
        guard let latestMessage = snapshot.messages.max(by: { $0.date < $1.date }) else { return }
        enqueueClassification(
            MailIntelligenceCandidate(
                accountID: snapshot.accountID,
                threadID: snapshot.threadID,
                messageID: latestMessage.gmailMessageID,
                subject: snapshot.subject,
                bodyText: latestMessage.bodyText.map { String($0.prefix(4096)) },
                gmailImportant: snapshot.labels.contains("IMPORTANT")
            )
        )
    }

    func enqueueClassification(_ candidate: MailIntelligenceCandidate) {
        let previous = classificationTail
        let provider = provider
        let persistence = persistence
        let classificationEnabled = classificationEnabled
        let onClassification = onClassification
        classificationTail = Task(priority: .utility) {
            await previous?.value
            guard !Task.isCancelled,
                  classificationEnabled(),
                  provider.availability == .available,
                  (try? persistence.intelligenceClassification(
                      accountID: candidate.accountID,
                      threadID: candidate.threadID
                  ))?.sourceMessageID != candidate.messageID
            else { return }

            do {
                let category = try await provider.classify(
                    subject: candidate.subject,
                    bodyText: candidate.bodyText,
                    gmailImportant: candidate.gmailImportant
                )
                try Task.checkCancellation()
                try persistence.persistIntelligenceCategory(
                    category,
                    sourceMessageID: candidate.messageID,
                    accountID: candidate.accountID,
                    threadID: candidate.threadID
                )
                onClassification(candidate.accountID, candidate.threadID)
            } catch is CancellationError {
                return
            } catch {
                ZenLog.sync.error("on-device classification failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Deterministic test and maintenance barrier. Product navigation never
    /// waits on this method.
    func waitForClassification() async {
        await classificationTail?.value
    }
}
