// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func performMailboxRemoval(
        operationID: String,
        threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty,
              let removal = optimisticRemoval(of: threadID)
        else { return Task { .localFailure(.emptyResource) } }
        let relocation = beginOptimisticRelocation(
            operationID: operationID,
            thread: removal.thread
        )
        let requestID = uuid()
        return Task { @MainActor in
            let envelope = await self.execute(
                id: operationID,
                input: ThreadOperationInput(schemaVersion: 1, threadID: threadID),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            if case .success = result {
                await self.settleOptimisticRelocation(
                    relocation,
                    accountID: accountID,
                    succeeded: true
                )
                return result
            }
            await self.settleOptimisticRelocation(
                relocation,
                accountID: accountID,
                succeeded: false
            )
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    @MainActor
    func beginOptimisticRelocation(
        operationID: String,
        thread: MailThread
    ) -> OptimisticThreadRelocation? {
        var relocated = thread
        var labels = Set(thread.labelIDs)
        let destination: Mailbox
        switch operationID {
        case "trashThread":
            labels.remove("INBOX")
            labels.remove("SPAM")
            labels.insert("TRASH")
            destination = .trash
        case "untrashThread":
            labels.remove("TRASH")
            labels.remove("SPAM")
            labels.insert("INBOX")
            destination = .inbox
        case "markSpam":
            labels.remove("INBOX")
            labels.remove("TRASH")
            labels.insert("SPAM")
            destination = .spam
        case "unmarkSpam":
            labels.remove("SPAM")
            labels.remove("TRASH")
            labels.insert("INBOX")
            destination = .inbox
        case "snoozeThread":
            destination = .snoozed
        default:
            return nil
        }
        relocated.labelIDs = labels.sorted()
        pendingInsertedThreads[destination.id, default: [:]][relocated.id] = relocated
        if destination == .inbox, relocated.isUnread {
            setUnreadInboxCount(unreadInboxCount + 1)
        }
        if let cached = threadCache[destination.id] {
            threadCache[destination.id] = visibleThreads(cached, in: destination)
        }
        return OptimisticThreadRelocation(destination: destination, thread: relocated)
    }

    @MainActor
    func settleOptimisticRelocation(
        _ relocation: OptimisticThreadRelocation?,
        accountID: Account.ID,
        succeeded: Bool
    ) async {
        guard let relocation, visibleAccountID == accountID else { return }
        if !succeeded, relocation.destination == .inbox, relocation.thread.isUnread {
            setUnreadInboxCount(unreadInboxCount - 1)
        }
        pendingInsertedThreads[relocation.destination.id]?.removeValue(forKey: relocation.thread.id)
        if pendingInsertedThreads[relocation.destination.id]?.isEmpty == true {
            pendingInsertedThreads[relocation.destination.id] = nil
        }
        // The engine has either committed the optimistic labels locally or
        // rolled them back. Drop the destination snapshot so its next read is
        // authoritative rather than preserving a pre-action warmed cache.
        threadCache[relocation.destination.id] = nil
        threadWindowStates[relocation.destination.id] = nil
        guard selectedUserLabelID == nil, mailbox == relocation.destination else { return }
        await load(force: true)
    }

    @MainActor
    func optimisticRemoval(of threadID: MailThread.ID) -> OptimisticThreadRemoval? {
        guard let index = threads.firstIndex(where: { $0.id == threadID }) else { return nil }
        let removedThread = threads[index]
        let preRemovalSelection = selectedThreadID
        let preRemovalOpenedThread = openedThreadID
        let preRemovalReplyMode = replyMode
        let preRemovalReplyTargetMessageID = replyTargetMessageID
        let replyWasVisible = isReplyCardVisible
        guard removeThread(threadID) != nil else { return nil }
        return OptimisticThreadRemoval(
            thread: removedThread,
            index: index,
            mailboxID: currentThreadCacheKey,
            selectedThreadID: preRemovalSelection,
            openedThreadID: preRemovalOpenedThread,
            replyMode: preRemovalReplyMode,
            replyTargetMessageID: preRemovalReplyTargetMessageID,
            replyWasVisible: replyWasVisible,
            postRemovalSelectedThreadID: selectedThreadID,
            postRemovalOpenedThreadID: openedThreadID,
            postRemovalNavigationRevision: navigationRevision
        )
    }

    /// Restores a synchronously removed row after an executor rejection.
    ///
    /// - Parameters:
    ///   - removal: Exact row, focus, and document snapshot captured pre-action.
    ///   - accountID: Account that owned the failed operation.
    @MainActor
    func restoreOptimisticRemoval(
        _ removal: OptimisticThreadRemoval,
        accountID: Account.ID
    ) {
        guard visibleAccountID == accountID else { return }
        pendingRemovedThreadIDs[removal.mailboxID]?.remove(removal.thread.id)
        if pendingRemovedThreadIDs[removal.mailboxID]?.isEmpty == true {
            pendingRemovedThreadIDs[removal.mailboxID] = nil
        }

        // The user may have switched mailboxes while the executor was pending.
        // Repair the owning cache regardless, but never disturb the visible
        // projection or focus unless that exact mailbox is still on screen.
        guard currentThreadCacheKey == removal.mailboxID else {
            guard var cached = threadCache[removal.mailboxID],
                  !cached.contains(where: { $0.id == removal.thread.id }) else { return }
            cached.insert(removal.thread, at: min(removal.index, cached.count))
            threadCache[removal.mailboxID] = cached
            if removal.mailboxID == Mailbox.inbox.id, removal.thread.isUnread {
                setUnreadInboxCount(unreadInboxCount + 1)
            }
            return
        }
        guard !threads.contains(where: { $0.id == removal.thread.id }) else { return }
        threads.insert(removal.thread, at: min(removal.index, threads.count))
        threadCache[removal.mailboxID] = threads
        let navigationIsUnchanged = navigationRevision == removal.postRemovalNavigationRevision
        if navigationIsUnchanged,
           selectedThreadID == removal.postRemovalSelectedThreadID {
            selectedThreadID = removal.selectedThreadID
        }
        if navigationIsUnchanged,
           openedThreadID == removal.postRemovalOpenedThreadID {
            if removal.openedThreadID == removal.thread.id {
                presentOpenedThread(removal.thread, updateSelection: false)
            } else if let openedThreadID = removal.openedThreadID,
                      let thread = threads.first(where: { $0.id == openedThreadID }) {
                presentOpenedThread(thread, updateSelection: false)
            } else {
                closeThread()
            }
            if removal.replyWasVisible, !isReplyCardVisible, replyMode == nil {
                replyMode = removal.replyMode
                replyTargetMessageID = removal.replyTargetMessageID
                isReplyCardVisible = removal.replyMode != nil
            }
        }
        justHitInboxZero = false
        if removal.mailboxID == Mailbox.inbox.id, removal.thread.isUnread {
            setUnreadInboxCount(unreadInboxCount + 1)
        }
    }
}
