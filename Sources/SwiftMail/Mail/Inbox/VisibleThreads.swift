// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Publishes a bounded projection while preserving selection and document state.
    ///
    /// - Parameter loaded: Current newest-to-oldest thread window.
    func applyThreads(_ loaded: [MailThread]) {
        let previous = selectedThreadID
        threads = loaded
        if openedThreadID != nil, openedMessages.isEmpty {
            // Until message bodies arrive, the reading document uses the row's
            // fallback HTML. Refresh its cache identity with that projection.
            openedDocumentRevision &+= 1
        }
        // Preserve the current selection across reloads (e.g. background sync);
        // fall back to the first thread when it's gone or there was none.
        if let previous, loaded.contains(where: { $0.id == previous }) {
            selectedThreadID = previous
        } else {
            selectedThreadID = loaded.first?.id
        }
        // A notification/search hit can initially live outside the cached list.
        // Promote it once the authoritative mailbox refresh includes it; only
        // genuinely external documents are exempt from missing-row closure.
        if let openedThreadID {
            if loaded.contains(where: { $0.id == openedThreadID }) {
                openedExternalThread = nil
            } else if openedExternalThread == nil {
                // A sync can remove the document currently being read (for
                // example after the same Gmail action completes elsewhere).
                closeThread()
            }
        }
    }

    /// Notifies the app badge only when the exact Inbox unread total changed.
    func publishUnreadInboxCountIfChanged() {
        let currentCount = unreadInboxCount
        guard currentCount != lastPublishedUnreadInboxCount else { return }
        lastPublishedUnreadInboxCount = currentCount
        onUnreadInboxCountChanged?(currentCount)
    }

    /// Reapplies optimistic removals and insertions to a freshly fetched page.
    ///
    /// - Parameters:
    ///   - rawThreads: Authoritative local-engine page.
    ///   - mailbox: System mailbox represented by that page.
    /// - Returns: Page adjusted for operations that have not settled yet.
    func visibleThreads(_ rawThreads: [MailThread], in mailbox: Mailbox) -> [MailThread] {
        let key = mailbox.id
        var visible = rawThreads
        if let pending = pendingRemovedThreadIDs[key], !pending.isEmpty {
            let rawIDs = Set(rawThreads.map(\.id))
            let stillPending = pending.intersection(rawIDs)
            pendingRemovedThreadIDs[key] = stillPending.isEmpty ? nil : stillPending
            if !stillPending.isEmpty {
                visible.removeAll { stillPending.contains($0.id) }
            }
        }
        if let inserted = pendingInsertedThreads[key], !inserted.isEmpty {
            var rowsByID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
            rowsByID.merge(inserted) { _, optimistic in optimistic }
            visible = Self.sortedMailboxThreads(Array(rowsByID.values))
        }
        return visible
    }

    /// Sorts rows by descending timestamp and ascending immutable ID.
    ///
    /// - Parameter threads: Rows from one or more mailbox pages.
    /// - Returns: Canonically ordered rows for stable keyset boundaries.
    static func sortedMailboxThreads(_ threads: [MailThread]) -> [MailThread] {
        threads.sorted { lhs, rhs in
            let lhsDate = lhs.date ?? .distantPast
            let rhsDate = rhs.date ?? .distantPast
            return lhsDate == rhsDate ? lhs.id < rhs.id : lhsDate > rhsDate
        }
    }

    /// Reload only for events that change visible mail data, so the UI
    /// doesn't churn on every sync tick.
    func shouldReload(for event: EngineEvent) -> Bool {
        switch event.kind {
        // Incremental commits already publish the changed thread IDs.
        case .syncCompleted: event.isFullSync && (event.newCount ?? 0) > 0
        case .emailUpdated, .emailUnsnoozed: true
        case .actionRejected: true
        case .syncStart, .syncProgress, .syncError, .newMail, .reauthRequired,
             .draftDurabilityDegraded, .draftDurabilityRecovered: false
        }
    }

    func dropOptimisticOverlay(for threadID: MailThread.ID) {
        for key in Array(pendingRemovedThreadIDs.keys) {
            pendingRemovedThreadIDs[key]?.remove(threadID)
        }
        for key in Array(pendingInsertedThreads.keys) {
            pendingInsertedThreads[key]?[threadID] = nil
        }
        pendingRemovedThreadIDs = pendingRemovedThreadIDs.filter { !$0.value.isEmpty }
        pendingInsertedThreads = pendingInsertedThreads.filter { !$0.value.isEmpty }
    }

    func showActionRejectionNotice(for kind: NativeActionKind?) {
        showNotice(Self.rejectionNotice(for: kind))
    }

    func showNotice(_ text: String) {
        mailboxActionRejectionNotice = text
        actionRejectionNoticeTask?.cancel()
        let duration = actionRejectionNoticeDuration
        actionRejectionNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, duration) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.mailboxActionRejectionNotice = nil
        }
    }

    /// Names the refused action so the user knows which change did not stick.
    static func rejectionNotice(for kind: NativeActionKind?) -> String {
        switch kind {
        case .archive: "Archive not saved"
        case .snooze, .unsnooze: "Snooze not saved"
        case .markRead, .markUnread: "Read state not saved"
        case .trash, .untrash: "Trash not saved"
        case .markSpam, .unmarkSpam: "Spam change not saved"
        case .star, .unstar: "Star not saved"
        case .applyLabel, .removeLabel: "Label not saved"
        case .send: "Send unconfirmed. Check Sent and Drafts."
        case nil: "Change not saved"
        }
    }
}
