// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Removes one row synchronously and records a tombstone for page refreshes.
    ///
    /// - Parameter threadID: Immutable thread ID leaving the current projection.
    /// - Returns: The removed ID, or `nil` when the row was absent.
    func removeThread(_ threadID: MailThread.ID) -> MailThread.ID? {
        guard let index = threads.firstIndex(where: { $0.id == threadID })
        else { return nil }
        let removedThreadID = threadID
        let removedThread = threads[index]
        let cacheKey = currentThreadCacheKey
        if selectedUserLabelID == nil {
            pendingRemovedThreadIDs[cacheKey, default: []].insert(removedThreadID)
        }
        let oldPosition = selectedThreadID == removedThreadID
            ? presentedThreadIDs.firstIndex(of: removedThreadID) : nil
        threads.remove(at: index)
        threadCache[cacheKey] = threads
        if selectedThreadID == removedThreadID {
            let remaining = presentedThreadIDs
            selectedThreadID = remaining[safe: min(oldPosition ?? index, remaining.count - 1)]
        }
        if openedThreadID == removedThreadID {
            if let nextThread = selectedThread {
                presentOpenedThread(nextThread, updateSelection: false)
            } else {
                clearOpenedThread()
            }
        }
        hideReplyCard()
        if mailbox == .inbox && threads.isEmpty {
            justHitInboxZero = true
        }
        if cacheKey == Mailbox.inbox.id, removedThread.isUnread {
            setUnreadInboxCount(unreadInboxCount - 1)
        }
        return removedThreadID
    }

    func showReplyCard(mode: ReplyMode, targetMessageID: MailMessage.ID? = nil) {
        guard openedThread != nil else { return }
        if let targetMessageID,
           !openedMessages.contains(where: { $0.id == targetMessageID && !$0.isDraft }) {
            return
        }
        replyMode = mode
        replyTargetMessageID = targetMessageID
        isReplyCardVisible = true
    }

    func hideReplyCard() {
        replyMode = nil
        replyTargetMessageID = nil
        isReplyCardVisible = false
    }

    func retainCollapsedReplyDraft(_ draft: CollapsedReplyDraft) {
        // One target owns one visible continuation. Switching Reply/Reply All
        // replaces that target's marker instead of stacking ambiguous drafts.
        collapsedReplyDrafts = collapsedReplyDrafts.filter { _, existing in
            existing.accountID != draft.accountID
                || existing.threadID != draft.threadID
                || existing.targetMessageID != draft.targetMessageID
        }
        collapsedReplyDrafts[draft.slot] = draft
    }

    /// Rebuilds the small UI marker from an engine-owned draft after the
    /// conversation is reopened. The persisted reply header is the authority
    /// for which immutable message owns the continuation.
    @discardableResult
    func retainPersistedCollapsedReplyDraft(
        _ draft: DraftRecord,
        accountID: Account.ID,
        messages: [MailMessage]
    ) -> Bool {
        guard draft.mode != .compose,
              let threadID = draft.threadID,
              let replyToRFCMessageID = draft.replyToRFCMessageID,
              let target = messages.last(where: { message in
                  !message.isDraft && (
                      message.rfcMessageID == replyToRFCMessageID
                          || message.gmailMessageID == replyToRFCMessageID
                          || message.id == replyToRFCMessageID
                  )
              })
        else { return false }
        let recipient = draft.to.first ?? draft.cc.first ?? ""
        let preview = MailPlainTextAlternative.make(from: draft.bodyHTML)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let slot = DraftEditorSlot.reply(
            threadID: threadID,
            mode: draft.mode,
            targetMessageID: target.id
        )
        retainCollapsedReplyDraft(CollapsedReplyDraft(
            accountID: accountID,
            draftID: draft.draftID,
            slot: slot,
            threadID: threadID,
            targetMessageID: target.id,
            mode: draft.mode,
            recipientSummary: recipient,
            preview: String(preview.prefix(120))
        ))
        return true
    }

    func removeCollapsedReplyDraft(slot: DraftEditorSlot) {
        collapsedReplyDrafts.removeValue(forKey: slot)
    }

    func collapsedReplyDrafts(threadID: MailThread.ID) -> [CollapsedReplyDraft] {
        collapsedReplyDrafts.values
            .filter {
                $0.accountID == visibleAccountID
                    && $0.threadID == threadID
            }
            .sorted {
                if $0.targetMessageID != $1.targetMessageID {
                    return $0.targetMessageID < $1.targetMessageID
                }
                return $0.draftID < $1.draftID
            }
    }

    func collapsedReplyDraft(
        threadID: MailThread.ID,
        targetMessageID: MailMessage.ID
    ) -> CollapsedReplyDraft? {
        collapsedReplyDrafts(threadID: threadID).first {
            $0.targetMessageID == targetMessageID
        }
    }

    /// Live reply context for the visible card — recomputes as the opened
    /// thread's messages finish loading, so recipients are always current.
    var replyContext: ReplyContext? {
        replyContext(ownEmails: activeAccountEmail.map { [$0] } ?? [])
    }

    func replyContext(ownEmails: [String]) -> ReplyContext? {
        guard let replyMode, let openedThread else { return nil }
        let targetMessage: MailMessage?
        if let replyTargetMessageID {
            guard let resolved = openedMessages.first(where: { $0.id == replyTargetMessageID })
            else { return nil }
            targetMessage = resolved
        } else {
            targetMessage = nil
        }
        let allOwnEmails = ownEmails + (activeAccountEmail.map { [$0] } ?? [])
        return ReplyBuilder.make(
            mode: replyMode,
            thread: openedThread,
            messages: openedMessages,
            targetMessage: targetMessage,
            ownEmails: allOwnEmails
        )
    }
}
