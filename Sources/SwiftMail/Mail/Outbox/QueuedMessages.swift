// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    func outbox(accountID: String) async throws -> [OutboxEntry] {
        try await engine.outbox(accountID: accountID)
    }

    @MainActor
    func editQueued(_ entry: OutboxEntry, accountID: String) async throws {
        guard visibleAccountID == accountID else { throw SwiftMailExplicitOperationError.accountNotFound }
        let email: OutgoingEmail?
        if entry.status == .failedPermanent {
            email = try await engine.recoverUnconfirmedSend(actionID: entry.id, accountID: accountID)
        } else {
            email = try await engine.cancelScheduledSend(actionID: entry.id, accountID: accountID)
        }
        guard let email, visibleAccountID == accountID else { throw SwiftMailExplicitOperationError.reconciliationRequired }
        pendingSends.removeAll { $0.actionID == entry.id && $0.accountID == accountID }
        composePrefill = composePrefill(for: email, accountID: accountID)
    }

    /// Only a successful compare-and-cancel reopens compose.
    func undoPendingSend(presentationID: UUID) async -> UndoPendingSendResult {
        guard let captured = pendingSends.first(where: {
            $0.id == presentationID
        }) else { return .nothingPending }
        guard captured.phase == .undoable,
              let actionID = captured.actionID else { return .failed }
        guard pendingSendUndoActionID == nil else { return .failed }
        pendingSendUndoActionID = actionID
        defer {
            if pendingSendUndoActionID == actionID {
                pendingSendUndoActionID = nil
            }
        }
        let input: Data
        do {
            input = try JSONEncoder().encode(UndoSendInput(
                schemaVersion: 1,
                actionID: actionID
            ))
        } catch {
            return .failed
        }
        let requestID = uuid()
        let envelope = await operations.execute(
            id: "undoSend",
            input: input,
            context: MailOperationContext(
                accountID: captured.accountID,
                requestID: requestID,
                actor: .user,
                grantedScope: .draftWrite(accountID: captured.accountID, draftIDs: [])
            )
        )
        guard let pendingIndex = pendingSends.firstIndex(where: {
            $0.id == captured.id
        }) else { return .failed }
        guard case .success(_, let output) = envelope.outcome,
              case .undoSend(let disposition, let email) = output
        else {
            showNotice("Couldn’t undo. Check Message → Outbox.")
            return .failed
        }

        switch disposition {
        case .alreadySent, .notCancelled:
            showNotice("Couldn’t undo. Check delivery in Message → Outbox.")
            if captured.email.threadID?.isEmpty == false {
                var dispatching = captured
                dispatching.phase = .dispatching
                pendingSends[pendingIndex] = dispatching
            } else {
                pendingSends.remove(at: pendingIndex)
            }
            return disposition == .alreadySent ? .alreadySent : .failed
        case .cancelled:
            guard let email else { return .failed }
            pendingSends.remove(at: pendingIndex)
            let prefill = composePrefill(for: email, accountID: captured.accountID)
            composePrefill = prefill
            return .cancelled(prefill)
        }
    }

    func dismissPendingSend(presentationID: UUID) {
        guard let pendingIndex = pendingSends.firstIndex(where: {
            $0.id == presentationID
        }) else { return }
        var pending = pendingSends[pendingIndex]
        guard pending.phase == .scheduling || pending.phase == .undoable else { return }
        guard pendingSendUndoActionID != pending.actionID else { return }
        guard pending.email.threadID?.isEmpty == false else {
            pendingSends.remove(at: pendingIndex)
            return
        }
        pending.phase = .dispatching
        pendingSends[pendingIndex] = pending
    }

    func composePrefill(for email: OutgoingEmail, accountID: String) -> ComposePrefill {
        let draftID = email.draftID ?? "compose:new"
        let draft = DraftRecord(
            draftID: draftID,
            mode: email.threadID == nil ? .compose : .reply,
            threadID: email.threadID,
            replyToRFCMessageID: email.replyToRFCMessageID,
            gmailDraftID: nil,
            to: email.to,
            cc: email.cc,
            bcc: email.bcc,
            subject: email.subject,
            bodyHTML: email.bodyHTML,
            syncState: .dirty,
            updatedAt: Date(),
            attachments: email.attachments
        )
        return ComposePrefill(
            subject: email.subject,
            bodyHTML: email.bodyHTML,
            accountID: accountID,
            draftID: draftID,
            draft: draft,
            fromIdentity: email.fromIdentity
        )
    }

    func removeSentDraftThread(_ threadID: MailThread.ID) {
        guard !threadID.isEmpty else { return }
        if mailbox == .drafts {
            _ = removeThread(threadID)
        } else {
            threadCache[Mailbox.drafts.id]?.removeAll { $0.id == threadID }
        }
    }
}
