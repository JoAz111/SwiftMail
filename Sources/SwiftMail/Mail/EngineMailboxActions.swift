// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func runMailboxAction(
        kind: NativeActionKind,
        threadID: String,
        accountID: String,
        requestID: UUID,
        until: Int64?,
        labelID: String? = nil
    ) async throws -> NativeMailboxActionResult {
        try await mailboxMutationSequencer.run(accountID: accountID, threadID: threadID) {
            try await self.performMailboxAction(
                kind: kind,
                threadID: threadID,
                accountID: accountID,
                requestID: requestID,
                until: until,
                labelID: labelID
            )
        }
    }

    private func performMailboxAction(
        kind: NativeActionKind,
        threadID: String,
        accountID: String,
        requestID: UUID,
        until: Int64?,
        labelID: String? = nil
    ) async throws -> NativeMailboxActionResult {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            guard try persistence.threadProjection(accountID: accountID, threadID: threadID) != nil else {
                throw SwiftMailExplicitOperationError.resourceNotFound
            }
            let messageIDs = try persistence.messageIDsForThread(
                accountID: accountID,
                threadID: threadID,
                limit: 1_001
            )
            guard !messageIDs.isEmpty else { throw SwiftMailExplicitOperationError.threadHasNoMessages }
            guard messageIDs.count <= 1_000 else { throw SwiftMailExplicitOperationError.tooManyThreadMessages }
            if kind == .applyLabel || kind == .removeLabel, labelID == nil {
                throw SwiftMailExplicitOperationError.unsupported
            }
            let dedupeKey = [kind.rawValue, threadID, labelID].compactMap { $0 }.joined(separator: ":")
            let payload = NativeUserActionPayload(
                threadID: threadID,
                messageIDs: messageIDs,
                until: until,
                labelID: labelID
            )
            // The visible change and its durable intent commit together; a sync write can never
            // land between them and briefly undo the press.
            guard try persistence.stageMailboxIntent(
                accountID: accountID,
                kind: kind,
                dedupeKey: dedupeKey,
                payload: payload,
                operationRequestID: requestID
            )?.didChangeThread == true else {
                return try mailboxResult(
                    for: persistence.latestActionStatus(accountID: accountID, kind: kind, targetID: threadID)
                )
            }
            let receipt = try await actionQueue.enqueueAndRun(
                kind: kind,
                targetID: threadID,
                dedupeKey: dedupeKey,
                payload: payload,
                account: account,
                requestID: requestID
            )
            return try mailboxResult(for: receipt.status)
        }
    }

    private func mailboxResult(for status: ActionStatus?) throws -> NativeMailboxActionResult {
        switch status {
        case .pending, .running, .retrying:
            return .accepted
        case .completed:
            return .completed
        case .failedPermanent, .cancelled:
            throw SwiftMailExplicitOperationError.previousActionFailed
        case nil:
            return .alreadyInDesiredState
        }
    }

    func explicitAccount(id: String) throws -> Account {
        guard let account = try persistence.accounts().first(where: { $0.id == id }) else {
            throw SwiftMailExplicitOperationError.accountNotFound
        }
        return account
    }

    func remoteScope(for mailbox: Mailbox) -> NativeRemoteThreadScope? {
        switch mailbox {
        case .allMail:
            .allMail
        case .inbox:
            .label("INBOX", includeSpamTrash: false)
        case .sent:
            .label("SENT", includeSpamTrash: false)
        case .starred:
            .label("STARRED", includeSpamTrash: false)
        case .drafts:
            .label("DRAFT", includeSpamTrash: false)
        case .spam:
            .label("SPAM", includeSpamTrash: true)
        case .trash:
            .label("TRASH", includeSpamTrash: true)
        case .snoozed:
            nil
        }
    }

    /// Extends a local keyset page when the user reaches its older edge.
    /// All Mail advances its remote frontier across duplicate or excluded
    /// system-mailbox rows so they cannot mask missing archived mail. At most
    /// two Gmail pages are consumed before subsequent history waits for the
    /// next scroll.
    func demandPage(
        localPage: MailThreadPage,
        direction: MailThreadPageDirection,
        limit: Int,
        account: Account,
        scope: NativeRemoteThreadScope,
        reload: () throws -> MailThreadPage
    ) async throws -> MailThreadPage {
        var page = localPage
        var remoteHasMore = try await syncEngine.remoteThreadPageHasMore(
            accountID: account.id,
            scope: scope
        )

        switch direction {
        case .newer:
            return page
        case .newest where !page.threads.isEmpty:
            return MailThreadPage(
                threads: page.threads,
                hasMore: page.hasMore || remoteHasMore
            )
        case .newest, .older:
            break
        }

        let advancesAllMailFrontier: Bool
        if case .older = direction {
            advancesAllMailFrontier = scope == .allMail
        } else {
            advancesAllMailFrontier = false
        }

        var attempts = 0
        while (page.threads.count < limit || advancesAllMailFrontier),
              remoteHasMore,
              attempts < 2 {
            let beforeCount = page.threads.count
            let result = try await withAccountWork(account) {
                try await syncEngine.loadRemoteThreadPage(
                    account: account, scope: scope, pageSize: min(max(limit, 1), 50)
                )
            }
            remoteHasMore = result.hasMore
            page = try reload()
            attempts += 1
            if result.insertedCount > 0 || page.threads.count > beforeCount { break }
        }

        return MailThreadPage(
            threads: page.threads,
            hasMore: page.hasMore || remoteHasMore
        )
    }
}
