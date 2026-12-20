// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Warms message bodies for the rows closest to the viewport. Existing
    /// bodies are local reads; metadata-only historical rows may perform a
    /// bounded Gmail fetch. Speculation stops under low-power or thermal stress.
    @MainActor
    func prefetchMessages(for threads: [MailThread]) async {
        // Synthetic tutorial IDs must never reach Gmail.
        guard !isTutorialMode, ApplicationActivityState.shared.isVisible else { return }
        let processInfo = ProcessInfo.processInfo
        guard !processInfo.isLowPowerModeEnabled else { return }
        switch processInfo.thermalState {
        case .serious, .critical:
            return
        case .nominal, .fair:
            break
        @unknown default:
            return
        }
        let generation = cacheGeneration
        let accountID = visibleAccountID
        let jobs = prefetchJobs(for: threads)
        guard !jobs.isEmpty else { return }

        await withTaskGroup(of: PrefetchedMessages?.self) { group in
            var iterator = jobs.makeIterator()
            for _ in 0..<min(Self.messagePrefetchConcurrency, jobs.count) {
                guard let job = iterator.next() else { break }
                group.addTask { @MainActor [weak self] in
                    await self?.prefetchedMessages(for: job)
                }
            }

            while let result = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                if let result,
                   cacheGeneration == generation,
                   visibleAccountID == accountID,
                   messageCache[result.threadID] == nil {
                    storeCachedMessages(
                        result.payload.snapshot.messages,
                        retainedCost: result.payload.retainedCost,
                        requiresRefresh: result.payload.snapshot.requiresContentRefresh,
                        for: result.threadID
                    )
                    for (messageID, attachments) in result.payload.snapshot.attachmentsByMessageID {
                        messageAttachmentCache[messageID] = attachments
                    }
                    if openedThreadID == result.threadID {
                        openedMessages = result.payload.snapshot.messages
                        openedAttachments = result.payload.snapshot.attachmentsByMessageID.filter {
                            !$0.value.isEmpty
                        }
                    }
                }
                if let job = iterator.next() {
                    group.addTask { @MainActor [weak self] in
                        await self?.prefetchedMessages(for: job)
                    }
                }
            }
        }
    }

    @MainActor
    private func prefetchedMessages(
        for job: MessagePrefetchJob
    ) async -> PrefetchedMessages? {
        let payload: ReadingPanePayload?
        switch job.source {
        case .local:
            payload = try? await locallyAvailableReadingPane(for: job.threadID)
        case .remote:
            payload = try? await readingPane(
                for: job.threadID,
                intent: .speculative
            )
        }
        guard let payload else { return nil }
        return PrefetchedMessages(threadID: job.threadID, payload: payload)
    }

    /// Builds the warm reading-pane documents for the first visible rows after
    /// their local messages are cached. Rendering stays bounded and off-main;
    /// selecting one of these rows becomes a cache lookup instead of HTML work.
    @MainActor
    /// Only HTML is prepared here. WebKit loads images when the document is displayed.
    func prefetchRenderedDocuments(for threads: [MailThread], darkMode: Bool, remoteImages: Bool) async {
        guard ApplicationActivityState.shared.isVisible else { return }
        let processInfo = ProcessInfo.processInfo
        guard !processInfo.isLowPowerModeEnabled else { return }
        switch processInfo.thermalState {
        case .serious, .critical:
            return
        case .nominal, .fair:
            break
        @unknown default:
            return
        }
        guard let accountID = visibleAccountID else { return }
        let currentUserEmail = activeAccountEmail
        let inputs = threads.prefix(Self.documentPrefetchLimit).compactMap { thread -> (EmailDocumentRenderInput, EmailDocumentAssetKey)? in
            guard let messages = messageCache[thread.id], !messages.isEmpty else { return nil }
            return Self.prefetchedDocumentRequest(
                accountID: accountID,
                threadID: thread.id,
                messages: messages,
                attachmentsByMessageID: Dictionary(uniqueKeysWithValues: messages.compactMap { message in
                    messageAttachmentCache[message.id].map { (message.id, $0) }
                }),
                darkMode: darkMode,
                remoteImages: remoteImages,
                currentUserEmail: currentUserEmail
            )
        }
        guard !inputs.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            var iterator = inputs.makeIterator()
            for _ in 0..<min(Self.documentPrefetchConcurrency, inputs.count) {
                guard let (input, key) = iterator.next() else { break }
                group.addTask {
                    _ = await EmailDocumentRenderCache.shared.document(
                        for: input,
                        assetKey: key,
                        priority: .utility
                    )
                }
            }
            while await group.next() != nil {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                guard let (input, key) = iterator.next() else { continue }
                group.addTask {
                    _ = await EmailDocumentRenderCache.shared.document(
                        for: input,
                        assetKey: key,
                        priority: .utility
                    )
                }
            }
        }
    }

    /// The render input and cache key a prefetch warms for one thread. They
    /// must equal what the reading pane asks for when that thread opens, or
    /// the warm document is never hit.
    nonisolated static func prefetchedDocumentRequest(
        accountID: Account.ID,
        threadID: MailThread.ID,
        messages: [MailMessage],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]],
        darkMode: Bool,
        remoteImages: Bool = false,
        currentUserEmail: String?
    ) -> (EmailDocumentRenderInput, EmailDocumentAssetKey)? {
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID,
            revision: 0,
            accountID: accountID,
            messages: messages,
            fallbackHTML: "",
            attachmentsByMessageID: attachmentsByMessageID
        )
        guard let key = metadata.documentAssetKey(remoteImages: remoteImages, darkMode: darkMode) else {
            return nil
        }
        let input = metadata.documentRenderInput(
            remoteImages: remoteImages,
            darkMode: darkMode,
            currentUserEmail: currentUserEmail
        )
        return (input, key)
    }

    @MainActor
    private func prefetchJobs(for threads: [MailThread]) -> [MessagePrefetchJob] {
        var seen: Set<MailThread.ID> = []
        let threadIDs = threads.prefix(Self.messagePrefetchLimit).map(\.id).filter {
            seen.insert($0).inserted
                && messageCache[$0] == nil
        }
        let allowsRemoteHydration = networkPath.isOnline
            && !networkPath.isExpensive
            && !networkPath.isConstrained
        let remoteThreadIDs = allowsRemoteHydration
            ? Array(threadIDs.prefix(Self.remoteMessagePrefetchLimit))
            : []
        let localLimit = max(0, Self.localMessagePrefetchLimit - remoteThreadIDs.count)
        let localThreadIDs = Array(
            threadIDs
                .dropFirst(remoteThreadIDs.count)
                .prefix(localLimit)
        )
        return remoteThreadIDs.map {
            MessagePrefetchJob(threadID: $0, source: .remote)
        } + localThreadIDs.map {
            MessagePrefetchJob(threadID: $0, source: .local)
        }
    }
}
