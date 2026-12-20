// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    func select(_ thread: MailThread) {
        navigationRevision &+= 1
        selectedThreadID = thread.id
        hideReplyCard()
    }

    @MainActor
    func open(_ thread: MailThread) {
        ZenSignposts.openDocument()
        navigationRevision &+= 1
        presentOpenedThread(thread, updateSelection: true)
        if !isTutorialMode, let accountID = visibleAccountID, projectedThread(id: thread.id)?.isUnread == true {
            pendingRead = ThreadMutationKey(accountID: accountID, threadID: thread.id)
        }
    }

    /// A selection, a loading placeholder and a navigation timeout do not
    /// prove that the user saw mail. Consume at most once per explicit open.
    @MainActor
    func presentedMessage(accountID: String?, threadID: String, revision: UInt64) {
        guard let accountID, visibleAccountID == accountID, openedThreadID == threadID,
              revision == openedDocumentRevision,
              pendingRead == ThreadMutationKey(accountID: accountID, threadID: threadID),
              openedMessages.contains(where: {
                  !$0.isDraft && (!$0.bodyHTML.isEmpty || $0.bodyText?.isEmpty == false)
              }),
              projectedThread(id: threadID)?.isUnread == true else { return }
        pendingRead = nil
        markThreadRead(id: threadID)
    }

    func retryOpenedMessage() {
        guard let id = openedThreadID, openedLoadFailed else { return }
        openedLoadFailed = false
        loadMessages(for: id, force: true)
    }

    /// Keep every opened-thread transition on one path. The reading pane renders
    /// `openedMessages`, not the row projection, so changing only an id can pair
    /// the next subject with the previous thread's body and attachments.
    func presentOpenedThread(_ thread: MailThread, updateSelection: Bool) {
        if updateSelection {
            selectedThreadID = thread.id
        }
        openedThreadID = thread.id
        // Threads outside the loaded list (remote search hits) are retained so
        // the reading pane can still resolve them by id.
        openedExternalThread = threads.contains { $0.id == thread.id } ? nil : thread
        hideReplyCard()
        if isTutorialMode {
            openedThreadLoadToken &+= 1
            openedMessages = tutorialMessages[thread.id] ?? []
            openedAttachments = [:]
            return
        }
        if let cached = cachedMessages(for: thread.id) {
            openedMessages = cached
            openedAttachments = Dictionary(uniqueKeysWithValues: cached.compactMap { message in
                // Match the sparse map produced by the asynchronous loader.
                // An empty entry would invalidate a freshly reopened document.
                guard let items = messageAttachmentCache[message.id], !items.isEmpty else { return nil }
                return (message.id, items)
            })
        } else {
            openedMessages = []
            openedAttachments = [:]
        }
        loadMessages(for: thread.id)
    }

    /// Resolves a notification target through the explicit account-scoped
    /// engine read before presenting it. Stale/cross-account callbacks cannot
    /// synthesize a thread from untrusted notification payload fields.
    @MainActor
    func openNotificationThread(accountID: Account.ID, threadID: MailThread.ID) async -> Bool {
        // A system notification must not replace the isolated tutorial
        // mailbox or close its active editor/overlay mid-step.
        guard !isTutorialMode else { return false }
        notificationOpenToken &+= 1
        let requestToken = notificationOpenToken
        let startingNavigationRevision = navigationRevision
        guard visibleAccountID == accountID else { return false }
        guard let thread = try? await engine.thread(id: threadID, accountID: accountID) else {
            return false
        }
        guard notificationOpenToken == requestToken,
              navigationRevision == startingNavigationRevision,
              visibleAccountID == accountID else { return false }
        draftOpenToken &+= 1
        selectedUserLabelID = nil
        mailbox = .inbox
        if let cachedInbox = threadCache[Mailbox.inbox.id] {
            applyThreads(cachedInbox)
        } else {
            threads = []
            selectedThreadID = nil
        }
        open(thread)
        Task { @MainActor in
            // Cached inbox projections often predate the notification. Force
            // the authoritative refresh so the external target is promoted
            // into normal list navigation as soon as persistence catches up.
            await self.load(force: true)
            await self.prefetchMessages(for: self.threads)
        }
        return true
    }
}
