// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// True only when every thread was actioned this session (not when the
    /// inbox was empty from the start).
    var isZenCelebrating: Bool { threads.isEmpty && zenActioned > 0 }
    var isZenEmpty: Bool { zenTotal == 0 && zenActioned == 0 }

    @discardableResult
    func startZenSession() -> Bool {
        if isTutorialMode {
            zenTotal = threads.count
            zenActioned = 0
            zenStartedAt = Date()
            zenMessages = []
            if selectedThreadID == nil { selectedThreadID = threads.first?.id }
            return true
        }
        guard allowsInboxTriage else { return false }
        zenTotal = threads.count
        zenActioned = 0
        zenStartedAt = Date()
        zenMessages = []
        if selectedThreadID == nil { selectedThreadID = threads.first?.id }
        return true
    }

    @MainActor
    func zenArchive() {
        guard allowsInboxTriage, selectedThread != nil else { return }
        zenActioned += 1
        archiveSelected()
    }

    @discardableResult
    @MainActor
    func zenSnooze(
        until timestamp: Int64
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard selectedThread != nil else { return Task { .localFailure(.emptyResource) } }
        zenActioned += 1
        return snoozeSelected(until: timestamp)
    }

    @MainActor
    func zenMarkUnreadAndSkip() {
        markSelectedUnread()
        // The thread stays in the list (only archive/snooze shrink the queue),
        // so this counts as a skip, not an action — else "remaining" and
        // "actioned" could disagree forever.
        zenSkipNext()
    }

    /// Skip forward, wrapping around the queue (unlike list navigation).
    func zenSkipNext() { moveZenSelection(1) }
    func zenGoBack() { moveZenSelection(-1) }

    private func moveZenSelection(_ direction: Int) {
        guard !threads.isEmpty else { return }
        guard let selectedThreadID,
              let index = threads.firstIndex(where: { $0.id == selectedThreadID })
        else {
            selectedThreadID = threads.first?.id
            return
        }
        self.selectedThreadID = threads[(index + direction + threads.count) % threads.count].id
    }

    // A fast skip can change selection before the next load starts.
    var zenMessage: MailMessage? {
        guard let message = zenMessages.last, message.threadID == selectedThreadID else { return nil }
        return message
    }

    var zenBodyHTML: String {
        if let message = zenMessage, !message.bodyHTML.isEmpty { return message.bodyHTML }
        return selectedThread?.bodyHTML ?? ""
    }

    @MainActor
    func loadZenMessages() async {
        zenMessageLoadToken &+= 1
        let loadToken = zenMessageLoadToken
        let generation = cacheGeneration
        let accountID = visibleAccountID
        zenMessages = []
        guard let id = selectedThreadID else { return }
        if isTutorialMode {
            zenMessages = tutorialMessages[id] ?? []
            return
        }
        await waitForEngineAccount()
        guard !Task.isCancelled, selectedThreadID == id, visibleAccountID == accountID else { return }
        let latest: MailMessage?
        if let accountID, let message = try? await engine.latestMessage(threadID: id, accountID: accountID),
           !message.isDraft, !message.bodyHTML.isEmpty {
            latest = message
        } else {
            // The cache may contain only headers. Use the existing hydration path.
            guard !Task.isCancelled, selectedThreadID == id, visibleAccountID == accountID else { return }
            latest = try? await engine.messages(threadID: id).last { !$0.isDraft }
        }
        guard !Task.isCancelled,
              zenMessageLoadToken == loadToken,
              cacheGeneration == generation,
              visibleAccountID == accountID,
              selectedThreadID == id else { return }
        zenMessages = latest.map { [$0] } ?? []
    }
}
