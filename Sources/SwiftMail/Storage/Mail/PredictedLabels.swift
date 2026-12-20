// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func mutateThread(
        accountID: String,
        threadID: String,
        _ mutation: (NSManagedObject) throws -> Void
    ) throws -> Bool {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var didMutate = false
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
                    request.predicate = NSPredicate(
                        format: "accountID == %@ AND threadID == %@",
                        accountID,
                        threadID
                    )
                    request.fetchLimit = 1
                    guard let thread = try context.fetch(request).first else {
                        return
                    }
                    try mutation(thread)
                    didMutate = context.hasChanges
                    if didMutate {
                        thread.setValue(Date(), forKey: "updatedAt")
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            return didMutate
        }
    }

    /// Re-derives a thread's visible labels from Gmail's confirmed labels plus every intent Gmail
    /// has not confirmed yet. Callers run on `actionMutationQueue`, so no optimistic or sync write
    /// can land between this read and its write.
    func recomputePredictedLabels(thread: NSManagedObject, in context: NSManagedObjectContext) throws {
        guard let accountID = thread.value(forKey: "accountID") as? String,
              let threadID = thread.value(forKey: "threadID") as? String else { return }
        let actions = try unconfirmedActions(accountID: accountID, threadID: threadID, in: context)
        applyPredictions(thread: thread, actions: actions)
    }

    func applyPredictions(thread: NSManagedObject, actions: [NSManagedObject], readEpoch: Int64? = nil) {
        // Reads started before a successful write can still return the old state.
        let intents = actions.compactMap { action -> MailboxLabelIntent? in
            if let readEpoch, action.value(forKey: "awaitingSyncEcho") as? Bool == true,
               (action.value(forKey: "acceptedEpoch") as? Int64 ?? 0) < readEpoch {
                action.setValue(false, forKey: "awaitingSyncEcho")
            }
            guard Self.isUnconfirmed(action) else { return nil }
            return mailboxIntent(from: action)
        }
        let predicted: Set<String>
        if let confirmed = confirmedMessageLabels(of: thread) {
            predicted = MailboxPredictor.predictedLabels(confirmedMessageLabels: confirmed, intents: intents)
        } else if let confirmed = decodeJSON([String].self, from: thread.value(forKey: "confirmedLabels") as? String) {
            predicted = MailboxPredictor.predictedLabels(confirmedThreadLabels: Set(confirmed), intents: intents)
        } else {
            // Nothing Gmail confirmed is known: folding intents into the visible labels could never
            // be undone. Leave them until a sync read confirms the thread.
            return
        }
        // An unresolved legacy row (archived flag vs cached INBOX label disagree) is left to the
        // repair job, which asks Gmail; a user action must not silently resolve it into the Inbox.
        let isUnresolvedLegacyRow = thread.value(forKey: "mailboxIndexVersion") as? Int64 != 1
        updateThreadLabels(predicted.sorted(), on: thread, materializingIndex: !isUnresolvedLegacyRow)
        let unread = predicted.contains("UNREAD")
        if thread.value(forKey: "unread") as? Bool != unread {
            thread.setValue(unread, forKey: "unread")
        }
    }

    func recomputePredictedLabels(
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(format: "accountID == %@ AND threadID == %@", accountID, threadID)
        request.fetchLimit = 1
        guard let thread = try context.fetch(request).first else { return }
        try recomputePredictedLabels(thread: thread, in: context)
    }

    /// Gmail's confirmed labels per message, or `nil` when any message lacks them: a partial map
    /// would silently drop labels only the unreadable message carries.
    private func confirmedMessageLabels(of thread: NSManagedObject) -> [String: Set<String>]? {
        var confirmed: [String: Set<String>] = [:]
        for case let message as NSManagedObject in thread.value(forKey: "messages") as? NSSet ?? []
        where !message.isDeleted {
            guard let messageID = message.value(forKey: "gmailMessageID") as? String,
                  let labels = decodeJSON([String].self, from: message.value(forKey: "labels") as? String)
            else {
                AppLog.sync.error("message labels unreadable; folding over confirmed thread labels")
                return nil
            }
            confirmed[messageID] = Set(labels)
        }
        return confirmed.isEmpty ? nil : confirmed
    }

    /// A thread cached before confirmed labels were tracked, with no intent in flight, shows
    /// exactly what Gmail last confirmed; record that before an intent is folded on top.
    func adoptVisibleLabelsAsConfirmedIfUnknown(
        thread: NSManagedObject,
        in context: NSManagedObjectContext
    ) throws {
        guard confirmedMessageLabels(of: thread) == nil,
              thread.value(forKey: "confirmedLabels") == nil,
              let accountID = thread.value(forKey: "accountID") as? String,
              let threadID = thread.value(forKey: "threadID") as? String,
              try unconfirmedActions(accountID: accountID, threadID: threadID, in: context).isEmpty
        else { return }
        thread.setValue(thread.value(forKey: "labels") as? String ?? "[]", forKey: "confirmedLabels")
    }

    /// Undoes a rejected action locally: the fold drops it, and local-only snooze state it wrote
    /// is restored from what Gmail-backed state remains.
    func rollBackLocalEffects(of action: NativeUserAction, in context: NSManagedObjectContext) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND threadID == %@", action.accountID, action.targetID
        )
        request.fetchLimit = 1
        guard let thread = try context.fetch(request).first else { return }
        switch action.kind {
        case .snooze:
            // The snooze never reached Gmail, so the thread is back in the Inbox, not snoozed.
            thread.setValue(nil, forKey: "snoozedUntil")
        case .unsnooze:
            // Still snoozed in Gmail: keep it in the snoozed list so the next sweep retries.
            let snoozeRequest = NSFetchRequest<NSManagedObject>(entityName: "SnoozedItem")
            snoozeRequest.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@", action.accountID, action.targetID
            )
            snoozeRequest.fetchLimit = 1
            if let until = try context.fetch(snoozeRequest).first?.value(forKey: "snoozedUntil") as? Date {
                thread.setValue(until, forKey: "snoozedUntil")
            }
        default:
            break
        }
        try recomputePredictedLabels(thread: thread, in: context)
    }

    func visibleMailboxState(of thread: NSManagedObject) -> (String?, Bool?, Bool?, Date?) {
        (
            thread.value(forKey: "labels") as? String,
            thread.value(forKey: "unread") as? Bool,
            thread.value(forKey: "archived") as? Bool,
            thread.value(forKey: "snoozedUntil") as? Date
        )
    }

    static let activeActionStatuses = [
        ActionStatus.pending.rawValue, ActionStatus.running.rawValue, ActionStatus.retrying.rawValue,
    ]

    static let intentOrder = [
        NSSortDescriptor(key: "sequence", ascending: true),
        NSSortDescriptor(key: "createdAt", ascending: true),
        NSSortDescriptor(key: "actionID", ascending: true),
    ]

    /// Actions still in the fold: active, or accepted by Gmail and awaiting a sync read that echoes
    /// them. The store predicate bounds the fetch; the in-memory check covers unsaved changes.
    func unconfirmedActions(
        accountID: String,
        threadID: String,
        in context: NSManagedObjectContext
    ) throws -> [NSManagedObject] {
        try Self.pendingByThread(accountID: accountID, threadIDs: [threadID], in: context)[threadID] ?? []
    }

    private static func isUnconfirmed(_ action: NSManagedObject) -> Bool {
        activeActionStatuses.contains(action.value(forKey: "status") as? String ?? "")
            || action.value(forKey: "awaitingSyncEcho") as? Bool == true
    }

    static func pendingByThread(
        accountID: String, threadIDs: [String], in context: NSManagedObjectContext
    ) throws -> [String: [NSManagedObject]] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND targetID IN %@ AND (status IN %@ OR awaitingSyncEcho == YES)",
            accountID, threadIDs, activeActionStatuses
        )
        request.sortDescriptors = intentOrder
        let active = try context.fetch(request).filter(isUnconfirmed)
        return Dictionary(grouping: active) { $0.value(forKey: "targetID") as? String ?? "" }
    }

    private func mailboxIntent(from action: NSManagedObject) -> MailboxLabelIntent? {
        guard let kind = NativeActionKind(rawValue: action.value(forKey: "kind") as? String ?? ""),
              let payload = decodeJSON(NativeUserActionPayload.self, from: action.value(forKey: "payload") as? String)
        else { return nil }
        return MailboxLabelIntent(kind: kind, payload: payload)
    }
}
