// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func handleEngineEvent(_ event: EngineEvent) {
        if let accountID = event.accountID {
            switch event.kind {
            case .draftDurabilityDegraded:
                draftDurabilityDegradedAccountIDs.insert(accountID)
            case .draftDurabilityRecovered:
                draftDurabilityDegradedAccountIDs.remove(accountID)
            default:
                break
            }
            draftDurabilityDegraded = visibleAccountID.map {
                draftDurabilityDegradedAccountIDs.contains($0)
            } ?? false
        }
        guard !isTutorialMode else { return }
        if event.kind == .actionRejected {
            if event.rejectedActionKind == .send, let actionID = event.sourceActionID {
                pendingSends.removeAll { $0.accountID == event.accountID && $0.actionID == actionID }
            }
            // A refused change in any account deserves a reason, not only the visible one.
            showActionRejectionNotice(for: event.rejectedActionKind)
        }
        if event.kind == .emailUpdated,
           let sourceActionID = event.sourceActionID,
           let pendingIndex = pendingSends.firstIndex(where: {
               $0.actionID == sourceActionID
                   && (event.accountID == nil || $0.accountID == event.accountID)
           }) {
            let pending = pendingSends[pendingIndex]
            if pending.accountID == visibleAccountID,
               pending.email.threadID == openedThreadID {
                var awaitingConfirmation = pending
                awaitingConfirmation.phase = .awaitingConfirmation
                pendingSends[pendingIndex] = awaitingConfirmation
            } else {
                pendingSends.remove(at: pendingIndex)
            }
        }
        // The engine observer fans events from every signed-in account into a
        // single store. Only the visible account may alter this projection.
        if let visibleAccountID,
           let eventAccountID = event.accountID,
           eventAccountID != visibleAccountID {
            return
        }
        if event.kind == .emailUpdated, event.isFullSync, event.threadID == nil {
            guard mailbox == .inbox, selectedUserLabelID == nil, threads.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.visibleAccountID == event.accountID,
                      self.mailbox == .inbox, self.selectedUserLabelID == nil,
                      self.threads.isEmpty else { return }
                await self.load(force: true, localOnly: true)
            }
            return
        }
        updateSyncStatus(for: event)
        guard shouldReload(for: event) else { return }
        reconcileMailbox(for: event)
    }

    @MainActor
    private func updateSyncStatus(for event: EngineEvent) {
        switch event.kind {
        case .syncStart:
            if online {
                syncStatus = .syncing
                syncProgressText = nil
            }
        case .syncProgress:
            guard let completed = event.completedCount,
                  let total = event.totalCount,
                  completed >= 0,
                  total > 0,
                  completed <= total
            else { break }
            if online {
                syncStatus = .syncing
                syncProgressText = "Syncing \(completed)/\(total)"
            }
        case .syncCompleted:
            if online { syncStatus = .idle }
            syncProgressText = nil
        case .actionRejected:
            // The persisted row is already rolled back; drop the in-memory overlay so the
            // reconcile below can show it.
            if event.rejectedActionKind != .send, let threadID = event.threadID {
                dropOptimisticOverlay(for: threadID)
            }
        case .syncError:
            if online { syncStatus = .syncError("Sync failed") }
            syncProgressText = nil
        case .newMail, .emailUpdated, .emailUnsnoozed, .reauthRequired,
             .draftDurabilityDegraded, .draftDurabilityRecovered:
            break
        }
    }

    @MainActor
    private func reconcileMailbox(for event: EngineEvent) {
        let canReconcileDirtyThreads: Bool
        switch event.kind {
        case .emailUpdated, .actionRejected:
            if let threadID = event.threadID {
                if !eventReloadRequiresFullPage {
                    pendingEventThreadIDs.insert(threadID)
                    if pendingEventThreadIDs.count > Self.threadPageSize * 2 {
                        pendingEventThreadIDs.removeAll()
                        eventReloadRequiresFullPage = true
                    }
                }
                canReconcileDirtyThreads = true
            } else {
                canReconcileDirtyThreads = false
            }
        case .syncCompleted:
            canReconcileDirtyThreads = !pendingEventThreadIDs.isEmpty
        case .emailUnsnoozed:
            // Snoozed membership is persisted separately from Gmail labels and
            // isn't represented in MailThread, so this transition needs the
            // authoritative mailbox predicates.
            canReconcileDirtyThreads = false
        case .syncStart, .syncProgress, .syncError, .newMail, .reauthRequired,
             .draftDurabilityDegraded, .draftDurabilityRecovered:
            canReconcileDirtyThreads = false
        }
        if event.kind == .emailUpdated,
           let threadID = event.threadID {
            if threadID == openedThreadID {
                // A forced refresh bypasses this cache, but keeps it as the
                // last known document if the local/remote read is transiently
                // unavailable.
                loadMessages(for: threadID, force: true)
            } else {
                removeCachedMessages(for: threadID)
            }
        }
        scheduleDebouncedReload(requiresFullPage: !canReconcileDirtyThreads)
    }

    /// Keep one read in flight. Later changes join this turn or the next
    /// one, so a continuous stream can never postpone an existing refresh.
    @MainActor
    func scheduleDebouncedReload(requiresFullPage: Bool = true) {
        eventReloadRequiresFullPage = eventReloadRequiresFullPage || requiresFullPage
        guard reloadTask == nil else { return }
        let debounce = reloadDebounce
        reloadTask = Task { @MainActor [weak self] in
            if debounce > 0 {
                do { try await Task.sleep(for: .seconds(debounce)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            await self.publishMailboxChanges()
            guard !Task.isCancelled else { return }
            self.reloadTask = nil
            if self.eventReloadRequiresFullPage || !self.pendingEventThreadIDs.isEmpty {
                self.scheduleDebouncedReload(requiresFullPage: false)
            }
        }
    }

    @MainActor
    private func publishMailboxChanges() async {
        let dirty = pendingEventThreadIDs
        let reload = eventReloadRequiresFullPage || dirty.isEmpty
        pendingEventThreadIDs.removeAll()
        eventReloadRequiresFullPage = false
        if !reload, await reconcileDirtyThreads(dirty) {
            if !Task.isCancelled { await refreshUnreadInboxCount() }
            return
        }
        guard !Task.isCancelled else { return }
        if mailbox != .inbox || selectedUserLabelID != nil { await refreshUnreadInboxCount() }
        if !Task.isCancelled { await load(force: true) }
    }

    /// Applies one account-scoped projection delta to every warm bounded window.
    /// Returns false when the engine cannot provide a trustworthy batch so the
    /// caller can fall back to the existing full-page refresh.
    @MainActor
    private func reconcileDirtyThreads(_ threadIDs: Set<MailThread.ID>) async -> Bool {
        guard let accountID = visibleAccountID else { return false }
        let generation = cacheGeneration
        let rows: [MailThread]
        do {
            rows = try await engine.threads(ids: threadIDs.sorted(), accountID: accountID)
        } catch {
            return false
        }
        guard visibleAccountID == accountID, cacheGeneration == generation else { return true }

        let rowsByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        for threadID in threadIDs {
            applyDirtyThreadProjection(rowsByID[threadID], threadID: threadID)
        }
        if let current = threadCache[currentThreadCacheKey] {
            applyThreads(current)
        }
        return true
    }

    /// Replaces, inserts, or removes one thread without publishing unchanged rows.
    @MainActor
    private func applyDirtyThreadProjection(
        _ projection: MailThread?,
        threadID: MailThread.ID
    ) {
        for key in Array(threadCache.keys) {
            guard var cached = threadCache[key] else { continue }
            let previousIndex = cached.firstIndex(where: { $0.id == threadID })
            let pendingInsertion = pendingInsertedThreads[key]?[threadID]
            let candidate = pendingInsertion ?? projection
            let isPendingRemoval = pendingRemovedThreadIDs[key]?.contains(threadID) == true
            let belongs = candidate.map {
                !isPendingRemoval && thread($0, belongsInCacheKey: key, wasPresent: previousIndex != nil)
            } ?? false

            if let previousIndex {
                if belongs, let candidate {
                    guard cached[previousIndex] != candidate else { continue }
                    cached[previousIndex] = candidate
                    cached = Self.sortedMailboxThreads(cached)
                } else {
                    cached.remove(at: previousIndex)
                }
            } else if belongs,
                      let candidate,
                      threadWindowStates[key]?.hasNewer != true {
                let previousCount = cached.count
                cached.append(candidate)
                cached = Self.sortedMailboxThreads(cached)
                if threadWindowStates[key]?.hasOlder == true,
                   cached.count > previousCount {
                    cached.removeLast(cached.count - previousCount)
                } else if cached.count > Self.threadWindowLimit {
                    cached.removeLast(cached.count - Self.threadWindowLimit)
                }
            } else {
                continue
            }
            threadCache[key] = cached
        }
    }

    /// Determines membership using projection fields. Snooze state lives in a
    /// separate entity, so a dirty row can only stay in an already-warm Snoozed
    /// window; explicit unsnooze events take the full-refresh path above.
    func thread(_ thread: MailThread, belongsInCacheKey key: String, wasPresent: Bool) -> Bool {
        if key.hasPrefix("label:") {
            return thread.labelIDs.contains(String(key.dropFirst("label:".count)))
        }
        guard let mailbox = Mailbox(rawValue: key) else { return wasPresent }
        let labels = Set(thread.labelIDs)
        // Preview/test engines may omit raw Gmail labels from an otherwise
        // valid existing projection. They can update a warm row but cannot
        // prove membership for a newly inserted one.
        if labels.isEmpty { return wasPresent }
        return switch mailbox {
        case .inbox:
            labels.contains("INBOX") && !labels.contains("SPAM") && !labels.contains("TRASH")
        case .snoozed:
            wasPresent
        case .sent:
            labels.contains("SENT")
        case .starred:
            thread.isStarred || labels.contains("STARRED")
        case .allMail:
            !labels.contains("SPAM")
                && !labels.contains("TRASH")
        case .drafts:
            labels.contains("DRAFT")
        case .spam:
            labels.contains("SPAM")
        case .trash:
            labels.contains("TRASH")
        }
    }

    @MainActor
    func handleNetworkPath(_ path: NetworkPathState) {
        networkPath = path
        handleReachability(isOnline: path.isOnline)
    }

    @MainActor
    func handleReachability(isOnline: Bool) {
        networkPath = NetworkPathState(
            isOnline: isOnline,
            isExpensive: networkPath.isExpensive,
            isConstrained: networkPath.isConstrained
        )
        guard online != isOnline else { return }
        online = isOnline
        syncStatus = isOnline ? .idle : .offline
        Task { [engine] in await engine.updateMailConnectivity(online: isOnline, sleeping: nil) }
        if isOnline {
            queuedActionCount = 0
        } else {
            Task { @MainActor in await refreshQueuedActionCount() }
        }
    }

    @MainActor
    func refreshQueuedActionCount() async {
        guard syncStatus == .offline, let accountID = visibleAccountID else {
            queuedActionCount = 0
            return
        }
        do {
            let count = try await engine.pendingActionCount(accountID: accountID)
            guard syncStatus == .offline, visibleAccountID == accountID else { return }
            queuedActionCount = max(0, count)
        } catch {
            AppLog.sync.error(
                "offline queue count failed: \(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }
}
