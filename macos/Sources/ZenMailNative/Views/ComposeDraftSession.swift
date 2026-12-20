// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ComposeView {
    var composeDraftRequest: DraftSaveRequest {
        ComposeDraftPersistenceCapture(
            accountID: composeAccountID ?? "",
            draftID: composeDraftID
        ).request(
            to: RecipientParsing.parse(to),
            cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc),
            subject: subject,
            bodyHTML: currentDraftBodyHTML,
            attachments: attachments
        )
    }

    @MainActor
    private var draftLifecycleOperations: DraftEditorLifecycleOperations {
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

    func startComposeDraftSession(restorationPending: Bool) {
        let baseline = composeDraftRequest
        draftRevisionState.reset(
            baseline: baseline,
            restorationPending: restorationPending
        )
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        draftNotSaved = false
        draftLocalOnly = false
        guard !store.isTutorialMode,
              let identity = activeComposeIdentity else {
            draftSessionTask = nil
            return
        }

        let generation = composeGeneration
        let sessionTask = DraftEditorLifecycleOrchestrator.begin(
            identity: identity,
            takeover: true,
            after: draftTeardownTask,
            operations: draftLifecycleOperations
        )
        draftSessionTask = sessionTask
        Task { @MainActor in
            guard let session = await sessionTask.value,
                  composeGeneration == generation,
                  ui.overlay == .compose,
                  !draftRevisionState.isClosed,
                  activeComposeIdentity == identity,
                  session.key.draftID == identity.draftID else { return }
            draftSession = session
            observeComposeDraftStatus(session, generation: generation)
        }
    }

    func stageComposeUserMutation(_ request: DraftSaveRequest) {
        guard !store.isTutorialMode,
              let snapshot = draftRevisionState.recordUserMutation(request),
              let sessionTask = draftSessionTask else { return }
        _ = DraftEditorLifecycleOrchestrator.stage(
            snapshot,
            in: sessionTask,
            operations: draftLifecycleOperations
        )
    }

    private func observeComposeDraftStatus(
        _ session: DraftAutosaveSession,
        generation: UUID
    ) {
        draftStatusTask?.cancel()
        draftStatusTask = Task { @MainActor in
            let statuses = await store.observeDraftAutosaveStatus(for: session)
            for await status in statuses {
                guard !Task.isCancelled,
                      composeGeneration == generation,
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

    @MainActor
    func restoreComposeDraft(
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    ) async {
        let generation = composeGeneration
        let identity = activeComposeIdentity
        let restoresPersistedDraft = composeRestoresPersistedDraft
        let loadsPreparedForward = composeLoadsPreparedForward
        guard !store.isTutorialMode else { return }
        if loadsPreparedForward {
            _ = await predecessor?.value
            await loadPreparedAttachments()
            return
        }
        guard restoresPersistedDraft, let identity else { return }
        let result = await DraftEditorLifecycleOrchestrator.restore(
            identity: identity,
            after: predecessor,
            operations: draftLifecycleOperations
        ).value
        guard ui.overlay == .compose,
              composeGeneration == generation,
              activeComposeIdentity == identity
        else { return }
        switch result {
        case .persisted(.success(let draft)):
            guard draftRevisionState.canAcceptRestoration else { return }
            if let draft {
                to = draft.to.joined(separator: ", ")
                cc = draft.cc.joined(separator: ", ")
                bcc = draft.bcc.joined(separator: ", ")
                subject = draft.subject
                bodyHTML = draft.bodyHTML
                composeBodyProvenance = .persisted
                showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
                attachments = draft.attachments
            }
            _ = draftRevisionState.acceptRestoration(composeDraftRequest)
        case .persisted(.localFailure), .blocked:
            draftRevisionState.failRestoration()
        case .retained(let snapshot):
            guard draftRevisionState.canAcceptRestoration,
                  snapshot.request.draftID == identity.draftID else { return }
            let draft = snapshot.request
            to = draft.to.joined(separator: ", ")
            cc = draft.cc.joined(separator: ", ")
            bcc = draft.bcc.joined(separator: ", ")
            subject = draft.subject
            bodyHTML = draft.bodyHTML
            composeBodyProvenance = .persisted
            showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
            attachments = draft.attachments
            _ = draftRevisionState.acceptRestoration(composeDraftRequest)
        }
    }

    @discardableResult
    func persistComposeDraft(
        forceDelete: Bool = false
    ) -> Task<DraftEditorLifecycleLocalBoundaryResult, Never>? {
        guard !store.isTutorialMode else { return nil }
        guard let identity = activeComposeIdentity else { return nil }
        guard !draftRevisionState.isClosed else { return draftTeardownTask }
        let close = draftRevisionState.close(
            isEmpty: !hasComposeUserContent,
            forceDelete: forceDelete
        )
        let sessionTask = draftSessionTask
        let predecessor = draftTeardownTask
        if close.deleteDurableDraft {
            if resumableComposeIdentity == identity {
                resumableComposeIdentity = nil
            }
        } else {
            resumableComposeIdentity = identity
        }
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        let teardown = DraftEditorLifecycleOrchestrator.close(
            plan: close,
            identity: identity,
            sessionTask: sessionTask,
            after: predecessor,
            operations: draftLifecycleOperations
        )
        draftTeardownTask = teardown.localBoundary
        return teardown.localBoundary
    }

    func supersedeComposeDraftLifecycle() {
        draftRevisionState.supersede()
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        draftSessionTask = nil
        draftNotSaved = false
        draftLocalOnly = false
        activeComposeIdentity = nil
        resumableComposeIdentity = nil
        composeGeneration = UUID()
    }

    private var hasComposeUserContent: Bool {
        ComposeDraftPersistenceCapture.hasPersistedUserContent(
            composeDraftRequest,
            machineSeedBodyHTML: seededBodyHTML,
            bodyProvenance: composeBodyProvenance
        )
    }

    /// The canonical body persisted by every compose/forward draft path.
    /// `bodyHTML` is exclusively user-owned; the prepared quote is appended
    /// without reprocessing either section.
    private var currentDraftBodyHTML: String {
        forwardBody?.outgoingHTML(userHTML: bodyHTML) ?? bodyHTML
    }
}
