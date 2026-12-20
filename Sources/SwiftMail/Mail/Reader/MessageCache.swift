// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    func cachedMessages(for threadID: MailThread.ID) -> [MailMessage]? {
        guard let messages = messageCache[threadID] else { return nil }
        touchMessageCache(threadID)
        return messages
    }

    func storeCachedMessages(
        _ messages: [MailMessage],
        retainedCost: Int,
        requiresRefresh: Bool,
        for threadID: MailThread.ID
    ) {
        messageCacheTotalCost -= messageCacheCosts[threadID] ?? 0
        messageCache[threadID] = messages
        messageCacheCosts[threadID] = retainedCost
        messageCacheTotalCost += retainedCost
        if requiresRefresh {
            staleMessageCacheThreadIDs.insert(threadID)
        } else {
            staleMessageCacheThreadIDs.remove(threadID)
        }
        touchMessageCache(threadID)
        trimMessageCacheIfNeeded()
    }

    func removeCachedMessages(for threadID: MailThread.ID) {
        let removed = messageCache.removeValue(forKey: threadID) ?? []
        messageCacheTotalCost -= messageCacheCosts.removeValue(forKey: threadID) ?? 0
        messageCacheAccessOrder.removeAll { $0 == threadID }
        staleMessageCacheThreadIDs.remove(threadID)
        for message in removed {
            messageAttachmentCache.removeValue(forKey: message.id)
        }
    }

    private func touchMessageCache(_ threadID: MailThread.ID) {
        messageCacheAccessOrder.removeAll { $0 == threadID }
        messageCacheAccessOrder.append(threadID)
    }

    private func trimMessageCacheIfNeeded(
        countLimit requestedCountLimit: Int? = nil,
        costLimit requestedCostLimit: Int? = nil
    ) {
        let countLimit = requestedCountLimit ?? Self.messageCacheLimit
        let costLimit = requestedCostLimit ?? Self.messageCacheCostLimit
        while messageCache.count > countLimit || messageCacheTotalCost > costLimit {
            guard let index = messageCacheAccessOrder.firstIndex(where: { candidateID in
                candidateID != openedThreadID
                    && !readingPaneReads.keys.contains(where: { $0.threadID == candidateID })
                    && !localReadingPaneReads.keys.contains(where: { $0.threadID == candidateID })
            }) else { return }
            removeCachedMessages(for: messageCacheAccessOrder[index])
        }
    }

    private func cancelSpeculativeReads() {
        for key in mailboxPageReads.compactMap({
            $0.value.intent == .speculative ? $0.key : nil
        }) {
            mailboxPageReads.removeValue(forKey: key)?.task.cancel()
        }
        for key in readingPaneReads.compactMap({
            $0.value.intent == .speculative ? $0.key : nil
        }) {
            readingPaneReads.removeValue(forKey: key)?.task.cancel()
        }
        for key in localReadingPaneReads.compactMap({
            $0.value.intent == .speculative ? $0.key : nil
        }) {
            localReadingPaneReads.removeValue(forKey: key)?.task.cancel()
        }
    }

    /// Releases speculative reading-pane state while retaining the document
    /// currently under the user's eyes. All discarded data is reconstructible
    /// from the local persistence layer.
    @MainActor
    func handleMemoryPressure(_ level: MemoryPressureLevel) {
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        cancelSpeculativeReads()
        parkedAccountCaches.removeAll()
        let activeKey = currentThreadCacheKey
        threadCache = threadCache.filter { $0.key == activeKey }
        threadWindowStates = threadWindowStates.filter { $0.key == activeKey }
        if level == .warning {
            trimMessageCacheIfNeeded(
                countLimit: Self.warningMessageCacheLimit,
                costLimit: Self.warningMessageCacheCostLimit
            )
            return
        }
        let limit = level == .critical ? 1 : 16
        var retained: [MailThread.ID] = []
        if let openedThreadID, messageCache[openedThreadID] != nil {
            retained.append(openedThreadID)
        }
        for threadID in messageCacheAccessOrder.reversed()
        where retained.count < limit && !retained.contains(threadID) {
            retained.append(threadID)
        }
        let retainedIDs = Set(retained)
        for threadID in Array(messageCache.keys) where !retainedIDs.contains(threadID) {
            removeCachedMessages(for: threadID)
        }
    }

    /// Stops look-ahead immediately when macOS reports that all app windows are
    /// occluded. Warm state stays intact for an instant return to the app.
    @MainActor
    func handleApplicationVisibility(_ isVisible: Bool) {
        guard !isVisible else { return }
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        cancelSpeculativeReads()
    }

#if DEBUG
    var debugCachedMessageThreadIDs: Set<MailThread.ID> { Set(messageCache.keys) }
    var debugCachedMessageCost: Int { messageCacheTotalCost }
    var debugHasViewportPrefetchTask: Bool { viewportPrefetchTask != nil }
#endif
}
