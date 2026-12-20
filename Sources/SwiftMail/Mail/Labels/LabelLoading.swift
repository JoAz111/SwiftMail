// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func loadLabels(force: Bool = false) async {
        guard let accountID = visibleAccountID else {
            userLabels = []
            return
        }
        if !force, let cached = labelCache[accountID] {
            let visible = UserLabelVisibility.visibleLabels(cached)
            labelCache[accountID] = visible
            userLabels = visible
            scheduleLabelDetailHydration(for: visible, accountID: accountID)
            return
        }
        do {
            let listed = try await engine.labels(accountID: accountID)
            guard visibleAccountID == accountID else { return }
            let previous = Dictionary(
                (labelCache[accountID] ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { current, _ in current }
            )
            let merged = listed.map { label in
                guard let cached = previous[label.id] else { return label }
                return GmailLabel(
                    id: label.id,
                    name: label.name,
                    colorHex: label.colorHex ?? cached.colorHex,
                    unreadThreadCount: label.unreadThreadCount ?? cached.unreadThreadCount
                )
            }
            let loaded = orderedLabels(
                UserLabelVisibility.visibleLabels(merged),
                accountID: accountID
            )
            labelCache[accountID] = loaded
            userLabels = loaded
            scheduleLabelDetailHydration(for: loaded, accountID: accountID)
        } catch {
            guard visibleAccountID == accountID else { return }
            let visible = UserLabelVisibility.visibleLabels(labelCache[accountID] ?? [])
            labelCache[accountID] = visible
            userLabels = visible
            scheduleLabelDetailHydration(for: visible, accountID: accountID)
        }
    }

    /// Publishes label names immediately, then fills optional Gmail color and
    /// unread-count metadata without delaying the rest of the mailbox load.
    @MainActor
    private func scheduleLabelDetailHydration(
        for labels: [GmailLabel],
        accountID: Account.ID
    ) {
        let missing = labels.filter { $0.unreadThreadCount == nil }
        let isRefreshDue = labelDetailsRefreshedAt[accountID].map {
            Date().timeIntervalSince($0) >= Self.labelDetailRefreshInterval
        } ?? false
        let pending = missing.isEmpty && isRefreshDue ? labels : missing
        guard !pending.isEmpty, labelDetailsTask == nil else { return }
        let engine = self.engine
        labelDetailsTask = Task { @MainActor [weak self] in
            for label in pending {
                guard !Task.isCancelled else { return }
                guard let details = try? await engine.labelDetails(label, accountID: accountID)
                else { continue }
                guard let self, self.visibleAccountID == accountID else { return }
                self.applyLabelDetails(details, accountID: accountID)
            }
            guard let self, self.visibleAccountID == accountID else { return }
            self.labelDetailsRefreshedAt[accountID] = Date()
            self.labelDetailsTask = nil
        }
    }

    @MainActor
    private func applyLabelDetails(_ details: GmailLabel, accountID: Account.ID) {
        guard var cached = labelCache[accountID],
              let index = cached.firstIndex(where: { $0.id == details.id })
        else { return }
        cached[index] = details
        labelCache[accountID] = cached
        if visibleAccountID == accountID {
            userLabels = cached
        }
    }

    private func labelOrderKey(accountID: Account.ID) -> String {
        "swiftmail.label-order.\(accountID)"
    }

    private func orderedLabels(_ labels: [GmailLabel], accountID: Account.ID) -> [GmailLabel] {
        let stored = preferences.stringArray(forKey: labelOrderKey(accountID: accountID)) ?? []
        let rank = Dictionary(uniqueKeysWithValues: stored.enumerated().map { ($1, $0) })
        return labels.enumerated().sorted { lhs, rhs in
            let lhsRank = rank[lhs.element.id] ?? (stored.count + lhs.offset)
            let rhsRank = rank[rhs.element.id] ?? (stored.count + rhs.offset)
            return lhsRank < rhsRank
        }.map(\.element)
    }

    func persistLabelOrder(_ labels: [GmailLabel], accountID: Account.ID) {
        preferences.set(labels.map(\.id), forKey: labelOrderKey(accountID: accountID))
    }
}
