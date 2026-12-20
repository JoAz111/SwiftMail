// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Loads the newest bounded page for the selected mailbox or label.
    ///
    /// A warm cache is published synchronously by selection methods before this
    /// function runs. Forced refreshes replace only the newest edge and preserve
    /// a deep reader's current window.
    ///
    /// - Parameter force: Whether to bypass a warm newest-page cache.
    /// - Parameter localOnly: Whether to read only the local projection and
    ///   leave remote reconciliation to the background sync pass.
    @MainActor
    func load(force: Bool = false, localOnly: Bool = false) async {
        if isTutorialMode {
            syncTutorialThreads()
            return
        }
        let key = currentThreadCacheKey
        if !force, let cached = threadCache[key] {
            applyThreads(cached)
            if localOnly { return }
            await loadLabels()
            return
        }
        // A deep window deliberately omits the newest edge. A background sync
        // must not teleport that reader to page one; adjacent pages will pick up
        // persisted changes as the user returns toward the top.
        if force,
           let state = threadWindowStates[key],
           state.hasNewer,
           threadCache[key] != nil {
            await refreshUnreadInboxCount()
            await loadLabels(force: true)
            return
        }
        guard force || !loadingMailboxes.contains(key) else { return }
        nextMailboxLoadToken &+= 1
        let loadToken = nextMailboxLoadToken
        mailboxLoadTokens[key] = loadToken
        loadingMailboxes.insert(key)
        defer {
            if mailboxLoadTokens[key] == loadToken {
                mailboxLoadTokens.removeValue(forKey: key)
                loadingMailboxes.remove(key)
            }
        }
        let mailboxToLoad = mailbox
        let labelIDToLoad = selectedUserLabelID
        let accountIDToLoad = visibleAccountID
        await waitForEngineAccount()
        do {
            let page = try await firstPage(
                mailboxToLoad, labelID: labelIDToLoad, accountID: accountIDToLoad,
                localOnly: localOnly, force: force
            )
            guard mailboxLoadTokens[key] == loadToken,
                  mailbox == mailboxToLoad,
                  selectedUserLabelID == labelIDToLoad,
                  visibleAccountID == accountIDToLoad else { return }
            await displayFirstPage(page, key: key, force: force, localOnly: localOnly)
        } catch {
            guard mailboxLoadTokens[key] == loadToken,
                  mailbox == mailboxToLoad,
                  selectedUserLabelID == labelIDToLoad,
                  visibleAccountID == accountIDToLoad else { return }
            if let cached = threadCache[key] {
                applyThreads(cached)
            } else {
                threads = []
                selectedThreadID = nil
            }
        }
        if !threads.isEmpty { justHitInboxZero = false }
        if localOnly { return }
        await loadLabels(force: force)
    }

    /// Returns the one active newest-page read for this account/cache epoch.
    ///
    /// A selected mailbox can therefore await a prefetch already touching Core
    /// Data or Gmail. Swift concurrency donates the waiting task's priority to
    /// the shared task, so demand promotes useful speculative work.
    @MainActor
    func mailboxPage(
        for mailbox: Mailbox,
        intent: ReadIntent
    ) async throws -> MailThreadPage {
        await waitForEngineAccount()
        let key = MailboxPageReadKey(
            accountID: visibleAccountID,
            mailboxID: mailbox.id,
            cacheGeneration: cacheGeneration
        )
        if let active = mailboxPageReads[key] {
            if intent == .demand, active.intent == .speculative {
                mailboxPageReads[key] = active.promotedToDemand()
            }
            let page = try await active.task.value
            if intent == .demand,
               active.intent == .speculative,
               page.threads.isEmpty {
                return try await engine.threadPage(
                    in: mailbox,
                    direction: .newest,
                    limit: Self.threadPageSize
                )
            }
            return page
        }

        nextReadToken &+= 1
        let token = nextReadToken
        let task = Task(priority: intent == .demand ? .userInitiated : .utility) { [engine] in
            if intent == .demand {
                try await engine.threadPage(
                    in: mailbox,
                    direction: .newest,
                    limit: Self.threadPageSize
                )
            } else {
                try await engine.localThreadPage(
                    in: mailbox,
                    direction: .newest,
                    limit: Self.threadPageSize
                )
            }
        }
        mailboxPageReads[key] = ActiveRead(token: token, intent: intent, task: task)
        defer {
            if mailboxPageReads[key]?.token == token {
                mailboxPageReads.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    /// Coalesces speculative reading-pane work with demand for the same target.
    ///
    /// Concurrent demand reads retain their existing last-request-wins behavior;
    /// only a speculative/demand overlap is shared. This preserves explicit
    /// refresh semantics while removing the interaction-time prefetch race.
    @MainActor
    func readingPane(
        for threadID: MailThread.ID,
        intent: ReadIntent
    ) async throws -> ReadingPanePayload {
        await waitForEngineAccount()
        let key = ReadingPaneReadKey(
            accountID: visibleAccountID,
            threadID: threadID,
            cacheGeneration: cacheGeneration
        )
        if intent == .demand, let localRead = localReadingPaneReads[key] {
            localReadingPaneReads[key] = localRead.promotedToDemand()
            if let payload = try? await localRead.task.value {
                return payload
            }
        }
        if let active = readingPaneReads[key],
           intent == .speculative || active.intent == .speculative {
            if intent == .demand {
                readingPaneReads[key] = active.promotedToDemand()
            }
            return try await active.task.value
        }

        nextReadToken &+= 1
        let token = nextReadToken
        let task = Task(priority: intent == .demand ? .userInitiated : .utility) { [engine] in
            let snapshot = try await engine.readingPane(threadID: threadID)
            return await Task.detached(priority: .utility) {
                ReadingPanePayload(
                    snapshot: snapshot,
                    retainedCost: RetainedByteCost.readingPane(snapshot)
                )
            }.value
        }
        readingPaneReads[key] = ActiveRead(token: token, intent: intent, task: task)
        defer {
            if readingPaneReads[key]?.token == token {
                readingPaneReads.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    @MainActor
    func locallyAvailableReadingPane(
        for threadID: MailThread.ID
    ) async throws -> ReadingPanePayload? {
        await waitForEngineAccount()
        let key = ReadingPaneReadKey(
            accountID: visibleAccountID,
            threadID: threadID,
            cacheGeneration: cacheGeneration
        )
        if let active = readingPaneReads[key] {
            return try await active.task.value
        }
        if let active = localReadingPaneReads[key] {
            return try await active.task.value
        }

        nextReadToken &+= 1
        let token = nextReadToken
        let task: Task<ReadingPanePayload?, Error> = Task(priority: .utility) { [engine] in
            guard let snapshot = try await engine.locallyAvailableReadingPane(
                threadID: threadID
            ) else { return nil }
            return await Task.detached(priority: .utility) {
                ReadingPanePayload(
                    snapshot: snapshot,
                    retainedCost: RetainedByteCost.readingPane(snapshot)
                )
            }.value
        }
        localReadingPaneReads[key] = ActiveRead(
            token: token,
            intent: .speculative,
            task: task
        )
        defer {
            if localReadingPaneReads[key]?.token == token {
                localReadingPaneReads.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    @MainActor
    private func firstPage(
        _ mailbox: Mailbox, labelID: GmailLabel.ID?, accountID: String?, localOnly: Bool, force: Bool
    ) async throws -> MailThreadPage {
        if let labelID {
            guard let accountID else { return MailThreadPage(threads: [], hasMore: false) }
            if localOnly {
                let local = try await engine.threads(labelID: labelID, accountID: accountID)
                let sorted = Self.sortedMailboxThreads(local)
                return MailThreadPage(
                    threads: Array(sorted.prefix(Self.threadPageSize)),
                    hasMore: sorted.count > Self.threadPageSize
                )
            }
            return try await engine.threadPage(
                labelID: labelID, accountID: accountID, direction: .newest, limit: Self.threadPageSize
            )
        }
        if force && !localOnly {
            return try await engine.threadPage(in: mailbox, direction: .newest, limit: Self.threadPageSize)
        }
        return try await mailboxPage(for: mailbox, intent: localOnly ? .speculative : .demand)
    }

    @MainActor
    private func displayFirstPage(_ page: MailThreadPage, key: String, force: Bool, localOnly: Bool) async {
        let pageThreads = selectedUserLabelID == nil
            ? visibleThreads(page.threads, in: mailbox)
            : page.threads
        let existing = threadCache[key] ?? []
        let visibleIDs = visibleThreadListIDs
        let refreshedPageIDs = Set(pageThreads.map(\.id))
        let visibleRowRequiresExistingWindow = visibleIDs.contains { !refreshedPageIDs.contains($0) }
        let shouldMergeRefresh = force && !existing.isEmpty && visibleRowRequiresExistingWindow
        let loaded = shouldMergeRefresh
            ? Self.mergingThreadPages(existing, pageThreads)
            : pageThreads
        threadCache[key] = loaded
        threadWindowStates[key] = ThreadWindowState(
            hasNewer: false,
            hasOlder: page.hasMore || (shouldMergeRefresh && loaded.count > pageThreads.count),
            pendingTrimEdge: loaded.count > Self.threadWindowLimit ? .older : nil
        )
        applyThreads(loaded)
        if localOnly,
           mailbox == .inbox,
           selectedUserLabelID == nil,
           loaded.isEmpty {
            syncStatus = .syncing
        }
        if mailbox == .inbox, selectedUserLabelID == nil {
            if !localOnly && (page.hasMore || engine.unreadThreadCountIsAuthoritative) {
                await refreshUnreadInboxCount()
            } else {
                setUnreadInboxCount(pageThreads.lazy.filter(\.isUnread).count)
            }
        }
        settleCurrentThreadWindowIfPossible()
    }
}
