// SPDX-License-Identifier: MIT

import Foundation

extension MailPersistenceController {
    /// Claims an already-durable local draft immediately before its Gmail
    /// create dispatch. The owner and conservative create state are committed
    /// in the same serialized write, so every later observer either sees an
    /// ordinary dirty row or a fully owned create attempt.
    func reserveDraftRemoteCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRemoteCreateReservation {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var reservation: DraftRemoteCreateReservation?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) != true,
                       draft.value(forKey: "syncState") as? String == "dirty",
                       draft.value(forKey: "gmailDraftID") == nil
                    else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    let requiresDuplicateCleanup =
                        (draft.value(forKey: "requiresRemoteCreate") as? Bool) == true
                        && draft.value(forKey: "pendingOperationRequestID") as? String
                            != Self.definiteCreateRetryOwner
                    draft.setValue("creating", forKey: "syncState")
                    draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(now, forKey: "updatedAt")
                    try context.save()
                    reservation = DraftRemoteCreateReservation(
                        draft: try draftRecord(from: draft),
                        requiresDuplicateCleanup: requiresDuplicateCleanup
                    )
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return reservation!
        }
    }

    /// Records a complete exact-Message-ID no-match pass. A fresh uncertain
    /// create always consumes one pass and starts the grace interval. Only a
    /// later complete pass at or beyond `graceInterval` enables a new create.
    func recordDraftCreateNoMatch(
        accountID: String,
        draftID: String,
        now: Date,
        graceInterval: TimeInterval
    ) throws -> DraftCreateNoMatchResult {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: DraftCreateNoMatchResult?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) != true,
                       draft.value(forKey: "syncState") as? String == "createUncertain",
                       draft.value(forKey: "gmailDraftID") == nil
                    else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    let owner = draft.value(forKey: "pendingOperationRequestID") as? String
                    let updatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    if owner == Self.draftCreateNoMatchOwner,
                       now.timeIntervalSince(updatedAt) >= max(0, graceInterval) {
                        draft.setValue("dirty", forKey: "syncState")
                        draft.setValue(true, forKey: "requiresRemoteCreate")
                        draft.setValue(nil, forKey: "pendingOperationRequestID")
                        draft.setValue(max(updatedAt, now), forKey: "updatedAt")
                        try context.save()
                        result = .createEligible(try draftRecord(from: draft))
                    } else {
                        if owner != Self.draftCreateNoMatchOwner {
                            let graceStartedAt = max(updatedAt, now)
                            draft.setValue(
                                Self.draftCreateNoMatchOwner,
                                forKey: "pendingOperationRequestID"
                            )
                            draft.setValue(graceStartedAt, forKey: "updatedAt")
                            try context.save()
                        }
                        result = .waiting(try draftRecord(from: draft))
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result!
        }
    }

    /// Requires two complete no-match passes, separated by the same grace
    /// interval as uncertain-create reconciliation, before a terminal row
    /// may conclude that no response-lost Gmail draft remains.
    func recordTerminalDraftNoMatch(
        accountID: String,
        draftID: String,
        now: Date,
        graceInterval: TimeInterval
    ) throws -> DraftTerminalNoMatchResult {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: DraftTerminalNoMatchResult?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) == true,
                       draft.value(forKey: "gmailDraftID") == nil
                    else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    let state = draft.value(forKey: "syncState") as? String
                    let preDeleteState = draft.value(forKey: "preDeleteSyncState") as? String
                    guard [state, preDeleteState].compactMap({ $0 }).contains(where: {
                        $0 == "creating" || $0 == "createUncertain"
                    }) else {
                        result = .cleanupEligible
                        return
                    }
                    let startedGrace = (draft.value(forKey: "requiresRemoteCreate") as? Bool)
                        == true
                    let updatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    if startedGrace,
                       now.timeIntervalSince(updatedAt) >= max(0, graceInterval) {
                        result = .cleanupEligible
                        return
                    }
                    if startedGrace {
                        result = .waiting
                        return
                    }
                    draft.setValue(true, forKey: "requiresRemoteCreate")
                    draft.setValue(max(updatedAt, now), forKey: "updatedAt")
                    try context.save()
                    result = .waiting
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result!
        }
    }

    func markInterruptedDraftCreateUncertain(
        accountID: String,
        draftID: String,
        now: Date = Date()
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        throw SwiftMailExplicitOperationError.resourceNotFound
                    }
                    if draft.value(forKey: "syncState") as? String == "creating" {
                        draft.setValue("createUncertain", forKey: "syncState")
                        draft.setValue(now, forKey: "updatedAt")
                        try context.save()
                    }
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func completeDraftCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        gmailDraftID: String,
        threadID: String? = nil,
        now: Date = Date()
    ) throws -> DraftRecord {
        try transitionDraftCreate(
            accountID: accountID,
            draftID: draftID,
            requestID: requestID,
            gmailDraftID: gmailDraftID,
            threadID: threadID,
            syncState: .synced,
            now: now
        )
    }

    /// Associates a create response while retaining a durable reconciliation
    /// obligation. This is used only after a create that followed an earlier
    /// unknown outcome: the row may become synchronized only after a complete
    /// stable-Message-ID lookup and every duplicate deletion succeeds.
    func recordDraftCreateCleanupObligation(
        accountID: String,
        draftID: String,
        requestID: UUID,
        gmailDraftID: String,
        threadID: String?,
        now: Date = Date()
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: draftID,
                        includeTombstoned: true,
                        in: context
                    ), draft.value(forKey: "syncState") as? String == "creating",
                       draft.value(forKey: "pendingOperationRequestID") as? String
                        == requestID.uuidString
                    else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    let durableUpdatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue("createUncertain", forKey: "syncState")
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(nil, forKey: "pendingOperationRequestID")
                    draft.setValue(max(durableUpdatedAt, now), forKey: "updatedAt")
                    try context.save()
                    saved = try draftRecord(from: draft)
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return saved!
        }
    }

    func markDraftCreateUncertain(
        accountID: String,
        draftID: String,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRecord {
        try transitionDraftCreate(
            accountID: accountID,
            draftID: draftID,
            requestID: requestID,
            gmailDraftID: nil,
            syncState: .createUncertain,
            now: now
        )
    }

    func rollbackDraftCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRecord {
        try transitionDraftCreate(
            accountID: accountID,
            draftID: draftID,
            requestID: requestID,
            gmailDraftID: nil,
            syncState: .dirty,
            now: now,
            definitePreDispatchRetry: true
        )
    }
}
