// SPDX-License-Identifier: MIT

import Foundation

extension MailPersistenceController {
    func prepareDraftUpdate(accountID: String, request: DraftSaveRequest) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        includeTombstoned: true,
                        in: context
                    ), (draft.value(forKey: "tombstoned") as? Bool) != true
                    else {
                        throw SwiftMailExplicitOperationError.resourceNotFound
                    }
                    let state = draft.value(forKey: "syncState") as? String
                    guard !["creating", "createUncertain", "deletePending"].contains(state) else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    applyDraftRequest(request, accountID: accountID, to: draft)
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    draft.setValue("dirty", forKey: "syncState")
                    draft.setValue(Date(), forKey: "updatedAt")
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

    func prepareDraftDelete(
        accountID: String,
        draftID: String,
        requestID: UUID
    ) throws -> NativeDraftDeletePreparation {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result: NativeDraftDeletePreparation?
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID, draftID: draftID, includeTombstoned: true, in: context
                    ) else { throw SwiftMailExplicitOperationError.resourceNotFound }
                    let state = draft.value(forKey: "syncState") as? String ?? "dirty"
                    let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool) == true
                    if isTombstoned {
                        guard state == "deletePending" else {
                            throw SwiftMailExplicitOperationError.resourceNotFound
                        }
                        guard draft.value(forKey: "pendingOperationRequestID") as? String
                            == requestID.uuidString else {
                            throw SwiftMailExplicitOperationError.reconciliationRequired
                        }
                        if let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String {
                            result = .remote(gmailDraftID: gmailDraftID)
                        } else {
                            result = .localTombstoned
                        }
                        return
                    }
                    if state == "deletePending" {
                        guard draft.value(forKey: "pendingOperationRequestID") as? String
                            == requestID.uuidString else {
                            throw SwiftMailExplicitOperationError.reconciliationRequired
                        }
                        draft.setValue(true, forKey: "tombstoned")
                        draft.setValue(Date(), forKey: "updatedAt")
                        if let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String {
                            result = .remote(gmailDraftID: gmailDraftID)
                        } else {
                            result = .localTombstoned
                        }
                        try context.save()
                        return
                    }
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    draft.setValue("deletePending", forKey: "syncState")
                    draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
                    draft.setValue(state, forKey: "preDeleteSyncState")
                    draft.setValue(true, forKey: "tombstoned")
                    draft.setValue(Date(), forKey: "updatedAt")
                    if let gmailDraftID {
                        result = .remote(gmailDraftID: gmailDraftID)
                    } else {
                        result = .localTombstoned
                    }
                    try context.save()
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result!
        }
    }

    func transitionDraftCreate(
        accountID: String,
        draftID: String,
        requestID: UUID,
        gmailDraftID: String?,
        threadID: String? = nil,
        syncState: DraftSyncState,
        now: Date,
        definitePreDispatchRetry: Bool = false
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
                        draft.value(forKey: "pendingOperationRequestID") as? String == requestID.uuidString
                    else {
                        throw SwiftMailExplicitOperationError.reconciliationRequired
                    }
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue(syncState.rawValue, forKey: "syncState")
                    draft.setValue(syncState == .dirty, forKey: "requiresRemoteCreate")
                    if syncState == .synced {
                        draft.setValue(nil, forKey: "pendingOperationRequestID")
                    } else if syncState == .dirty {
                        draft.setValue(
                            definitePreDispatchRetry
                                ? Self.definiteCreateRetryOwner
                                : nil,
                            forKey: "pendingOperationRequestID"
                        )
                    }
                    draft.setValue(now, forKey: "updatedAt")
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

    func markDraftSynced(
        accountID: String,
        draftID: String,
        gmailDraftID: String,
        threadID: String? = nil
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
                        return
                    }
                    if (draft.value(forKey: "tombstoned") as? Bool) == true
                        || draft.value(forKey: "syncState") as? String == "deletePending"
                    {
                        saved = try draftRecord(from: draft)
                        return
                    }
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue("synced", forKey: "syncState")
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(Date(), forKey: "updatedAt")
                    if context.hasChanges {
                        try context.save()
                    }
                    saved = try draftRecord(from: draft)
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
            guard let saved else {
                throw MailPersistenceError.accountNotFound(id: accountID)
            }
            return saved
        }
    }

    /// Completes one exact remote write without allowing an older response to
    /// mark newer local content synchronized. Identifier association and the
    /// full snapshot comparison are atomic with respect to every draft write.
    func completeDraftRemoteSave(
        accountID: String,
        sentSnapshot: DraftSaveRequest,
        gmailDraftID: String,
        threadID: String? = nil,
        now: Date = Date()
    ) throws -> DraftRemoteCompletionResult {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var result = DraftRemoteCompletionResult.missing
            context.performAndWait {
                do {
                    guard let draft = try fetchDraft(
                        accountID: accountID,
                        draftID: sentSnapshot.draftID,
                        includeTombstoned: true,
                        in: context
                    ) else {
                        return
                    }
                    let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool) == true
                    let state = draft.value(forKey: "syncState") as? String
                    let isTerminal = isTombstoned || state == "deletePending"

                    let contentMatches = draftContentMatches(draft, request: sentSnapshot)
                    let durableUpdatedAt = draft.value(forKey: "updatedAt") as? Date ?? now
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    if let threadID, !threadID.isEmpty,
                       draft.value(forKey: "threadID") as? String == sentSnapshot.threadID {
                        draft.setValue(threadID, forKey: "threadID")
                    }
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    if state != "deletePending" {
                        draft.setValue(nil, forKey: "pendingOperationRequestID")
                    }
                    // A delayed remote response may carry an older injected
                    // completion time than a local edit persisted while the
                    // request was in flight. Never move that local ordering
                    // timestamp backwards.
                    draft.setValue(max(durableUpdatedAt, now), forKey: "updatedAt")

                    if isTerminal {
                        let saved = try draftRecord(from: draft)
                        try context.save()
                        result = .terminal(saved)
                    } else if contentMatches {
                        draft.setValue("synced", forKey: "syncState")
                        let saved = try draftRecord(from: draft)
                        try context.save()
                        result = .synchronized(saved)
                    } else {
                        draft.setValue("dirty", forKey: "syncState")
                        let saved = try draftRecord(from: draft)
                        try context.save()
                        result = .identifierAssociatedButNewerLocalContent(
                            saved
                        )
                    }
                } catch {
                    context.rollback()
                    capturedError = error
                }
            }
            if let capturedError { throw capturedError }
            return result
        }
    }
}
