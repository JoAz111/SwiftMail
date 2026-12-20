// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Starts one serialized adjacent-page task without blocking the scroll callback.
    ///
    /// - Parameter edge: Chronological edge that is nearing the viewport.
    @MainActor
    func requestAdjacentThreadPage(at edge: ThreadWindowLoadEdge) {
        let key = currentThreadCacheKey
        guard var state = threadWindowStates[key],
              !state.loadingNewer,
              !state.loadingOlder
        else { return }
        switch edge {
        case .newer:
            guard state.hasNewer else { return }
            state.loadingNewer = true
        case .older:
            guard state.hasOlder else { return }
            state.loadingOlder = true
        }
        threadWindowStates[key] = state
        Task { @MainActor [weak self] in
            await self?.loadAdjacentThreadPage(at: edge, cacheKey: key)
        }
    }

    /// Loads and merges one keyset page surrounding the current bounded window.
    ///
    /// Results are rejected if account, list, generation, or cursor ownership
    /// changes while Core Data is reading. The merge is published before any
    /// optional offscreen trim so newly reached rows are immediately available.
    ///
    /// - Parameters:
    ///   - edge: Chronological edge to load.
    ///   - cacheKey: Cache identity captured when the request began.
    @MainActor
    private func loadAdjacentThreadPage(
        at edge: ThreadWindowLoadEdge,
        cacheKey: String
    ) async {
        let generation = cacheGeneration
        let accountID = visibleAccountID
        let mailboxToLoad = mailbox
        let labelIDToLoad = selectedUserLabelID
        guard cacheKey == currentThreadCacheKey,
              let cached = threadCache[cacheKey],
              let boundaryThread = edge == .newer ? cached.first : cached.last
        else {
            clearThreadPageLoadingFlag(at: edge, cacheKey: cacheKey)
            return
        }
        let boundaryID = boundaryThread.id
        let direction: MailThreadPageDirection = edge == .newer
            ? .newer(than: MailThreadCursor(thread: boundaryThread))
            : .older(than: MailThreadCursor(thread: boundaryThread))

        await waitForEngineAccount()
        do {
            let page: MailThreadPage
            if let labelIDToLoad, let accountID {
                page = try await engine.threadPage(
                    labelID: labelIDToLoad, accountID: accountID, direction: direction,
                    limit: Self.threadPageSize
                )
            } else if labelIDToLoad == nil {
                page = try await engine.threadPage(
                    in: mailboxToLoad,
                    direction: direction,
                    limit: Self.threadPageSize
                )
            } else {
                page = MailThreadPage(threads: [], hasMore: false)
            }

            guard cacheGeneration == generation,
                  visibleAccountID == accountID,
                  mailbox == mailboxToLoad,
                  selectedUserLabelID == labelIDToLoad,
                  currentThreadCacheKey == cacheKey,
                  threadCache[cacheKey]?.contains(where: { $0.id == boundaryID }) == true
            else {
                clearThreadPageLoadingFlag(at: edge, cacheKey: cacheKey)
                return
            }

            let pageThreads = labelIDToLoad == nil
                ? visibleThreads(page.threads, in: mailboxToLoad)
                : page.threads
            mergeAdjacent(pageThreads, into: cacheKey, edge: edge, hasMore: page.hasMore)
            await prefetchMessages(for: pageThreads)
        } catch {
            clearThreadPageLoadingFlag(at: edge, cacheKey: cacheKey)
        }
    }

    /// Releases one in-flight marker after a rejected or failed page read.
    ///
    /// - Parameters:
    ///   - edge: Edge whose task completed without publishing.
    ///   - cacheKey: Cache identity owned by that task.
    @MainActor
    private func clearThreadPageLoadingFlag(
        at edge: ThreadWindowLoadEdge,
        cacheKey: String
    ) {
        guard var state = threadWindowStates[cacheKey] else { return }
        switch edge {
        case .newer: state.loadingNewer = false
        case .older: state.loadingOlder = false
        }
        threadWindowStates[cacheKey] = state
    }

    /// Removes one offscreen edge after an expanded window exceeds three pages.
    ///
    /// The visible and opened documents are protected. If the candidate edge is
    /// still visible, trimming remains pending until a later visibility update.
    @MainActor
    func settleCurrentThreadWindowIfPossible() {
        let key = currentThreadCacheKey
        guard threadListScrollIsIdle,
              var state = threadWindowStates[key],
              let trimEdge = state.pendingTrimEdge,
              var cached = threadCache[key],
              cached.count > Self.threadWindowLimit
        else { return }
        let trimCount = cached.count - Self.threadWindowLimit
        let candidateRange: ArraySlice<MailThread>
        switch trimEdge {
        case .newer:
            candidateRange = cached.prefix(trimCount)
        case .older:
            candidateRange = cached.suffix(trimCount)
        }
        let candidates = Array(candidateRange)
        guard candidates.allSatisfy({ !visibleThreadListIDs.contains($0.id) }) else { return }

        if let openedThreadID,
           openedExternalThread == nil,
           let opened = candidates.first(where: { $0.id == openedThreadID }) {
            openedExternalThread = opened
        }
        switch trimEdge {
        case .newer:
            cached.removeFirst(trimCount)
            state.hasNewer = true
        case .older:
            cached.removeLast(trimCount)
            state.hasOlder = true
        }
        state.pendingTrimEdge = nil
        threadCache[key] = cached
        threadWindowStates[key] = state
        applyThreads(cached)
    }

    /// Merges pages by immutable thread ID and restores canonical mailbox order.
    ///
    /// - Parameters:
    ///   - first: Existing or freshly fetched page.
    ///   - second: Adjacent or retained page whose duplicate values take precedence.
    /// - Returns: Deduplicated newest-to-oldest rows.
    static func mergingThreadPages(
        _ first: [MailThread],
        _ second: [MailThread]
    ) -> [MailThread] {
        var rowsByID = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0) })
        rowsByID.merge(second.map { ($0.id, $0) }) { _, newerValue in newerValue }
        return sortedMailboxThreads(Array(rowsByID.values))
    }

    /// Publishes an exact unread Inbox count only when its value changes.
    ///
    /// - Parameter count: Complete Inbox unread count, never a window subtotal.
    func setUnreadInboxCount(_ count: Int) {
        unreadInboxCount = max(0, count)
        publishUnreadInboxCountIfChanged()
    }

    func checkMail() async {
        guard !isTutorialMode else { return }
        await engine.requestReconnectSync()
        await load(force: true)
    }

    /// Refreshes the exact Inbox badge independently from bounded thread rows.
    @MainActor
    func refreshUnreadInboxCount() async {
        await waitForEngineAccount()
        let generation = cacheGeneration
        let accountID = visibleAccountID
        guard let count = try? await engine.unreadThreadCount(in: .inbox),
              cacheGeneration == generation,
              visibleAccountID == accountID
        else { return }
        setUnreadInboxCount(count)
    }

    @MainActor
    private func mergeAdjacent(
        _ pageThreads: [MailThread], into cacheKey: String, edge: ThreadWindowLoadEdge, hasMore: Bool
    ) {
        let merged = Self.mergingThreadPages(threadCache[cacheKey] ?? [], pageThreads)
        threadCache[cacheKey] = merged
        var state = threadWindowStates[cacheKey] ?? ThreadWindowState(hasNewer: false, hasOlder: false)
        switch edge {
        case .newer:
            state.loadingNewer = false
            state.hasNewer = hasMore
            if merged.count > Self.threadWindowLimit {
                state.pendingTrimEdge = .older
            }
        case .older:
            state.loadingOlder = false
            state.hasOlder = hasMore
            if merged.count > Self.threadWindowLimit {
                state.pendingTrimEdge = .newer
            }
        }
        threadWindowStates[cacheKey] = state
        applyThreads(merged)
        settleCurrentThreadWindowIfPossible()
    }
}
