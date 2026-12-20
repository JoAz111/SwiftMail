// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Fetch the opened thread's real message bodies from the backend, then
    /// each message's attachments for the reading pane's attachment bar.
    func loadMessages(for threadID: String, force: Bool = false) {
        openedThreadLoadToken &+= 1
        let account = visibleAccountID
        let loadToken = openedThreadLoadToken
        let cached = force ? nil : cachedMessages(for: threadID)
        let pendingConfirmationIDs: Set<UUID> = Set(pendingSends.compactMap { pending in
            guard pending.phase == .awaitingConfirmation,
                  pending.accountID == visibleAccountID,
                  pending.email.threadID == threadID
            else { return nil }
            return pending.id
        })
        Task { @MainActor in
            await self.waitForEngineAccount()
            guard visibleAccountID == account, openedThreadLoadToken == loadToken,
                  openedThreadID == threadID else { return }
            let payload: ReadingPanePayload
            do {
                payload = try await conversationPayload(threadID, cached: cached, force: force)
            } catch {
                // Keep the cached document and visible frames on failure.
                if visibleAccountID == account, openedThreadID == threadID, openedThreadLoadToken == loadToken {
                    openedLoadFailed = true
                }
                return
            }
            let snapshot = payload.snapshot
            let fetched = snapshot.messages
            // Drop the result if the user has since opened a different thread.
            guard visibleAccountID == account, openedThreadID == threadID,
                  openedThreadLoadToken == loadToken else { return }
            openedLoadFailed = fetched.isEmpty && !snapshot.requiresContentRefresh
            storeCachedMessages(
                fetched, retainedCost: payload.retainedCost,
                requiresRefresh: snapshot.requiresContentRefresh, for: threadID
            )
            if openedMessages != fetched {
                openedMessages = fetched
            }
            if let accountID = visibleAccountID {
                rehydrateCollapsedReplyDraft(
                    threadID: threadID, accountID: accountID, messages: fetched, loadToken: loadToken
                )
            }
            var attachmentsByMessageID: [String: [MessageAttachment]] = [:]
            for message in fetched {
                let items = snapshot.attachmentsByMessageID[message.id] ?? []
                guard openedThreadID == threadID,
                      openedThreadLoadToken == loadToken else { return }
                messageAttachmentCache[message.id] = items
                if !items.isEmpty {
                    attachmentsByMessageID[message.id] = items
                }
            }
            guard openedThreadID == threadID,
                  openedThreadLoadToken == loadToken else { return }
            openedAttachments = attachmentsByMessageID
            if !pendingConfirmationIDs.isEmpty {
                pendingSends.removeAll { pendingConfirmationIDs.contains($0.id) }
            }
            if snapshot.requiresContentRefresh, !force {
                loadMessages(for: threadID, force: true)
            }
        }
    }

    /// The reading pane never waits on draft lookup. Once the cached message
    /// document is visible, this one existing engine query restores the newest
    /// durable continuation without an N-per-message scan.
    private func rehydrateCollapsedReplyDraft(
        threadID: MailThread.ID,
        accountID: Account.ID,
        messages: [MailMessage],
        loadToken: UInt64
    ) {
        guard collapsedReplyDrafts(threadID: threadID).isEmpty else { return }
        Task { @MainActor in
            guard let draft = try? await engine.draft(
                threadID: threadID,
                accountID: accountID
            ),
                  openedThreadID == threadID,
                  openedThreadLoadToken == loadToken,
                  visibleAccountID == accountID,
                  collapsedReplyDrafts(threadID: threadID).isEmpty
            else { return }
            retainPersistedCollapsedReplyDraft(
                draft,
                accountID: accountID,
                messages: messages
            )
        }
    }

    func inlineImageResources(
        for messages: [MailMessage],
        accountID: Account.ID
    ) -> [String: [String: EmailInlineImageResource]] {
        Dictionary(uniqueKeysWithValues: messages.compactMap { message in
            var resources: [String: EmailInlineImageResource] = [:]
            for attachment in messageAttachmentCache[message.id] ?? [] {
                guard let contentID = attachment.contentID,
                      let resource = EmailInlineImageResource(
                          accountID: accountID,
                          attachment: attachment
                      )
                else { continue }
                resources[contentID] = resource
            }
            return resources.isEmpty ? nil : (message.id, resources)
        })
    }

    @MainActor
    private func conversationPayload(
        _ threadID: String, cached: [MailMessage]?, force: Bool
    ) async throws -> ReadingPanePayload {
        if let cached,
           cached.allSatisfy({ messageAttachmentCache[$0.id] != nil }) {
            return ReadingPanePayload(
                snapshot: ReadingPaneSnapshot(
                    messages: cached,
                    attachmentsByMessageID: Dictionary(uniqueKeysWithValues: cached.map {
                        ($0.id, messageAttachmentCache[$0.id] ?? [])
                    }),
                    requiresContentRefresh: staleMessageCacheThreadIDs.contains(threadID)
                ),
                retainedCost: messageCacheCosts[threadID] ?? 0
            )
        }
        ZenSignposts.openPersistenceStarted()
        defer { ZenSignposts.openPersistenceCompleted() }
        if !force { return try await readingPane(for: threadID, intent: .demand) }
        let snapshot = try await engine.readingPane(threadID: threadID)
        return await Task.detached(priority: .utility) {
            ReadingPanePayload(snapshot: snapshot, retainedCost: RetainedByteCost.readingPane(snapshot))
        }.value
    }
}
