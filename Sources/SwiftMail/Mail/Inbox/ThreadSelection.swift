// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @discardableResult
    @MainActor
    func archiveSelected() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            tutorialRemoveSelected(moveToSnoozed: false)
            if currentTutorialStep.id == .archive { advanceTutorialStep() }
            return Task { .localFailure(.unexpectedOutput) }
        }
        guard allowsInboxTriage else { return Task { .localFailure(.unexpectedOutput) } }
        guard let selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return archiveThread(id: selectedThreadID)
    }

    @discardableResult
    @MainActor
    func archiveThread(
        id threadID: MailThread.ID
    ) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        if isTutorialMode {
            selectedThreadID = threadID
            return archiveSelected()
        }
        guard allowsInboxTriage else { return Task { .localFailure(.unexpectedOutput) } }
        guard let accountID = visibleAccountID else { return Task { .localFailure(.missingAccount) } }
        guard !threadID.isEmpty else { return Task { .localFailure(.emptyResource) } }
        let requestID = uuid()
        guard let removal = optimisticRemoval(of: threadID) else {
            return Task { .localFailure(.emptyResource) }
        }
        // The row leaves synchronously. A real executor rejection restores the
        // tombstone so future reloads cannot hide valid mail for the session.
        return Task { @MainActor in
            let envelope = await self.execute(
                id: "archiveThread",
                input: ThreadOperationInput(schemaVersion: 1, threadID: threadID),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let result = self.mailboxResult(envelope, accountID: accountID)
            if case .success = result { return result }
            self.restoreOptimisticRemoval(removal, accountID: accountID)
            return result
        }
    }

    func selectBulkRange(
        through threadID: MailThread.ID,
        orderedThreadIDs: [MailThread.ID]
    ) {
        guard allowsInboxTriage,
              let destinationIndex = orderedThreadIDs.firstIndex(of: threadID),
              threads.contains(where: { $0.id == threadID })
        else { return }
        guard let anchorID = bulkSelectionAnchorID,
              let anchorIndex = orderedThreadIDs.firstIndex(of: anchorID)
        else {
            bulkSelectionAnchorID = threadID
            bulkSelectedThreadIDs = [threadID]
            return
        }
        let bounds = min(anchorIndex, destinationIndex)...max(anchorIndex, destinationIndex)
        bulkSelectedThreadIDs = Set(orderedThreadIDs[bounds])
    }

    func setBulkSelection(_ ids: Set<MailThread.ID>, anchor: MailThread.ID?) {
        guard allowsInboxTriage else { return }
        bulkSelectedThreadIDs = ids
        bulkSelectionAnchorID = anchor
    }

    func clearBulkSelection() {
        bulkSelectedThreadIDs.removeAll()
        bulkSelectionAnchorID = nil
    }

    func reconcileBulkSelection(among threadIDs: [MailThread.ID]) {
        bulkSelectedThreadIDs.formIntersection(threadIDs)
        if let bulkSelectionAnchorID,
           !threadIDs.contains(bulkSelectionAnchorID) {
            self.bulkSelectionAnchorID = bulkSelectedThreadIDs.first
        }
    }

    @MainActor
    func archiveBulkSelection() {
        guard allowsInboxTriage,
              visibleAccountID != nil
        else { return }
        let orderedIDs = threads.map(\.id).filter(bulkSelectedThreadIDs.contains)
        guard !orderedIDs.isEmpty else {
            clearBulkSelection()
            return
        }
        clearBulkSelection()
        for threadID in orderedIDs {
            _ = archiveThread(id: threadID)
        }
    }

    @discardableResult
    @MainActor
    func trashSelected() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard mailbox != .trash else { return Task { .localFailure(.unexpectedOutput) } }
        guard let threadID = selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return trashThread(id: threadID)
    }

    @discardableResult
    @MainActor
    func trashThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "trashThread", threadID: id)
    }

    @discardableResult
    @MainActor
    func untrashThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "untrashThread", threadID: id)
    }

    @discardableResult
    @MainActor
    func markSpamSelected() -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        guard mailbox != .spam, mailbox != .trash else {
            return Task { .localFailure(.unexpectedOutput) }
        }
        guard let threadID = selectedThreadID else { return Task { .localFailure(.emptyResource) } }
        return markSpamThread(id: threadID)
    }

    @discardableResult
    @MainActor
    func markSpamThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "markSpam", threadID: id)
    }

    @discardableResult
    @MainActor
    func unmarkSpamThread(id: MailThread.ID) -> Task<MailOperationAdapterResult<MailOperationMailboxDisposition>, Never> {
        performMailboxRemoval(operationID: "unmarkSpam", threadID: id)
    }
}
