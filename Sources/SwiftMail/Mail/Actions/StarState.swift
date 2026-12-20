// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    func hasPendingStarChange(for threadID: MailThread.ID) -> Bool {
        guard let accountID = visibleAccountID else { return false }
        return starMutationStates[ThreadMutationKey(accountID: accountID, threadID: threadID)] != nil
    }

    @discardableResult
    @MainActor
    func toggleStarred(
        threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty,
              let thread = projectedThread(id: threadID)
        else { return Task { .localFailure(.emptyResource) } }

        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: threadID)
        let targetState = !thread.isStarred
        let appended = Self.appendingMutation(
            to: starMutationStates[key],
            currentValue: thread.isStarred,
            desiredValue: targetState
        )
        starMutationStates[key] = appended.state
        let removal = mailbox == .starred && !targetState
            ? optimisticRemoval(of: threadID)
            : nil
        replaceStarredState(threadID: threadID, isStarred: targetState)

        return enqueueSerializedMutation(key: .starred(key)) { @MainActor in
            let envelope = await self.execute(
                id: targetState ? "starThread" : "unstarThread",
                input: ThreadOperationInput(schemaVersion: 1, threadID: threadID),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            guard self.visibleAccountID == accountID,
                  let resolved = Self.resolvingMutation(
                      self.starMutationStates[key],
                      token: appended.token,
                      succeeded: succeeded
                  ) else { return result }
            self.starMutationStates[key] = resolved.remaining
            self.replaceStarredState(threadID: threadID, isStarred: resolved.effectiveValue)
            if let removal, resolved.effectiveValue {
                self.restoreOptimisticRemoval(removal, accountID: accountID)
            }
            return result
        }
    }

    @MainActor
    private func replaceStarredState(threadID: MailThread.ID, isStarred: Bool) {
        var sourceThread = threads.first(where: { $0.id == threadID })
            ?? openedExternalThread.flatMap { $0.id == threadID ? $0 : nil }
        sourceThread?.isStarred = isStarred
        for mailboxID in Array(threadCache.keys) {
            guard let index = threadCache[mailboxID]?.firstIndex(where: { $0.id == threadID }) else {
                continue
            }
            threadCache[mailboxID]?[index].isStarred = isStarred
        }
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].isStarred = isStarred
            threadCache[currentThreadCacheKey] = threads
        }
        if openedExternalThread?.id == threadID {
            openedExternalThread?.isStarred = isStarred
        }

        guard var starredThreads = threadCache[Mailbox.starred.id] else { return }
        if isStarred, let sourceThread,
           !starredThreads.contains(where: { $0.id == threadID })
        {
            starredThreads.append(sourceThread)
            starredThreads.sort {
                let lhsDate = $0.date ?? .distantPast
                let rhsDate = $1.date ?? .distantPast
                return lhsDate == rhsDate ? $0.id < $1.id : lhsDate > rhsDate
            }
        } else if !isStarred {
            starredThreads.removeAll { $0.id == threadID }
        }
        threadCache[Mailbox.starred.id] = starredThreads
    }
}
