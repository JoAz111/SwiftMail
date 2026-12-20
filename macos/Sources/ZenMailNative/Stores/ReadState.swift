// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @discardableResult
    @MainActor
    func markSelectedUnread() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard let id = selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return markThreadUnread(id: id)
    }

    @discardableResult
    @MainActor
    func markThreadUnread(
        id: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if openedThreadID == id { pendingRead = nil }
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !id.isEmpty,
              let currentUnread = projectedThread(id: id)?.isUnread
        else { return Task { .localFailure(.emptyResource) } }
        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: id)
        let token = beginUnreadMutation(
            key: key,
            currentUnread: currentUnread,
            desiredUnread: true
        )
        return enqueueSerializedMutation(key: .unread(key)) { @MainActor in
            let envelope = await self.execute(
                id: "markUnread",
                input: ThreadOperationInput(schemaVersion: 1, threadID: id),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: id)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            self.completeUnreadMutation(
                key: key,
                token: token,
                succeeded: succeeded
            )
            return result
        }
    }

    @discardableResult
    @MainActor
    func markThreadRead(
        id: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard !isTutorialMode else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !id.isEmpty,
              let currentUnread = projectedThread(id: id)?.isUnread
        else { return Task { .localFailure(.emptyResource) } }
        let requestID = uuid()
        let key = ThreadMutationKey(accountID: accountID, threadID: id)
        let token = beginUnreadMutation(
            key: key,
            currentUnread: currentUnread,
            desiredUnread: false
        )
        return enqueueSerializedMutation(key: .unread(key)) { @MainActor in
            let envelope = await self.execute(
                id: "markRead",
                input: ThreadOperationInput(schemaVersion: 1, threadID: id),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: id)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            let succeeded: Bool
            if case .success = result { succeeded = true } else { succeeded = false }
            self.completeUnreadMutation(
                key: key,
                token: token,
                succeeded: succeeded
            )
            return result
        }
    }

    @MainActor
    func enqueueSerializedMutation<Result: Sendable>(
        key: SerializedMutationKey,
        operation: @escaping @MainActor () async -> Result
    ) -> Task<Result, Never> {
        let predecessor = serializedMutationTails[key]?.completion
        nextSerializedMutationToken &+= 1
        let tailToken = nextSerializedMutationToken
        let operationTask = Task { @MainActor in
            await predecessor?.value
            return await operation()
        }
        let completion = Task { @MainActor [weak self] in
            _ = await operationTask.value
            guard let self,
                  self.serializedMutationTails[key]?.token == tailToken else { return }
            self.serializedMutationTails[key] = nil
        }
        serializedMutationTails[key] = SerializedMutationTail(
            token: tailToken,
            completion: completion
        )
        return operationTask
    }

    static func appendingMutation<Value: Equatable>(
        to existing: ReversibleMutationState<Value>?,
        currentValue: Value,
        desiredValue: Value
    ) -> (token: UUID, state: ReversibleMutationState<Value>) {
        let token = UUID()
        var state = existing ?? ReversibleMutationState(
            baselineValue: currentValue,
            mutations: []
        )
        state.mutations.append(ReversibleMutation(token: token, desiredValue: desiredValue))
        return (token, state)
    }

    static func resolvingMutation<Value: Equatable>(
        _ existing: ReversibleMutationState<Value>?,
        token: UUID,
        succeeded: Bool
    ) -> (remaining: ReversibleMutationState<Value>?, effectiveValue: Value)? {
        guard var state = existing,
              let index = state.mutations.firstIndex(where: { $0.token == token }) else { return nil }
        state.mutations[index].outcome = succeeded ? .succeeded : .failed
        if state.mutations.contains(where: { $0.outcome == .pending }) {
            let effective = state.mutations.last(where: { $0.outcome != .failed })?.desiredValue
                ?? state.baselineValue
            return (state, effective)
        }
        let settled = state.mutations.last(where: { $0.outcome == .succeeded })?.desiredValue
            ?? state.baselineValue
        return (nil, settled)
    }

    @MainActor
    private func beginUnreadMutation(
        key: ThreadMutationKey,
        currentUnread: Bool,
        desiredUnread: Bool
    ) -> UUID {
        let appended = Self.appendingMutation(
            to: unreadMutationStates[key],
            currentValue: currentUnread,
            desiredValue: desiredUnread
        )
        unreadMutationStates[key] = appended.state
        replaceUnreadState(threadID: key.threadID, isUnread: desiredUnread)
        return appended.token
    }

    @MainActor
    private func completeUnreadMutation(
        key: ThreadMutationKey,
        token: UUID,
        succeeded: Bool
    ) {
        guard visibleAccountID == key.accountID,
              let resolved = Self.resolvingMutation(
                  unreadMutationStates[key],
                  token: token,
                  succeeded: succeeded
              ) else { return }
        unreadMutationStates[key] = resolved.remaining
        replaceUnreadState(threadID: key.threadID, isUnread: resolved.effectiveValue)
    }

    @MainActor
    func mailboxResult(
        _ envelope: MailOperationEnvelope,
        accountID: Account.ID
    ) -> MailOperationAdapterResult<MailOperationMailboxDisposition> {
        guard visibleAccountID == accountID else { return .localFailure(.staleAccount) }
        if case .success(_, .mailboxMutation(let disposition)) = envelope.outcome {
            return .success(value: disposition, envelope: envelope)
        }
        if case .failure = envelope.outcome { return .executorFailure(envelope) }
        return .localFailure(.unexpectedOutput)
    }

    @MainActor
    func projectedThread(id: MailThread.ID) -> MailThread? {
        threads.first(where: { $0.id == id })
            ?? openedExternalThread.flatMap { $0.id == id ? $0 : nil }
    }

    @MainActor
    private func replacingUnreadState(in thread: MailThread, isUnread: Bool) -> MailThread {
        MailThread(
            id: thread.id,
            sender: thread.sender,
            senderEmail: thread.senderEmail,
            subject: thread.subject,
            snippet: thread.snippet,
            dateLabel: thread.dateLabel,
            categories: thread.categories,
            smartCategory: thread.smartCategory,
            avatarText: thread.avatarText,
            isUnread: isUnread,
            isStarred: thread.isStarred,
            bodyPreview: thread.bodyPreview,
            bodyHTML: thread.bodyHTML,
            date: thread.date,
            messageCount: thread.messageCount,
            participantNames: thread.participantNames,
            attachmentNames: thread.attachmentNames,
            labelIDs: thread.labelIDs,
            isFollowUp: thread.isFollowUp,
            followUpDueAt: thread.followUpDueAt
        )
    }

    /// Replaces unread state in every warm window and maintains the exact badge.
    ///
    /// - Parameters:
    ///   - threadID: Immutable thread ID being updated optimistically.
    ///   - isUnread: Desired projected unread state.
    @MainActor
    private func replaceUnreadState(threadID: MailThread.ID, isUnread: Bool) {
        let cachedInboxThread = threadCache[Mailbox.inbox.id]?.first(where: { $0.id == threadID })
        let previousThread = cachedInboxThread
            ?? projectedThread(id: threadID)
        let changesInboxCount = (cachedInboxThread != nil
            || previousThread?.labelIDs.contains("INBOX") == true)
            && previousThread?.isUnread != isUnread
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index] = replacingUnreadState(in: threads[index], isUnread: isUnread)
        }
        if let external = openedExternalThread, external.id == threadID {
            openedExternalThread = replacingUnreadState(in: external, isUnread: isUnread)
        }
        for key in Array(threadCache.keys) {
            guard let cachedThreads = threadCache[key] else { continue }
            guard let cachedIndex = cachedThreads.firstIndex(where: { $0.id == threadID }) else { continue }
            var updatedCache = cachedThreads
            updatedCache[cachedIndex] = replacingUnreadState(
                in: cachedThreads[cachedIndex],
                isUnread: isUnread
            )
            threadCache[key] = updatedCache
        }
        if changesInboxCount, let wasUnread = previousThread?.isUnread {
            setUnreadInboxCount(unreadInboxCount + (wasUnread ? -1 : 1))
        }
    }
}
