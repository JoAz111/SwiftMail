// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ComposeView {
    /// Validate the form, hand the email to the backend, and reset on success.
    /// Failures keep the draft on screen with the error next to Send.
    func send(allowingEmptySubject: Bool = false) {
        guard !isSending else { return }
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
        guard let fromIdentity = SendAsIdentitySelection.canonicalSelection(
            selectedFromIdentity,
            in: authenticatedFromIdentities
        ) else {
            sendError = "Choose an authenticated From address"
            return
        }
        if !allowingEmptySubject, Self.requiresEmptySubjectConfirmation(subject) {
            showEmptySubjectConfirmation = true
            return
        }
        sendError = nil
        isSending = true
        guard let context = attachmentContext else {
            isSending = false
            sendError = "Send failed: No account selected"
            return
        }
        let capture = ComposeSendCapture(
            context: context, to: toEmails, cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc), subject: subject, bodyHTML: bodyHTML,
            fromIdentity: fromIdentity
        )
        guard store.beginComposeSend(context) else {
            isSending = false
            return
        }
        ComposeEditorFocus.endEditing(bodyEditor?.webView)
        let pendingPreparation = preparationLoadTask
        Task { await deliver(capture, after: pendingPreparation) }
    }

    private func resetFields() {
        preparationLoadTask?.cancel()
        preparationLoadTask = nil
        to = ""; cc = ""; bcc = ""; subject = ""; bodyHTML = ""
        showCcBcc = false; showLinkField = false; linkURL = ""; sendError = nil
        suggestions = []; selectedSuggestionIndex = 0
        seededBodyHTML = ""
        composeBodyProvenance = .machineSeed
        attachments = []
        removedAttachmentIDs = []
        attachmentPreparationFailed = false
        forwardBody = nil
        selectedFromIdentity = nil
        injectedSignatureFooter = nil
        showEmptySubjectConfirmation = false
        isSending = false
        composeAccountID = nil
        composeDraftID = "compose:new"
        activeComposeIdentity = nil
        composeRestoresPersistedDraft = false
        composeLoadsPreparedForward = false
        focusToField()
    }

    func seedComposeFields() {
        resetFields()
        composeGeneration = UUID()

        if store.isTutorialMode {
            composeAccountID = store.composeAccountID
            to = "friend@example.com"
            subject = "Hello from SwiftMail"
            selectedFromIdentity = SendAsIdentitySelection.defaultIdentity(in: authenticatedFromIdentities)
            startComposeDraftSession(restorationPending: false)
            focusBodyEditor()
            return
        }

        if let prefill = store.composePrefill {
            applyPrefill(prefill)
            return
        }

        composeAccountID = store.composeAccountID
        if let accountID = composeAccountID {
            let identity: DraftEditorLifecycleIdentity
            if let resumableComposeIdentity,
               resumableComposeIdentity.accountID == accountID {
                identity = resumableComposeIdentity
                composeRestoresPersistedDraft = true
            } else {
                identity = DraftEditorLifecycleOrchestrator.freshIdentity(
                    accountID: accountID,
                    slot: .compose,
                    prefix: "compose"
                )
            }
            activeComposeIdentity = identity
            composeDraftID = identity.draftID
        }

        seedSelectedIdentityAndBody()
        startComposeDraftSession(restorationPending: composeRestoresPersistedDraft)
        focusToField()
    }

    private func seedSelectedIdentityAndBody() {
        selectedFromIdentity = SendAsIdentitySelection.defaultIdentity(in: authenticatedFromIdentities)
        let signatureHTML = selectedFromIdentity?.signatureHTML ?? settings.primarySignatureHTML
        injectedSignatureFooter = ComposeChrome.signatureFooter(
            signatureHTML: signatureHTML
        )
        seededBodyHTML = ComposeChrome.composeInitialContent(
            signatureHTML: signatureHTML
        )
        bodyHTML = seededBodyHTML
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
            // The user edited the injected signature. Keep their HTML intact
            // and stop treating any suffix as machine-owned on later changes.
            injectedSignatureFooter = nil
            return
        }
        bodyHTML = replacement
        forwardBody?.userHTML = replacement
        seededBodyHTML = replacement
        injectedSignatureFooter = replacementFooter
        draftRevisionState.establishProgrammaticBaseline(composeDraftRequest)
    }

    private func deliver(_ capture: ComposeSendCapture, after pendingPreparation: Task<Void, Never>?) async {
        defer {
            store.finishComposeSend(capture.context)
            _ = ComposeSendOwnership.applyIfCurrent(
                captured: capture.context,
                current: attachmentContext,
                overlayOpen: ui.overlay == .compose
            ) { isSending = false }
        }
        do {
            let attachmentSnapshot = await ComposeAttachmentSendSnapshot.capture(
                after: pendingPreparation,
                attachments: { attachments }
            )
            guard !attachmentPreparationFailed else { throw OutgoingAttachmentError.unavailable }
            guard ui.overlay == .compose,
                  let currentContext = attachmentContext,
                  capture.context.matches(currentContext)
            else { throw CancellationError() }
            let email = capture.email(forwardBody: forwardBody, attachments: attachmentSnapshot)
            _ = try await store.sendWithUndo(
                email,
                accountID: capture.context.accountID,
                delaySeconds: settings.undoSendDelaySeconds
            )
            _ = ComposeSendOwnership.applyIfCurrent(
                captured: capture.context,
                current: attachmentContext,
                overlayOpen: ui.overlay == .compose
            ) {
                supersedeComposeDraftLifecycle()
                resetFields()
                ui.closeOverlay()
            }
        } catch {
            _ = ComposeSendOwnership.applyIfCurrent(
                captured: capture.context,
                current: attachmentContext,
                overlayOpen: ui.overlay == .compose
            ) {
                isSending = false
                sendError = "Send failed: \(error.localizedDescription)"
                _ = ComposeEditorFocus.restoreEditing(bodyEditor)
            }
        }
    }

    private func applyPrefill(_ prefill: ComposePrefill) {
        composeAccountID = prefill.accountID ?? store.composeAccountID
        if let accountID = composeAccountID {
            let draftID = prefill.draftID == "compose:new"
                ? DraftEditorLifecycleOrchestrator.freshIdentity(
                    accountID: accountID,
                    slot: .compose,
                    prefix: "compose"
                ).draftID
                : prefill.draftID
            activeComposeIdentity = DraftEditorLifecycleIdentity(
                accountID: accountID,
                draftID: draftID,
                slot: .compose
            )
            composeDraftID = draftID
        }
        if let draft = prefill.draft {
            to = draft.to.joined(separator: ", ")
            cc = draft.cc.joined(separator: ", ")
            bcc = draft.bcc.joined(separator: ", ")
            subject = draft.subject
            bodyHTML = draft.bodyHTML
            seededBodyHTML = draft.bodyHTML
            composeBodyProvenance = .persisted
            attachments = draft.attachments
            showCcBcc = !draft.cc.isEmpty || !draft.bcc.isEmpty
            selectedFromIdentity = SendAsIdentitySelection.canonicalSelection(
                prefill.fromIdentity,
                in: authenticatedFromIdentities
            ) ?? SendAsIdentitySelection.defaultIdentity(in: authenticatedFromIdentities)
            injectedSignatureFooter = nil
            composeRestoresPersistedDraft = true
            store.composePrefill = nil
            startComposeDraftSession(restorationPending: true)
            focusToField()
            return
        }
        to = prefill.to.joined(separator: ", ")
        cc = prefill.cc.joined(separator: ", ")
        showCcBcc = !prefill.cc.isEmpty
        subject = prefill.subject
        seedSelectedIdentityAndBody()
        forwardBody = ComposeForwardBodyState(
            userHTML: bodyHTML,
            quotedHTML: prefill.bodyHTML,
            plainTextPreview: prefill.bodyPreview
        )
        composeLoadsPreparedForward = prefill.draftID.hasPrefix("forward:")
        store.composePrefill = nil
        startComposeDraftSession(restorationPending: composeLoadsPreparedForward)
    }
}
