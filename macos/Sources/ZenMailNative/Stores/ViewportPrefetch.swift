// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Warms every system mailbox from the local engine without changing the
    /// visible selection. Sidebar navigation can then swap projections
    /// synchronously instead of showing an empty pane while Core Data reads.
    @MainActor
    func prefetchMailboxes() async {
        let generation = cacheGeneration
        let accountID = visibleAccountID
        let mailboxes = [Mailbox.inbox, .sent].filter {
            threadCache[$0.id] == nil && !loadingMailboxes.contains($0.id)
        }
        guard !mailboxes.isEmpty else { return }

        await withTaskGroup(of: PrefetchedMailbox?.self) { group in
            for mailbox in mailboxes {
                group.addTask { @MainActor [weak self] in
                    guard let self,
                          let page = try? await self.mailboxPage(
                              for: mailbox,
                              intent: .speculative
                          )
                    else { return nil }
                    return PrefetchedMailbox(mailbox: mailbox, page: page)
                }
            }

            for await result in group {
                guard let result,
                      !result.page.threads.isEmpty,
                      cacheGeneration == generation,
                      visibleAccountID == accountID,
                      threadCache[result.mailbox.id] == nil
                else { continue }
                let loaded = visibleThreads(result.page.threads, in: result.mailbox)
                threadCache[result.mailbox.id] = loaded
                threadWindowStates[result.mailbox.id] = ThreadWindowState(
                    hasNewer: false,
                    hasOlder: result.page.hasMore
                )
                if selectedUserLabelID == nil, mailbox == result.mailbox {
                    applyThreads(loaded)
                }
                if result.mailbox == .inbox {
                    if result.page.hasMore || engine.unreadThreadCountIsAuthoritative {
                        await refreshUnreadInboxCount()
                    } else {
                        setUnreadInboxCount(loaded.lazy.filter(\.isUnread).count)
                    }
                }
            }
        }
    }

    /// Updates paging from the IDs SwiftUI reports as actually visible.
    ///
    /// The store starts an adjacent local-cache read before the viewport reaches
    /// an edge. Calls are idempotent while a page is already in flight.
    ///
    /// - Parameter visibleThreadIDs: Thread scroll targets intersecting the viewport.
    @MainActor
    @discardableResult
    func threadListViewportChanged(visibleThreadIDs: Set<MailThread.ID>) -> [MailThread] {
        visibleThreadListIDs = visibleThreadIDs
        guard !visibleThreadIDs.isEmpty,
              let cached = threadCache[currentThreadCacheKey],
              !cached.isEmpty
        else {
            settleCurrentThreadWindowIfPossible()
            return []
        }

        let visibleIndexes = visibleThreadIDs.compactMap { threadIndexByID[$0] }
        guard let firstVisibleIndex = visibleIndexes.min(),
              let lastVisibleIndex = visibleIndexes.max()
        else { return [] }

        if firstVisibleIndex <= Self.threadPagePrefetchThreshold {
            requestAdjacentThreadPage(at: .newer)
        }
        // A sparse category can end well before the last unfiltered row.
        let atCategoryEnd = mailbox == .inbox && selectedUserLabelID == nil
            && !threadListProjection.tabs.isEmpty
            && presentedThreadIDs.last.map(visibleThreadIDs.contains) == true
        if cached.count - 1 - lastVisibleIndex <= Self.threadPagePrefetchThreshold
            || (atCategoryEnd && cached.count <= Self.threadWindowLimit) {
            requestAdjacentThreadPage(at: .older)
        }
        settleCurrentThreadWindowIfPossible()
        return Self.viewportPrefetchThreads(
            in: cached,
            visibleIndexes: visibleIndexes.sorted(),
            direction: threadListScrollDirection
        )
    }

    /// Prioritizes rows already onscreen, followed by their immediate
    /// neighbors. The bounded consumer limit prevents a fast scroll from
    /// turning historical metadata hydration back into an archive crawl.
    private static func viewportPrefetchThreads(
        in threads: [MailThread],
        visibleIndexes: [Int],
        direction: ThreadScrollDirection
    ) -> [MailThread] {
        guard let first = visibleIndexes.first, let last = visibleIndexes.last else { return [] }
        var indexes = visibleIndexes
        indexes.reserveCapacity(
            visibleIndexes.count + messagePrefetchLimit + reverseMessagePrefetchLimit
        )

        switch direction {
        case .older:
            for distance in 1...messagePrefetchLimit {
                let index = last + distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
            for distance in 1...reverseMessagePrefetchLimit {
                let index = first - distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
        case .newer:
            for distance in 1...messagePrefetchLimit {
                let index = first - distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
            for distance in 1...reverseMessagePrefetchLimit {
                let index = last + distance
                if threads.indices.contains(index) { indexes.append(index) }
            }
        }
        var seen: Set<Int> = []
        return indexes.compactMap { index in
            guard threads.indices.contains(index), seen.insert(index).inserted else { return nil }
            return threads[index]
        }
    }

    /// Warms the exact visible neighborhood without publishing task state back
    /// into SwiftUI during trackpad momentum. Repeated visibility reports for
    /// the same rows collapse into one bounded task.
    @MainActor
    func prefetchThreadListViewport(_ candidates: [MailThread], darkMode: Bool, remoteImages: Bool = false) {
        guard ApplicationActivityState.shared.isVisible, !candidates.isEmpty else { return }
        let key = [
            visibleAccountID ?? "none",
            currentThreadCacheKey,
            darkMode ? "dark" : "light",
            remoteImages ? "remote" : "blocked",
            candidates.prefix(Self.documentPrefetchLimit).map(\.id).joined(separator: "|"),
        ].joined(separator: ":")
        guard key != viewportPrefetchKey else { return }
        viewportPrefetchKey = key
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prefetchMessages(for: candidates)
            guard !Task.isCancelled else { return }
            await self.prefetchRenderedDocuments(for: candidates, darkMode: darkMode, remoteImages: remoteImages)
        }
    }

    /// Records whether native scrolling is idle and settles deferred trimming.
    ///
    /// Fetching may overlap trackpad momentum; removing an offscreen page may
    /// not. Delaying that structural mutation prevents a visible content jump.
    ///
    /// - Parameters:
    ///   - isIdle: `true` only for SwiftUI's `.idle` scroll phase.
    ///   - velocityY: Native vertical scroll velocity. Positive values travel
    ///     toward older rows in the newest-first list.
    @MainActor
    func threadListScrollPhaseChanged(isIdle: Bool, velocityY: CGFloat? = nil) {
        threadListScrollIsIdle = isIdle
        if let velocityY, abs(velocityY) > 1 {
            threadListScrollDirection = velocityY > 0 ? .older : .newer
        }
        if isIdle {
            settleCurrentThreadWindowIfPossible()
        }
    }

    /// Requests another older page when a filtered Inbox category has no rows.
    ///
    /// Category filtering happens over the bounded Inbox window. This hook lets
    /// a sparse category advance one page at a time instead of incorrectly
    /// presenting an empty state while older cached Inbox rows remain.
    @MainActor
    func threadListNeedsRowsForEmptyProjection() {
        guard mailbox == .inbox, !threads.isEmpty else { return }
        requestAdjacentThreadPage(at: .older)
    }
}
