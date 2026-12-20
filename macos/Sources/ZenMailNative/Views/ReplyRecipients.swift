// SPDX-License-Identifier: MIT

import SwiftUI
import InfomaniakRichHTMLEditor
import AppKit

extension ReplyCardView {
    /// Full reset when the card first appears: recipients from the reply
    /// context, and the editor seeded with the signature
    /// (skipped in the tutorial, which wants a blank slate to type into).
    func prefill(after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>? = nil) {
        guard let context = replyContext else { return }
        let mode: DraftMode = context.mode == .replyAll ? .replyAll : .reply
        let accountID = store.composeAccountID
        let slot = DraftEditorSlot.reply(
            threadID: context.threadID ?? context.subject,
            mode: mode,
            targetMessageID: context.targetMessageID
        )
        let identity = replyIdentity(for: context, accountID: accountID, slot: slot)
        activeDraftIdentity = identity
        activeDraftKey = identity?.draftID
        activeDraftMode = mode
        activeThreadID = context.threadID
        activeReplyToRFCMessageID = context.replyToRFCMessageID
        activeSubject = context.subject
        activeAccountID = accountID
        attachments = []
        attachmentGeneration = UUID()
        sendError = nil
        showRecipients = false
        showCcBcc = false
        showLinkField = false
        showQuotedMessage = false
        linkURL = ""
        selectedFromIdentity = SendAsIdentitySelection.defaultIdentity(
            in: authenticatedFromIdentities,
            addressedRecipients: context.addressedRecipients
        )
        let signatureHTML = selectedFromIdentity?.signatureHTML ?? settings.primarySignatureHTML
        injectedSignatureFooter = store.isTutorialMode
            ? nil
            : ComposeChrome.signatureFooter(signatureHTML: signatureHTML)
        seededBodyHTML = store.isTutorialMode
            ? ""
            : ComposeChrome.composeInitialContent(signatureHTML: signatureHTML)
        seedRecipients(from: context)
        bodyHTML = seededBodyHTML
        seededDraftRequest = replyDraftRequest
        startReplyDraftSession(after: predecessor)
        if replyRestoresPersistedDraft, let identity {
            Task {
                await restoreReplyDraft(identity: identity, after: predecessor)
            }
        }
        focusBodyEditor()
    }

    func seedRecipients() {
        guard let context = replyContext else { return }
        seedRecipients(from: context)
    }

    func seedRecipients(from context: ReplyContext) {
        to = context.to.joined(separator: ", ")
        cc = context.cc.joined(separator: ", ")
        bcc = ""
        appliedRecipientSeed = ReplyRecipientSeed(context: context)
        recipientEnvelopeConflict = false
    }

    func refreshAutomaticRecipients(with refreshedSeed: ReplyRecipientSeed) {
        guard let appliedRecipientSeed else {
            if let context = replyContext {
                seedRecipients(from: context)
            }
            return
        }
        guard refreshedSeed.mode == appliedRecipientSeed.mode,
              refreshedSeed.targetMessageID == appliedRecipientSeed.targetMessageID,
              refreshedSeed != appliedRecipientSeed else { return }
        let currentTo = RecipientParsing.parse(to)
        let currentCc = RecipientParsing.parse(cc)
        let currentBcc = RecipientParsing.parse(bcc)
        guard appliedRecipientSeed.matchesCurrent(
            to: currentTo,
            cc: currentCc,
            bcc: currentBcc
        ) else {
            recipientEnvelopeConflict = true
            sendError = "Recipients changed in this message. Close and reopen the reply to review them."
            return
        }
        guard let context = replyContext else { return }
        seedRecipients(from: context)
    }

    func applyLink() {
        if let url = ComposeChrome.normalizedURL(from: linkURL) {
            attributes.addLink(url: url)
        }
        linkURL = ""
        showLinkField = false
    }

    func focusBodyEditor() {
        guard let presentation = replyPresentationContext else { return }
        editorFocus.requestFocus(script: Self.focusEditorScript) {
            ComposeSendOwnership.applyIfCurrent(
                captured: presentation,
                current: replyPresentationContext,
                overlayOpen: isVisible
            ) {}
        }
    }

    private func replyIdentity(
        for context: ReplyContext, accountID: String?, slot: DraftEditorSlot
    ) -> DraftEditorLifecycleIdentity? {
        let identity: DraftEditorLifecycleIdentity?
        if let accountID {
            if !store.isTutorialMode,
               let resumable = resumableReplyIdentities[slot],
               resumable.accountID == accountID {
                identity = resumable
                replyRestoresPersistedDraft = true
            } else if !store.isTutorialMode,
                      let threadID = context.threadID,
                      let targetMessageID = context.targetMessageID,
                      let retained = store.collapsedReplyDraft(
                          threadID: threadID,
                          targetMessageID: targetMessageID
                      ),
                      retained.accountID == accountID,
                      retained.slot == slot {
                identity = DraftEditorLifecycleIdentity(
                    accountID: accountID,
                    draftID: retained.draftID,
                    slot: slot
                )
                replyRestoresPersistedDraft = true
            } else {
                identity = DraftEditorLifecycleOrchestrator.freshIdentity(
                    accountID: accountID,
                    slot: slot,
                    prefix: "reply"
                )
                replyRestoresPersistedDraft = false
            }
        } else {
            identity = nil
            replyRestoresPersistedDraft = false
        }
        return identity
    }
}
