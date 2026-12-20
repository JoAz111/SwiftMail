// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    func setSplitInboxSettings(_ settings: SplitInboxSettings) {
        guard splitInboxSettings != settings else { return }
        splitInboxSettings = settings
        rebuildThreadListProjection()
    }

    /// Patches the published projection when `previousThreads` differs from
    /// `threads` by one row; otherwise rebuilds it, reusing unchanged rows.
    func rebuildThreadListProjection(replacing previousThreads: [MailThread]? = nil) {
        threadListProjection = threadListProjector.project(
            threads,
            replacing: previousThreads,
            previous: threadListProjection,
            splitInbox: isTutorialMode ? SplitInboxSettings(mode: .off) : splitInboxSettings,
            userLabels: userLabels
        )
    }

    static func labelPresentationChanged(
        from oldValue: [GmailLabel],
        to newValue: [GmailLabel]
    ) -> Bool {
        guard oldValue.count == newValue.count else { return true }
        return zip(oldValue, newValue).contains { pair in
            let (oldLabel, newLabel) = pair
            return oldLabel.id != newLabel.id
                || oldLabel.name != newLabel.name
                || oldLabel.colorHex != newLabel.colorHex
        }
    }
}
