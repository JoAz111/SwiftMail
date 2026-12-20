// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func threads(in mailbox: Mailbox) async throws -> [MailThread] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        return try persistence.threadProjection(accountID: activeAccountID, mailbox: mailbox)
    }

    /// Reads one system-mailbox page directly from the local SQLite projection.
    ///
    /// This override is the production performance boundary: unlike the
    /// protocol's array-backed default, it never materializes the complete
    /// mailbox before slicing the requested page.
    ///
    /// - Parameters:
    ///   - mailbox: System mailbox to query for the active account.
    ///   - direction: Newest edge or adjacent keyset cursor.
    ///   - limit: Maximum number of rows to return.
    /// - Returns: A bounded newest-to-oldest page and continuation flag.
    /// - Throws: Persistence failures.
    func threadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return MailThreadPage(threads: [], hasMore: false)
        }
        let account = try explicitAccount(id: activeAccountID)
        let localPage = try persistence.threadProjectionPage(
            accountID: activeAccountID,
            mailbox: mailbox,
            direction: direction,
            limit: limit
        )
        guard let scope = remoteScope(for: mailbox) else { return localPage }
        return try await demandPage(
            localPage: localPage,
            direction: direction,
            limit: limit,
            account: account,
            scope: scope,
            reload: {
                try self.persistence.threadProjectionPage(
                    accountID: activeAccountID,
                    mailbox: mailbox,
                    direction: direction,
                    limit: limit
                )
            }
        )
    }

    func localThreadPage(
        in mailbox: Mailbox,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return MailThreadPage(threads: [], hasMore: false)
        }
        let page = try persistence.threadProjectionPage(
            accountID: activeAccountID,
            mailbox: mailbox,
            direction: direction,
            limit: limit
        )
        // Consult only the persisted cursor. An exact-size cached page
        // does not imply Gmail reached the end.
        guard case .newest = direction, !page.hasMore, let scope = remoteScope(for: mailbox) else { return page }
        let more = try await syncEngine.remoteThreadPageHasMore(accountID: activeAccountID, scope: scope)
        return MailThreadPage(threads: page.threads, hasMore: more)
    }

    func threads(labelID: String, accountID: String) async throws -> [MailThread] {
        _ = try explicitAccount(id: accountID)
        return try persistence.threadProjection(accountID: accountID, labelID: labelID)
    }

    /// Reads one account-label page directly from the local SQLite projection.
    ///
    /// - Parameters:
    ///   - labelID: Gmail label identifier scoped to `accountID`.
    ///   - accountID: Explicit account that owns the label.
    ///   - direction: Newest edge or adjacent keyset cursor.
    ///   - limit: Maximum number of rows to return.
    /// - Returns: A bounded newest-to-oldest page and continuation flag.
    /// - Throws: Account validation, label validation, or persistence failures.
    func threadPage(
        labelID: String,
        accountID: String,
        direction: MailThreadPageDirection,
        limit: Int
    ) async throws -> MailThreadPage {
        let account = try explicitAccount(id: accountID)
        let localPage = try persistence.threadProjectionPage(
            accountID: accountID,
            labelID: labelID,
            direction: direction,
            limit: limit
        )
        return try await demandPage(
            localPage: localPage,
            direction: direction,
            limit: limit,
            account: account,
            scope: .label(labelID, includeSpamTrash: false),
            reload: {
                try self.persistence.threadProjectionPage(
                    accountID: accountID,
                    labelID: labelID,
                    direction: direction,
                    limit: limit
                )
            }
        )
    }

    /// Uses Gmail's authoritative Inbox label count when available without
    /// forcing every Inbox page into the local cache.
    ///
    /// - Parameter mailbox: System mailbox to count for the active account.
    /// - Returns: Complete unread count, or zero before an account is active.
    /// - Throws: Persistence failures.
    func localUnreadInboxCount(accountID: String) async throws -> Int? {
        try persistence.unreadThreadCount(accountID: accountID, mailbox: .inbox)
    }

    func unreadThreadCount(in mailbox: Mailbox) async throws -> Int {
        guard let activeAccountID = try persistence.activeAccountID() else { return 0 }
        let localCount = try persistence.unreadThreadCount(
            accountID: activeAccountID,
            mailbox: mailbox
        )
        guard mailbox == .inbox else { return localCount }

        do {
            let account = try explicitAccount(id: activeAccountID)
            let label = try await gmailServiceFactory(account).fetchLabel(id: "INBOX")
            guard let unread = label.threadsUnread?.intValue, unread >= 0 else {
                return localCount
            }
            return unread
        } catch {
            AppLog.sync.error(
                "authoritative Inbox unread count unavailable; using local cache: \(String(describing: type(of: error)), privacy: .public)"
            )
            return localCount
        }
    }

    private func hydrate(_ threadID: String, account: Account) async throws {
        try await withAccountWork(account) {
            try await syncEngine.hydrateThread(id: threadID, account: account)
        }
    }

    func messages(threadID: String) async throws -> [MailMessage] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        if try persistence.threadRequiresContentHydration(
            accountID: activeAccountID,
            threadID: threadID
        ) {
            try await hydrate(threadID, account: explicitAccount(id: activeAccountID))
        }
        return try persistence.messageProjection(accountID: activeAccountID, threadID: threadID)
    }

    func readingPane(threadID: String) async throws -> ReadingPaneSnapshot {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return ReadingPaneSnapshot(messages: [], attachmentsByMessageID: [:])
        }
        if try persistence.threadRequiresContentHydration(
            accountID: activeAccountID,
            threadID: threadID
        ) {
            try await hydrate(threadID, account: explicitAccount(id: activeAccountID))
        }
        return try persistence.readingPaneProjection(
            accountID: activeAccountID,
            threadID: threadID
        )
    }

    func locallyAvailableReadingPane(
        threadID: String
    ) async throws -> ReadingPaneSnapshot? {
        guard let activeAccountID = try persistence.activeAccountID(),
              try persistence.threadHasCompleteLocalContent(
                  accountID: activeAccountID,
                  threadID: threadID
              )
        else { return nil }
        var snapshot = try persistence.readingPaneProjection(
            accountID: activeAccountID,
            threadID: threadID
        )
        snapshot.requiresContentRefresh = try persistence.threadRequiresContentHydration(
            accountID: activeAccountID,
            threadID: threadID
        )
        return snapshot
    }

    func thread(id: String, accountID: String) async throws -> MailThread? {
        _ = try explicitAccount(id: accountID)
        return try persistence.threadProjection(accountID: accountID, threadID: id)
    }

    func threads(ids: [String], accountID: String) async throws -> [MailThread] {
        _ = try explicitAccount(id: accountID)
        return try persistence.threadProjections(accountID: accountID, threadIDs: ids)
    }

    func messages(threadID: String, limit: Int, accountID: String) async throws -> [MailMessage] {
        let account = try explicitAccount(id: accountID)
        guard try persistence.threadExists(accountID: accountID, threadID: threadID) else {
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
        if try persistence.threadRequiresContentHydration(
            accountID: accountID,
            threadID: threadID
        ) {
            try await hydrate(threadID, account: account)
        }
        return try persistence.messageProjection(accountID: accountID, threadID: threadID, limit: limit)
    }

    func latestMessage(threadID: String, accountID: String) async throws -> MailMessage? {
        _ = try explicitAccount(id: accountID)
        guard try persistence.threadExists(accountID: accountID, threadID: threadID) else {
            throw SwiftMailExplicitOperationError.resourceNotFound
        }
        return try persistence.latestMessageProjection(accountID: accountID, threadID: threadID)
    }
}
