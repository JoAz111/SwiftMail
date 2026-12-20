// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func upsertDraft(
        accountID: String,
        request: DraftSaveRequest,
        syncState: DraftSyncState
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    let draft = try fetchOrInsertDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        in: context
                    )
                    // Once a delete has been durably prepared, an ambient autosave must
                    // not resurrect or rewrite the draft while the remote delete is in
                    // flight. Keeping this check inside the mutation transaction closes
                    // the read-then-write race in callers.
                    if draft.value(forKey: "syncState") as? String == "deletePending"
                        || (draft.value(forKey: "tombstoned") as? Bool) == true
                    {
                        saved = try draftRecord(from: draft)
                        return
                    }
                    let createdAt = draft.isInserted
                        ? Date()
                        : draft.value(forKey: "createdAt") as? Date ?? Date()
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    let updatedAt = Date()
                    draft.setValue(request.draftID, forKey: "draftID")
                    draft.setValue(accountID, forKey: "accountID")
                    draft.setValue(request.mode.rawValue, forKey: "mode")
                    draft.setValue(request.threadID, forKey: "threadID")
                    draft.setValue(request.replyToRFCMessageID, forKey: "replyToRFCMessageID")
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    draft.setValue(encodeJSON(request.to), forKey: "toList")
                    draft.setValue(encodeJSON(request.cc), forKey: "ccList")
                    draft.setValue(encodeJSON(request.bcc), forKey: "bccList")
                    draft.setValue(request.subject, forKey: "subject")
                    draft.setValue(request.bodyHTML, forKey: "bodyHTML")
                    draft.setValue(encodeJSON(request.attachments), forKey: "attachmentsJSON")
                    draft.setValue(syncState.rawValue, forKey: "syncState")
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(createdAt, forKey: "createdAt")
                    draft.setValue(updatedAt, forKey: "updatedAt")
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
            return saved!
        }
    }

    /// Persists the editor's complete current snapshot without weakening a
    /// terminal or reconciliation-required state already owned by another
    /// operation. The state check and content write share the draft mutation
    /// queue so callers never need a read-then-write guard.
    func stageDraftSnapshot(
        accountID: String,
        request: DraftSaveRequest,
        now: Date = Date()
    ) throws -> DraftRecord {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var saved: DraftRecord?
            context.performAndWait {
                do {
                    let draft = try fetchOrInsertDraft(
                        accountID: accountID,
                        draftID: request.draftID,
                        in: context
                    )
                    let state = draft.value(forKey: "syncState") as? String
                    if (draft.value(forKey: "tombstoned") as? Bool) == true
                        || state == "deletePending"
                    {
                        saved = try draftRecord(from: draft)
                        return
                    }

                    let createdAt = draft.isInserted
                        ? now
                        : draft.value(forKey: "createdAt") as? Date ?? now
                    let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
                    applyDraftRequest(request, accountID: accountID, to: draft)
                    draft.setValue(gmailDraftID, forKey: "gmailDraftID")
                    draft.setValue(
                        state == "creating" || state == "createUncertain" ? state : "dirty",
                        forKey: "syncState"
                    )
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(createdAt, forKey: "createdAt")
                    draft.setValue(now, forKey: "updatedAt")
                    if context.hasChanges {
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

    func prepareDraftCreate(
        accountID: String,
        request: DraftSaveRequest,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRecord {
        try prepareDraftCreateReservation(
            accountID: accountID,
            request: request,
            requestID: requestID,
            now: now
        ).draft
    }

    func prepareDraftCreateReservation(
        accountID: String,
        request: DraftSaveRequest,
        requestID: UUID,
        now: Date = Date()
    ) throws -> DraftRemoteCreateReservation {
        try draftMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            var reservation: DraftRemoteCreateReservation?
            context.performAndWait {
                do {
                    let existing = try fetchDraft(
                        accountID: accountID, draftID: request.draftID, includeTombstoned: true,
                        in: context
                    )
                    var requiresDuplicateCleanup = false
                    if let existing {
                        let state = existing.value(forKey: "syncState") as? String
                        if ["creating", "createUncertain", "deletePending"].contains(state) {
                            throw SwiftMailExplicitOperationError.reconciliationRequired
                        }
                        let isClearedTombstone = (existing.value(forKey: "tombstoned") as? Bool) == true
                            && existing.value(forKey: "gmailDraftID") == nil
                        let isRetryableCreate = state == "dirty"
                            && (existing.value(forKey: "requiresRemoteCreate") as? Bool) == true
                            && existing.value(forKey: "gmailDraftID") == nil
                            && (existing.value(forKey: "tombstoned") as? Bool) != true
                            && {
                                let owner = existing.value(
                                    forKey: "pendingOperationRequestID"
                                ) as? String
                                return owner == nil || owner == Self.definiteCreateRetryOwner
                            }()
                        guard isClearedTombstone || isRetryableCreate else {
                            throw SwiftMailExplicitOperationError.alreadyExists
                        }
                        requiresDuplicateCleanup = isRetryableCreate
                            && existing.value(forKey: "pendingOperationRequestID") as? String
                                != Self.definiteCreateRetryOwner
                    }
                    let draft = existing ?? NSEntityDescription.insertNewObject(
                        forEntityName: "Draft",
                        into: context
                    )
                    applyDraftRequest(request, accountID: accountID, to: draft)
                    draft.setValue("creating", forKey: "syncState")
                    draft.setValue(false, forKey: "tombstoned")
                    draft.setValue(nil, forKey: "gmailDraftID")
                    // Clear before dispatch: any failure after the HTTP call is
                    // uncertain and must never be routed into another create.
                    draft.setValue(false, forKey: "requiresRemoteCreate")
                    draft.setValue(requestID.uuidString, forKey: "pendingOperationRequestID")
                    draft.setValue(nil, forKey: "preDeleteSyncState")
                    draft.setValue(draft.value(forKey: "createdAt") as? Date ?? now, forKey: "createdAt")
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
}
