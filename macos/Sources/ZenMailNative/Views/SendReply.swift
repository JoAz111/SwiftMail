// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ReplyCardView {
    func send() {
        guard !isSending,
              let context = replyContext,
              let accountID = activeAccountID,
              let presentation = replyPresentationContext
        else { return }
        guard context.mode != .replyAll || context.recipientEnvelopeAvailable else {
            sendError = "Recipient details are not ready. Close and reopen Reply All."
            return
        }
        guard !recipientEnvelopeConflict else {
            sendError = "Recipients changed in this message. Close and reopen the reply to review them."
            return
        }
        guard let fromIdentity = SendAsIdentitySelection.canonicalSelection(
            selectedFromIdentity,
            in: authenticatedFromIdentities
        ) else {
            sendError = "Choose an authenticated From address"
            return
        }
        for field in [to, cc, bcc] {
            if let bad = RecipientParsing.firstInvalid(in: field) {
                sendError = "Invalid address: \(bad)"
                return
            }
        }
        let toEmails = RecipientParsing.parse(to)
        guard !toEmails.isEmpty else {
            sendError = "Add at least one recipient"
            return
        }
        sendError = nil
        isSending = true
        ComposeEditorFocus.endEditing(bodyEditor?.webView)
        let email = OutgoingEmail(
            to: toEmails, cc: RecipientParsing.parse(cc), bcc: RecipientParsing.parse(bcc),
            subject: context.subject,
            bodyHTML: ReplyBuilder.outgoingHTML(userHTML: bodyHTML, context: context),
            fromIdentity: fromIdentity,
            replyToRFCMessageID: context.replyToRFCMessageID, threadID: context.threadID,
            draftID: activeDraftKey, attachments: attachments
        )
        Task {
            await SendPresentationCompletion.run(
                captured: presentation,
                operation: {
                    _ = try await store.sendWithUndo(
                        email,
                        accountID: accountID,
                        delaySeconds: settings.undoSendDelaySeconds
                    )
                },
                current: { replyPresentationContext },
                onSuccess: {
                    if let identity = activeDraftIdentity {
                        store.removeCollapsedReplyDraft(slot: identity.slot)
                    }
                    supersedeReplyDraftLifecycle()
                    bodyHTML = ""
                    if !store.isTutorialMode { store.hideReplyCard() }
                },
                onFailure: { error in
                    sendError = "Send failed: \(error.localizedDescription)"
                    _ = ComposeEditorFocus.restoreEditing(bodyEditor?.webView)
                },
                onFinish: { isSending = false }
            )
        }
    }

    func selectFromIdentity(_ identity: SendAsIdentity) {
        guard let identity = SendAsIdentitySelection.canonicalSelection(
            identity,
            in: authenticatedFromIdentities
        ) else { return }
        guard identity.id.caseInsensitiveCompare(selectedFromIdentity?.id ?? "") != .orderedSame else { return }
        let replacementFooter = ComposeChrome.signatureFooter(
            signatureHTML: identity.signatureHTML
        )
        selectedFromIdentity = identity
        guard let replacement = ComposeChrome.replacingSignatureFooter(
            in: bodyHTML,
            injectedFooter: injectedSignatureFooter,
            replacementFooter: replacementFooter
        ) else {
            // User edits win over account settings: a changed signature is no
            // longer recognizable as machine-owned and must remain untouched.
            injectedSignatureFooter = nil
            return
        }
        bodyHTML = replacement
        seededBodyHTML = replacement
        injectedSignatureFooter = replacementFooter
        if let replyDraftRequest,
           draftRevisionState.establishProgrammaticBaseline(replyDraftRequest) {
            seededDraftRequest = replyDraftRequest
        }
    }

    var replyPresentationContext: ComposeAttachmentCompletionContext? {
        guard isVisible,
              let accountID = activeAccountID,
              let draftID = activeDraftKey
        else { return nil }
        return ComposeAttachmentCompletionContext(
            generation: attachmentGeneration,
            accountID: accountID,
            draftID: draftID
        )
    }

    @MainActor
    func restoreReplyDraft(
        identity: DraftEditorLifecycleIdentity,
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    ) async {
        let generation = attachmentGeneration
        guard !store.isTutorialMode else { return }
        let result = await DraftEditorLifecycleOrchestrator.restore(
            identity: identity,
            after: predecessor,
            operations: draftLifecycleOperations
        ).value
        guard activeDraftIdentity == identity,
              attachmentGeneration == generation,
              isVisible
        else { return }
        switch result {
        case .persisted(.success(let draft)):
            guard draftRevisionState.canAcceptRestoration else { return }
            if let draft {
                to = draft.to.joined(separator: ", ")
                cc = draft.cc.joined(separator: ", ")
                bcc = draft.bcc.joined(separator: ", ")
                bodyHTML = draft.bodyHTML
                attachments = (try? ComposeAttachmentMerge.merge(
                    current: attachments,
                    additions: draft.attachments
                )) ?? attachments
            }
            if let replyDraftRequest {
                _ = draftRevisionState.acceptRestoration(replyDraftRequest)
            }
        case .persisted(.localFailure), .blocked:
            draftRevisionState.failRestoration()
        case .retained(let snapshot):
            guard draftRevisionState.canAcceptRestoration,
                  snapshot.request.draftID == identity.draftID else { return }
            let draft = snapshot.request
            to = draft.to.joined(separator: ", ")
            cc = draft.cc.joined(separator: ", ")
            bcc = draft.bcc.joined(separator: ", ")
            bodyHTML = draft.bodyHTML
            attachments = (try? ComposeAttachmentMerge.merge(
                current: attachments,
                additions: draft.attachments
            )) ?? attachments
            if let replyDraftRequest {
                _ = draftRevisionState.acceptRestoration(replyDraftRequest)
            }
        }
    }

    var hasReplyUserContent: Bool {
        guard let current = replyDraftRequest,
              let baseline = seededDraftRequest else { return false }
        return ReplyDraftPersistenceCapture.hasPersistedUserContent(
            current: current,
            baseline: baseline
        )
    }

    private func supersedeReplyDraftLifecycle() {
        draftRevisionState.supersede()
        draftStatusTask?.cancel()
        draftStatusTask = nil
        draftSession = nil
        draftSessionTask = nil
        draftNotSaved = false
        draftLocalOnly = false
        if let identity = activeDraftIdentity,
           resumableReplyIdentities[identity.slot] == identity {
            resumableReplyIdentities.removeValue(forKey: identity.slot)
        }
        activeDraftIdentity = nil
        activeDraftKey = nil
        seededDraftRequest = nil
        attachmentGeneration = UUID()
    }
}
