// SPDX-License-Identifier: MIT
//
// Replays mailbox intents Gmail has not yet confirmed over Gmail's last confirmed labels. Sync
// writes only the confirmed labels; the visible thread labels are always this fold, so a stale or
// early snapshot can never visibly undo a user action ("rubber-banding").

import Foundation

/// One unconfirmed mailbox mutation expressed as a Gmail label delta.
struct MailboxLabelIntent: Equatable, Sendable {
    /// Messages the user acted on. `nil` means every message in the thread, matching Gmail's
    /// thread-level modify/trash calls; batch-modify actions keep the messages known at intent
    /// time so a reply that arrives later is not hidden by an older archive.
    let targetMessageIDs: Set<String>?
    let added: Set<String>
    let removed: Set<String>

    init(targetMessageIDs: Set<String>?, added: Set<String>, removed: Set<String>) {
        self.targetMessageIDs = targetMessageIDs
        self.added = added
        self.removed = removed
    }

    /// The intent a queued action represents, or `nil` for actions that change no labels.
    init?(kind: NativeActionKind, payload: NativeUserActionPayload) {
        guard let delta = kind.labelDelta(labelID: payload.labelID) else { return nil }
        self.init(
            targetMessageIDs: kind.mutatesWholeThread || payload.messageIDs.isEmpty ? nil : Set(payload.messageIDs),
            added: delta.added,
            removed: delta.removed
        )
    }
}

enum MailboxPredictor {
    /// Returns the thread's predicted label union from per-message confirmed labels.
    ///
    /// - Parameters:
    ///   - confirmedMessageLabels: Gmail's last confirmed labels keyed by Gmail message ID.
    ///   - intents: Unconfirmed intents in order; later intents win conflicting deltas.
    static func predictedLabels(
        confirmedMessageLabels: [String: Set<String>],
        intents: [MailboxLabelIntent]
    ) -> Set<String> {
        var union = Set<String>()
        for (messageID, confirmed) in confirmedMessageLabels {
            union.formUnion(replay(intents.filter { $0.targetMessageIDs?.contains(messageID) ?? true }, over: confirmed))
        }
        return union
    }

    /// Returns the predicted labels when only thread-level confirmed labels are known. Every
    /// intent applies: without per-message labels, message targeting cannot be honored.
    static func predictedLabels(
        confirmedThreadLabels: Set<String>,
        intents: [MailboxLabelIntent]
    ) -> Set<String> {
        replay(intents, over: confirmedThreadLabels)
    }

    private static func replay(_ intents: [MailboxLabelIntent], over confirmed: Set<String>) -> Set<String> {
        var labels = confirmed
        for intent in intents {
            labels.subtract(intent.removed)
            labels.formUnion(intent.added)
        }
        return labels
    }
}

extension NativeActionKind {
    /// Every action except sending changes Gmail labels and so takes part in the fold.
    var changesMailboxLabels: Bool {
        self != .send
    }

    /// The Gmail label delta each action applies. `NativeActionQueue.execute` sends exactly this
    /// delta, so the prediction and what Gmail confirms cannot drift apart.
    func labelDelta(labelID: String?) -> (added: Set<String>, removed: Set<String>)? {
        switch self {
        case .archive, .snooze: return ([], ["INBOX"])
        case .unsnooze: return (["INBOX"], [])
        case .markRead: return ([], ["UNREAD"])
        case .markUnread: return (["UNREAD"], [])
        case .trash: return (["TRASH"], ["INBOX", "SPAM"])
        case .untrash: return (["INBOX"], ["TRASH", "SPAM"])
        case .markSpam: return (["SPAM"], ["INBOX", "TRASH"])
        case .unmarkSpam: return (["INBOX"], ["SPAM", "TRASH"])
        case .star: return (["STARRED"], [])
        case .unstar: return ([], ["STARRED"])
        case .applyLabel: return labelID.map { ([$0], []) }
        case .removeLabel: return labelID.map { ([], [$0]) }
        case .send: return nil
        }
    }

    /// True when the queue mutates Gmail by thread ID (every current message) rather than by the
    /// message IDs captured at intent time.
    var mutatesWholeThread: Bool {
        switch self {
        case .trash, .untrash, .markSpam, .unmarkSpam, .star, .unstar, .applyLabel, .removeLabel:
            return true
        case .archive, .snooze, .unsnooze, .markRead, .markUnread, .send:
            return false
        }
    }
}
