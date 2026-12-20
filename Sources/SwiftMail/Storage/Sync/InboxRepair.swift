// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    /// Returns a bounded, unmodified page of historical rows whose cached
    /// mailbox projection says archived despite an INBOX label. Gmail remains
    /// the source of truth: callers must fetch current metadata before asking
    /// `applyLegacyInboxProjectionRepairBatch` to change any local row.
    func legacyInboxProjectionRepairBatch(
        batchLimit: Int = 20
    ) throws -> LegacyInboxProjectionRepairBatch {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var batch = LegacyInboxProjectionRepairBatch(
                markerValue: "complete", resumeMarkerValue: "complete", candidates: [],
                isComplete: true
            )
            context.performAndWait {
                do {
                    let marker = try fetchOrInsertMeta(
                        accountID: "",
                        key: Self.legacyInboxProjectionRepairMetaKey,
                        in: context
                    )
                    marker.setValue("", forKey: "accountID")
                    marker.setValue(Self.legacyInboxProjectionRepairMetaKey, forKey: "key")
                    let markerValue = marker.value(forKey: "value") as? String ?? ""
                    if markerValue == "complete" { return }

                    let blockedMarker = decodeJSON(
                        LegacyInboxProjectionRepairBlockedMarker.self,
                        from: markerValue
                    )
                    if let blockedMarker,
                       blockedMarker.blockedAt >= legacyInboxProjectionRepairCutoff {
                        // A local mailbox action changed this page after the
                        // fetch began. Keep the cursor durable but defer it
                        // until a future controller lifetime can re-check
                        // Gmail without racing the same action.
                        batch = LegacyInboxProjectionRepairBatch(
                            markerValue: markerValue,
                            resumeMarkerValue: blockedMarker.resumeMarkerValue, candidates: [],
                            isComplete: false
                        )
                        return
                    }
                    let resumeMarkerValue = blockedMarker?.resumeMarkerValue ?? markerValue

                    let candidates = try repairCandidates(after: resumeMarkerValue, limit: batchLimit, in: context)

                    if candidates.isEmpty {
                        marker.setValue("complete", forKey: "value")
                        if context.hasChanges { try context.save() }
                        batch = LegacyInboxProjectionRepairBatch(
                            markerValue: "complete", resumeMarkerValue: "complete", candidates: [],
                            isComplete: true
                        )
                        return
                    }
                    batch = LegacyInboxProjectionRepairBatch(
                        markerValue: markerValue, resumeMarkerValue: resumeMarkerValue,
                        candidates: candidates, isComplete: false
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return batch
        }
    }

    /// Atomically records a fully resolved remote-label batch. A row is
    /// changed only if it is still the pre-launch stale projection selected by
    /// `legacyInboxProjectionRepairBatch` and no active mailbox action now
    /// owns it. A concurrent local action therefore wins over this historical
    /// compatibility work.
    func applyLegacyInboxProjectionRepairBatch(
        _ batch: LegacyInboxProjectionRepairBatch,
        remoteStates: [LegacyInboxProjectionRemoteState]
    ) throws -> LegacyInboxProjectionRepairApplyResult {
        guard !batch.isComplete else {
            return LegacyInboxProjectionRepairApplyResult(didAdvanceCursor: false, updatedThreads: [])
        }
        guard !batch.candidates.isEmpty else {
            return LegacyInboxProjectionRepairApplyResult(didAdvanceCursor: false, updatedThreads: [])
        }
        guard batch.candidates.count == remoteStates.count else {
            throw MailPersistenceError.projectionBackfillFailed(
                NSError(domain: "swiftmail.legacy-inbox-repair", code: 2)
            )
        }
        return try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result = LegacyInboxProjectionRepairApplyResult(didAdvanceCursor: false, updatedThreads: [])
            context.performAndWait {
                do {
                    let marker = try fetchOrInsertMeta(
                        accountID: "",
                        key: Self.legacyInboxProjectionRepairMetaKey,
                        in: context
                    )
                    marker.setValue("", forKey: "accountID")
                    marker.setValue(Self.legacyInboxProjectionRepairMetaKey, forKey: "key")
                    guard marker.value(forKey: "value") as? String == batch.markerValue else { return }

                    // Validate every candidate before mutating any row or the
                    // cursor. If a user action began while metadata was in
                    // flight, retain this entire page for a later retry.
                    guard let resolved = try resolveRepair(batch, states: remoteStates, marker: marker,
                                                          in: context) else { return }
                    let updatedThreads = try repair(resolved, in: context)

                    guard let last = batch.candidates.last,
                          let encodedCursor = encodeJSON(
                              LegacyInboxProjectionRepairCursor(
                                  accountID: last.accountID,
                                  threadID: last.threadID
                              )
                          )
                    else {
                        throw MailPersistenceError.projectionBackfillFailed(
                            NSError(domain: "swiftmail.legacy-inbox-repair", code: 3)
                        )
                    }
                    marker.setValue(encodedCursor, forKey: "value")
                    if context.hasChanges { try context.save() }
                    result = LegacyInboxProjectionRepairApplyResult(
                        didAdvanceCursor: true,
                        updatedThreads: updatedThreads
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }

    private func repairCandidates(after resumeMarkerValue: String, limit batchLimit: Int,
                                  in context: NSManagedObjectContext) throws -> [LegacyInboxProjectionRepairCandidate] {
        let cursor = decodeJSON(LegacyInboxProjectionRepairCursor.self, from: resumeMarkerValue)
        let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
        var predicates: [NSPredicate] = [
            NSPredicate(format: "archived == YES"),
            NSPredicate(format: "labels CONTAINS %@", "\"INBOX\""),
            NSPredicate(format: "updatedAt <= %@", legacyInboxProjectionRepairCutoff as NSDate),
        ]
        if let cursor {
            predicates.append(NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "accountID > %@", cursor.accountID),
                NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate(format: "accountID == %@", cursor.accountID),
                    NSPredicate(format: "threadID > %@", cursor.threadID),
                ]),
            ]))
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [
            NSSortDescriptor(key: "accountID", ascending: true),
            NSSortDescriptor(key: "threadID", ascending: true),
        ]
        let effectiveLimit = min(20, max(1, batchLimit))
        request.fetchLimit = effectiveLimit
        let threads = try context.fetch(request)
        return try threads.map { thread -> LegacyInboxProjectionRepairCandidate in
            guard let accountID = thread.value(forKey: "accountID") as? String,
                  let threadID = thread.value(forKey: "threadID") as? String,
                  let updatedAt = thread.value(forKey: "updatedAt") as? Date
            else {
                throw MailPersistenceError.projectionBackfillFailed(
                    NSError(domain: "swiftmail.legacy-inbox-repair", code: 1)
                )
            }
            let labels = (decodeJSON(
                [String].self,
                from: thread.value(forKey: "labels") as? String
            ) ?? []).sorted()
            return LegacyInboxProjectionRepairCandidate(
                accountID: accountID,
                threadID: threadID,
                expectedLabelIDs: labels,
                expectedMailboxMutationRevision: thread.value(
                    forKey: "mailboxMutationRevision"
                ) as? Int64 ?? 0,
                expectedUpdatedAt: updatedAt
            )
        }
    }

    private typealias RepairRow = (candidate: LegacyInboxProjectionRepairCandidate,
                                   remoteState: LegacyInboxProjectionRemoteState, thread: NSManagedObject)

    private func resolveRepair(_ batch: LegacyInboxProjectionRepairBatch, states remoteStates: [LegacyInboxProjectionRemoteState],
                               marker: NSManagedObject, in context: NSManagedObjectContext) throws -> [RepairRow]? {
        var resolved = [RepairRow]()
        for (candidate, remoteState) in zip(batch.candidates, remoteStates) {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Thread")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND threadID == %@",
                candidate.accountID,
                candidate.threadID
            )
            request.fetchLimit = 1
            guard let thread = try context.fetch(request).first else {
                // The account/thread was removed while the
                // request was in flight, so no local state remains
                // to protect or repair.
                continue
            }
            guard try isStillLegacyInboxProjectionCandidate(
                thread,
                candidate: candidate,
                in: context
            ) else {
                guard let blockedMarker = encodeJSON(
                    LegacyInboxProjectionRepairBlockedMarker(
                        resumeMarkerValue: batch.resumeMarkerValue,
                        blockedAt: Date()
                    )
                ) else {
                    throw MailPersistenceError.projectionBackfillFailed(
                        NSError(domain: "swiftmail.legacy-inbox-repair", code: 5)
                    )
                }
                marker.setValue(blockedMarker, forKey: "value")
                if context.hasChanges { try context.save() }
                return nil
            }
            resolved.append((candidate, remoteState, thread))
        }
        return resolved
    }

    private func repair(_ resolved: [RepairRow], in context: NSManagedObjectContext) throws
        -> [LegacyInboxProjectionRepairApplyResult.UpdatedThread] {
        var updatedThreads = [LegacyInboxProjectionRepairApplyResult.UpdatedThread]()
        for (candidate, remoteState, thread) in resolved {
            guard case let .labels(remoteLabels) = remoteState else {
                try deleteLegacyInboxProjectionThread(
                    thread,
                    accountID: candidate.accountID,
                    in: context
                )
                updatedThreads.append(.init(
                    accountID: candidate.accountID,
                    threadID: candidate.threadID
                ))
                continue
            }
            let originalLabels = (decodeJSON(
                [String].self,
                from: thread.value(forKey: "labels") as? String
            ) ?? []).sorted()
            let originalUnread = thread.value(forKey: "unread") as? Bool ?? false
            let originalArchived = thread.value(forKey: "archived") as? Bool ?? false
            updateThreadLabels(remoteLabels, on: thread)
            let labels = Set(remoteLabels)
            let currentLabels = labels.sorted()
            let currentUnread = labels.contains("UNREAD")
            let currentArchived = !labels.contains("INBOX")
            thread.setValue(currentUnread, forKey: "unread")
            if originalLabels != currentLabels
                || originalUnread != currentUnread
                || originalArchived != currentArchived {
                thread.setValue(Date(), forKey: "updatedAt")
                updatedThreads.append(.init(
                    accountID: candidate.accountID,
                    threadID: candidate.threadID
                ))
            }
        }
        return updatedThreads
    }
}
