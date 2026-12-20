// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

struct ReplyDraftPersistenceCapture: Equatable, Sendable {
    let draftID: String
    let mode: DraftMode
    let threadID: String?
    let replyToRFCMessageID: String?
    let subject: String

    func request(
        to: [String],
        cc: [String],
        bcc: [String],
        bodyHTML: String,
        attachments: [OutgoingAttachment]
    ) -> DraftSaveRequest {
        DraftSaveRequest(
            draftID: draftID,
            mode: mode,
            threadID: threadID,
            replyToRFCMessageID: replyToRFCMessageID,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            bodyHTML: bodyHTML,
            attachments: attachments
        )
    }

    static func hasPersistedUserContent(
        current: DraftSaveRequest,
        baseline: DraftSaveRequest
    ) -> Bool {
        current.to != baseline.to
            || current.cc != baseline.cc
            || current.bcc != baseline.bcc
            || current.bodyHTML != baseline.bodyHTML
            || current.attachments != baseline.attachments
    }
}

extension ReplyCardView {
    var replyDraftRequest: DraftSaveRequest? {
        guard let draftID = activeDraftKey else { return nil }
        return ReplyDraftPersistenceCapture(
            draftID: draftID,
            mode: activeDraftMode,
            threadID: activeThreadID,
            replyToRFCMessageID: activeReplyToRFCMessageID,
            subject: activeSubject
        ).request(
            to: RecipientParsing.parse(to),
            cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc),
            bodyHTML: bodyHTML,
            attachments: attachments
        )
    }

    @MainActor
    var draftLifecycleOperations: DraftEditorLifecycleOperations {
        DraftEditorLifecycleOperations(
            begin: { accountID, draftID, slot, takeover in
                await store.beginDraftAutosave(
                    accountID: accountID,
                    draftID: draftID,
                    slot: slot,
                    takeover: takeover
                )
            },
            stage: { snapshot, session in
                await store.stageDraftAutosave(snapshot, in: session)
            },
            flush: { session in
                await store.flushDraftAutosave(session)
            },
            restore: { draftID, accountID in
                await store.restoreDraft(id: draftID, accountID: accountID)
            },
            retire: { session, reason in
                await store.retireDraftAutosave(session, reason: reason)
            },
            delete: { draftID, accountID in
                _ = await store.deleteDraft(id: draftID, accountID: accountID).value
            }
        )
    }

    func startReplyDraftSession(
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>? = nil
    ) {
        guard let baseline = replyDraftRequest else { return }
        draftRevisionState.reset(
            baseline: baseline,
            restorationPending: replyRestoresPersistedDraft
        )
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        draftNotSaved = false
        draftLocalOnly = false
        guard !store.isTutorialMode,
              let identity = activeDraftIdentity else {
            draftSessionTask = nil
            return
        }

        let generation = attachmentGeneration
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: predecessor,
            operations: draftLifecycleOperations
        )
        draftSessionTask = sessionTask
        Task { @MainActor in
            guard let session = await sessionTask.value,
                  attachmentGeneration == generation,
                  isVisible,
                  !draftRevisionState.isClosed,
                  activeDraftIdentity == identity,
                  session.key.draftID == identity.draftID else { return }
            draftSession = session
            observeReplyDraftStatus(session, generation: generation)
        }
    }

    func stageReplyUserMutation(_ request: DraftSaveRequest) {
        guard !store.isTutorialMode,
              let snapshot = draftRevisionState.recordUserMutation(request),
              let sessionTask = draftSessionTask else { return }
        _ = DraftEditorLifecycleOrchestrator.stage(
            snapshot,
            in: sessionTask,
            operations: draftLifecycleOperations
        )
    }

    private func observeReplyDraftStatus(
        _ session: DraftAutosaveSession,
        generation: UUID
    ) {
        draftStatusTask?.cancel()
        draftStatusTask = Task { @MainActor in
            let statuses = await store.observeDraftAutosaveStatus(for: session)
            for await status in statuses {
                guard !Task.isCancelled,
                      attachmentGeneration == generation,
                      draftSession == session else { return }
                switch status {
                case .localSaveFailed:
                    draftNotSaved = true
                case .localSaveRecovered:
                    draftNotSaved = false
                case .remoteSave(let saved):
                    draftLocalOnly = !saved
                }
            }
        }
    }

    @discardableResult
    func closeReplyDraftSession(
        forceDelete: Bool = false
    ) -> Task<DraftEditorLifecycleLocalBoundaryResult, Never>? {
        guard !store.isTutorialMode,
              let identity = activeDraftIdentity else { return nil }
        guard !draftRevisionState.isClosed else { return draftTeardownTask }
        let close = draftRevisionState.close(
            isEmpty: !hasReplyUserContent,
            forceDelete: forceDelete
        )
        let sessionTask = draftSessionTask
        let previousTeardown = draftTeardownTask
        if close.deleteDurableDraft {
            if resumableReplyIdentities[identity.slot] == identity {
                resumableReplyIdentities.removeValue(forKey: identity.slot)
            }
            store.removeCollapsedReplyDraft(slot: identity.slot)
        } else {
            resumableReplyIdentities[identity.slot] = identity
            if let presentation = collapsedDraftPresentation(for: identity) {
                store.retainCollapsedReplyDraft(presentation)
            }
        }
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: close,
            identity: identity,
            sessionTask: sessionTask,
            after: previousTeardown,
            operations: draftLifecycleOperations
        )
        draftTeardownTask = teardown.localBoundary
        return teardown.localBoundary
    }

    private func collapsedDraftPresentation(
        for identity: DraftEditorLifecycleIdentity
    ) -> CollapsedReplyDraft? {
        guard case .reply(let threadID, let mode, let targetMessageID) = identity.slot,
              let targetMessageID
        else { return nil }
        let recipient = ReplyRecipientSummary.recipientList(
            to: RecipientParsing.parse(to),
            cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc),
            displayNames: replyContext?.recipientDisplayNames ?? [:]
        )
        let plainText = MailPlainTextAlternative.make(from: bodyHTML)
        let preview = plainText
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return CollapsedReplyDraft(
            accountID: identity.accountID,
            draftID: identity.draftID,
            slot: identity.slot,
            threadID: threadID,
            targetMessageID: targetMessageID,
            mode: mode,
            recipientSummary: recipient,
            preview: String(preview.prefix(120))
        )
    }

    func transitionReplyMode() {
        let teardown = closeReplyDraftSession()
        prefill(after: teardown)
    }
}
