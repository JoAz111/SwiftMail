// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Snooze the selected thread until the given wake-up time (epoch seconds).
    /// Same optimistic removal as archive, but the backend call is a snooze —
    /// the thread moves to the Snoozed view and returns when the time expires.
    @discardableResult
    @MainActor
    func snoozeSelected(
        until timestamp: Int64
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            tutorialRemoveSelected(moveToSnoozed: true)
            if currentTutorialStep.id == .snooze { advanceTutorialStep() }
            return Task { .localFailure(.unexpectedOutput) }
        }
        guard let targetID = selectedThreadID else {
            return Task { .localFailure(.emptyResource) }
        }
        return snoozeThread(id: targetID, until: timestamp)
    }

    /// Target the document/row that requested the picker. This avoids applying
    /// a delayed picker result to a newer keyboard selection.
    @discardableResult
    @MainActor
    func snoozeThread(
        id targetID: MailThread.ID,
        until timestamp: Int64
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            selectedThreadID = targetID
            return snoozeSelected(until: timestamp)
        }
        guard let accountID = visibleAccountID, !targetID.isEmpty else {
            return Task { .localFailure(visibleAccountID == nil ? .missingAccount : .emptyResource) }
        }
        let requestID = uuid()
        guard let removal = optimisticRemoval(of: targetID) else {
            return Task { .localFailure(.emptyResource) }
        }
        let relocation = beginOptimisticRelocation(
            operationID: "snoozeThread",
            thread: removal.thread
        )
        return Task { @MainActor in
            let envelope = await self.execute(
                id: "snoozeThread",
                input: SnoozeThreadInput(schemaVersion: 1, threadID: targetID, until: timestamp),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: targetID)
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

    /// Schedule or cancel a no-reply reminder without delaying the current
    /// surface. The projected due date changes synchronously and only the
    /// latest transition may roll itself back.
    @discardableResult
    @MainActor
    func setFollowUpReminder(
        threadID: MailThread.ID,
        dueAt: Int64?
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let previous = projectedFollowUpDueAt(threadID: threadID)
        guard previous.found else { return Task { .localFailure(.emptyResource) } }
        let previousDueAt = previous.dueAt
        let previousIsFollowUp = previous.isFollowUp
        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: threadID)
        let projectedDueAt = dueAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let desired = FollowUpProjection(dueAt: projectedDueAt, isFollowUp: false)
        let appended = Self.appendingMutation(
            to: followUpMutationStates[key],
            currentValue: FollowUpProjection(dueAt: previousDueAt, isFollowUp: previousIsFollowUp),
            desiredValue: desired
        )
        followUpMutationStates[key] = appended.state
        replaceFollowUpState(threadID: threadID, dueAt: projectedDueAt, isFollowUp: false)

        return enqueueSerializedMutation(key: .followUp(key)) { @MainActor in
            let envelope = await self.execute(
                id: "setFollowUpReminder",
                input: SetFollowUpReminderInput(
                    schemaVersion: 1,
                    threadID: threadID,
                    dueAt: dueAt
                ),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            guard self.visibleAccountID == accountID,
                  let resolved = Self.resolvingMutation(
                      self.followUpMutationStates[key],
                      token: appended.token,
                      succeeded: succeeded
                  ) else { return result }
            self.followUpMutationStates[key] = resolved.remaining
            self.replaceFollowUpState(
                threadID: threadID,
                dueAt: resolved.effectiveValue.dueAt,
                isFollowUp: resolved.effectiveValue.isFollowUp
            )
            return result
        }
    }

    @MainActor
    private func projectedFollowUpDueAt(
        threadID: MailThread.ID
    ) -> (found: Bool, dueAt: Date?, isFollowUp: Bool) {
        if let thread = threads.first(where: { $0.id == threadID }) {
            return (true, thread.followUpDueAt, thread.isFollowUp)
        }
        if let thread = openedExternalThread, thread.id == threadID {
            return (true, thread.followUpDueAt, thread.isFollowUp)
        }
        return (false, nil, false)
    }

    @MainActor
    private func replaceFollowUpState(
        threadID: MailThread.ID,
        dueAt: Date?,
        isFollowUp: Bool
    ) {
        for mailboxID in Array(threadCache.keys) {
            guard let index = threadCache[mailboxID]?.firstIndex(where: { $0.id == threadID }) else {
                continue
            }
            threadCache[mailboxID]?[index].followUpDueAt = dueAt
            threadCache[mailboxID]?[index].isFollowUp = isFollowUp
        }
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].followUpDueAt = dueAt
            threads[index].isFollowUp = isFollowUp
            threadCache[currentThreadCacheKey] = threads
        }
        if openedExternalThread?.id == threadID {
            openedExternalThread?.followUpDueAt = dueAt
            openedExternalThread?.isFollowUp = isFollowUp
        }
        if let index = remoteSearchResults?.firstIndex(where: { $0.id == threadID }) {
            remoteSearchResults?[index].followUpDueAt = dueAt
            remoteSearchResults?[index].isFollowUp = isFollowUp
        }
    }
}
