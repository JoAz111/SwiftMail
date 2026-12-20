// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    func selectMailbox(_ m: Mailbox) {
        draftOpenToken &+= 1
        clearBulkSelection()
        if isTutorialMode {
            guard m == .inbox || m == .snoozed || m == .sent else { return }
            mailbox = m
            closeThread()
            syncTutorialThreads()
            return
        }
        selectedUserLabelID = nil
        mailbox = m
        resetThreadListViewport()
        closeThread()
        justHitInboxZero = false
        if let cached = threadCache[m.id] {
            applyThreads(cached)
        } else if let pending = pendingInsertedThreads[m.id], !pending.isEmpty {
            applyThreads(Self.sortedMailboxThreads(Array(pending.values)))
        } else {
            threads = []
            selectedThreadID = nil
        }
        // Load the new mailbox's threads from the backend.
        Task { @MainActor in
            await self.load()
            await self.prefetchMessages(for: self.threads)
        }
    }

    /// Selects a cached account-scoped Gmail label as a local smart view.
    /// The sidebar swaps to any warm projection synchronously before refresh.
    @MainActor
    func selectUserLabel(_ label: GmailLabel) async {
        guard visibleAccountID != nil,
              userLabels.contains(where: { $0.id == label.id }) else { return }
        draftOpenToken &+= 1
        clearBulkSelection()
        // A label view is not a system mailbox. Keep mailbox-specific commands
        // (Drafts compose, Trash restore) on neutral semantics.
        mailbox = .allMail
        selectedUserLabelID = label.id
        resetThreadListViewport()
        closeThread()
        justHitInboxZero = false
        let hadCachedProjection: Bool
        if let cached = threadCache[currentThreadCacheKey] {
            hadCachedProjection = true
            applyThreads(cached)
        } else {
            hadCachedProjection = false
            threads = []
            selectedThreadID = nil
        }
        await load(force: !hadCachedProjection)
    }

    /// Invalidates all account-scoped projections and transient paging metadata.
    ///
    /// - Parameter resetsUnreadCount: False when the caller publishes the next
    ///   account's count itself, so the Dock badge never flashes 0.
    func clearCaches(resetsUnreadCount: Bool = true) {
        cacheGeneration &+= 1
        threadCache.removeAll()
        threadWindowStates.removeAll()
        resetThreadListViewport()
        selectionScrollTargetID = nil
        messageCache.removeAll()
        messageCacheAccessOrder.removeAll()
        messageCacheCosts.removeAll()
        staleMessageCacheThreadIDs.removeAll()
        messageCacheTotalCost = 0
        messageAttachmentCache.removeAll()
        labelDetailsTask?.cancel()
        labelDetailsTask = nil
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        reloadTask?.cancel()
        reloadTask = nil
        pendingEventThreadIDs.removeAll()
        eventReloadRequiresFullPage = false
        loadingMailboxes.removeAll()
        mailboxPageReads.values.forEach { $0.task.cancel() }
        mailboxPageReads.removeAll()
        readingPaneReads.values.forEach { $0.task.cancel() }
        readingPaneReads.removeAll()
        localReadingPaneReads.values.forEach { $0.task.cancel() }
        localReadingPaneReads.removeAll()
        mailboxLoadTokens.removeAll()
        pendingRemovedThreadIDs.removeAll()
        pendingInsertedThreads.removeAll()
        starMutationStates.removeAll()
        unreadMutationStates.removeAll()
        followUpMutationStates.removeAll()
        labelMutationStates.removeAll()
        notificationOpenToken &+= 1
        zenMessageLoadToken &+= 1
        threads = []
        selectedThreadID = nil
        remoteSearchQuery = nil
        remoteSearchResults = nil
        remoteSearchNextPageToken = nil
        searchPageLoadID = nil
        activeSearchQuery = ""
        if resetsUnreadCount { setUnreadInboxCount(0) }
    }

    /// Clears visibility inherited from a previous mailbox or label selection.
    private func resetThreadListViewport() {
        visibleThreadListIDs.removeAll()
        threadListScrollIsIdle = true
        threadListScrollDirection = .older
    }

    /// Drops draft-existence knowledge only after AuthState publishes its
    /// committed account list. Ordinary account switches retain this state so
    /// captured background saves can finish; confirmed removal does not leak
    /// stale existence into a later re-add of the same Google account ID.
    @MainActor
    func reconcileKnownAccounts(_ accountIDs: Set<Account.ID>) {
        knownDraftKeys = knownDraftKeys.filter { accountIDs.contains($0.accountID) }
        labelCache = labelCache.filter { accountIDs.contains($0.key) }
        labelDetailsRefreshedAt = labelDetailsRefreshedAt.filter { accountIDs.contains($0.key) }
        parkedAccountCaches = parkedAccountCaches.filter { accountIDs.contains($0.key) }
    }

    /// Owns the visible account handoff. Clearing is synchronous so stale
    /// rows disappear immediately. The leaving account's warm lists are parked
    /// and the arriving account's parked lists repaint in the same turn, so a
    /// switch back never shows an empty list or a 0 badge.
    ///
    /// - Parameter engineReady: False while the engine is still switching to
    ///   `id` (see `AuthState.switchAccount`). Engine reads scoped to its
    ///   active account then wait for `engineAccountDidActivate(_:)`; true
    ///   reconciles right away. The forced refresh shares the event debounce
    ///   slot, so the engine's mandatory account-removal event cannot
    ///   duplicate it.
    @MainActor
    func handleActiveAccountChange(id: Account.ID?, email: String?, engineReady: Bool = true) {
        guard id != visibleAccountID || email != activeAccountEmail else {
            if engineReady { engineAccountDidActivate(id) }
            return
        }
        let parked = id.flatMap { parkedAccountCaches.removeValue(forKey: $0) }
        let previousAccountID = visibleAccountID
        if let previousAccountID, previousAccountID != id {
            parkAccountCache(previousAccountID)
        }
        draftOpenToken &+= 1
        clearBulkSelection()
        visibleAccountID = id
        draftDurabilityDegraded = id.map {
            draftDurabilityDegradedAccountIDs.contains($0)
        } ?? false
        searchGeneration &+= 1
        activeAccountEmail = email
        userLabels = UserLabelVisibility.visibleLabels(
            id.flatMap { labelCache[$0] } ?? []
        )
        selectedUserLabelID = nil
        calendarResponses = [:]
        clearCaches(resetsUnreadCount: parked == nil)
        closeThread()
        if let parked {
            threadCache = parked.threadCache
            threadWindowStates = parked.threadWindowStates
            // Seeding the projector with the parked rows makes the repaint
            // reuse them instead of rebuilding every row.
            threadListProjection = parked.projection
            applyThreads(threadCache[currentThreadCacheKey] ?? [])
            setUnreadInboxCount(parked.unreadInboxCount)
        }
        if syncStatus == .offline {
            Task { @MainActor in await refreshQueuedActionCount() }
        }
        awaitsEngineAccount = true
        if engineReady {
            engineAccountDidActivate(id)
        }
    }

    /// Seeds the first launch frame from `LaunchSnapshot`. This is the
    /// launch's first account, not a switch: nothing is cleared and no reload
    /// is scheduled, and the later `handleActiveAccountChange` for the same
    /// account is a no-op. A store that already shows an account ignores it.
    ///
    /// - Parameters:
    ///   - page: Newest local Inbox page of `accountID`.
    ///   - unreadInboxCount: Dock badge value read with the page.
    @MainActor
    func seedLaunchInbox(
        accountID: Account.ID,
        email: String,
        page: MailThreadPage,
        unreadInboxCount: Int
    ) {
        guard visibleAccountID == nil, threadCache.isEmpty, !isTutorialMode else { return }
        visibleAccountID = accountID
        activeAccountEmail = email
        let inbox = visibleThreads(page.threads, in: .inbox)
        threadCache[Mailbox.inbox.id] = inbox
        threadWindowStates[Mailbox.inbox.id] = ThreadWindowState(hasNewer: false, hasOlder: page.hasMore)
        if currentThreadCacheKey == Mailbox.inbox.id {
            applyThreads(inbox)
        }
        setUnreadInboxCount(unreadInboxCount)
    }

    /// Called once the engine's active account is `id`. Releases reads held
    /// during the switch, reconciles the painted cache with the local
    /// projection immediately, and schedules the usual forced refresh.
    @MainActor
    func engineAccountDidActivate(_ id: Account.ID?) {
        guard awaitsEngineAccount, id == visibleAccountID else { return }
        awaitsEngineAccount = false
        let waiters = engineAccountWaiters
        engineAccountWaiters = []
        waiters.forEach { $0.resume() }
        let generation = cacheGeneration
        Task { @MainActor [weak self] in
            guard let self, self.cacheGeneration == generation else { return }
            // A load already in flight for this list is the reconciliation;
            // superseding its token would only discard its result.
            if !self.loadingMailboxes.contains(self.currentThreadCacheKey) {
                await self.load(force: true, localOnly: true)
            }
            guard self.cacheGeneration == generation else { return }
            self.scheduleDebouncedReload()
        }
    }

    /// Suspends until the engine has switched to the visible account.
    @MainActor
    func waitForEngineAccount() async {
        guard awaitsEngineAccount else { return }
        await withCheckedContinuation { engineAccountWaiters.append($0) }
    }

    /// Keeps the leaving account's warm lists for an instant switch back.
    private func parkAccountCache(_ accountID: Account.ID) {
        guard !threadCache.isEmpty else { return }
        // Keep just the previous account's inbox and its matching page cursors.
        let inboxID = Mailbox.inbox.id
        parkedAccountCaches.removeAll()
        guard let inbox = threadCache[inboxID] else { return }
        parkedAccountCaches[accountID] = ParkedAccountCache(
            threadCache: [inboxID: inbox],
            threadWindowStates: threadWindowStates.filter {
                $0.key == inboxID && !$0.value.loadingNewer && !$0.value.loadingOlder
            },
            unreadInboxCount: unreadInboxCount,
            projection: mailbox == .inbox && selectedUserLabelID == nil ? threadListProjection : .empty
        )
    }

    func cycleMailbox(_ direction: Int) {
        let all = Mailbox.allCases
        guard let i = all.firstIndex(of: mailbox) else { return }
        selectMailbox(all[(i + direction + all.count) % all.count])
    }
}
