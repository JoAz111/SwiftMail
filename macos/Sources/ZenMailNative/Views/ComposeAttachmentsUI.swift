// SPDX-License-Identifier: MIT

import SwiftUI
import InfomaniakRichHTMLEditor
import AppKit
import UniformTypeIdentifiers

extension ComposeView {
    @MainActor
    func loadPreparedAttachments() async {
        guard let context = attachmentContext else { return }
        do {
            let prepared = try await store.consumePreparedForward(
                accountID: context.accountID,
                draftID: context.draftID
            )
            guard ui.overlay == .compose,
                  let currentContext = attachmentContext,
                  context.matches(currentContext)
            else {
                await store.discardOutgoingAttachments(
                    prepared.attachments,
                    accountID: context.accountID,
                    draftID: context.draftID
                )
                return
            }
            guard draftRevisionState.canAcceptRestoration else {
                await store.discardOutgoingAttachments(
                    prepared.attachments,
                    accountID: context.accountID,
                    draftID: context.draftID
                )
                return
            }
            let merged = try await ComposeAttachmentBatchApplication.apply(
                current: attachments,
                additions: prepared.attachments,
                removedIDs: removedAttachmentIDs,
                discardAdditions: { additions in
                    await store.discardOutgoingAttachments(
                        additions,
                        accountID: context.accountID,
                        draftID: context.draftID
                    )
                }
            )
            let rejected = prepared.attachments.filter { removedAttachmentIDs.contains($0.id) }
            if !prepared.quotedHTML.isEmpty {
                forwardBody?.replaceMachineQuote(
                    html: prepared.quotedHTML,
                    plainTextPreview: prepared.plainTextPreview
                )
            }
            attachments = merged
            await store.discardOutgoingAttachments(
                rejected,
                accountID: context.accountID,
                draftID: context.draftID
            )
            _ = draftRevisionState.acceptRestoration(composeDraftRequest)
        } catch {
            guard ui.overlay == .compose,
                  let currentContext = attachmentContext,
                  context.matches(currentContext)
            else { return }
            draftRevisionState.failRestoration()
            attachmentPreparationFailed = true
            sendError = "Attachment failed: \(error.localizedDescription)"
        }
    }

    func chooseAttachments() {
        guard !isSending else { return }
        let panel = NSOpenPanel()
        let descriptor = OutgoingAttachmentAccessibility.openPanel(for: .compose)
        panel.title = descriptor.title
        panel.prompt = descriptor.prompt
        panel.message = descriptor.message
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK else { return }
        ingest(panel.urls)
    }

    var attachmentDropDescriptor: OutgoingAttachmentControlDescriptor {
        OutgoingAttachmentAccessibility.dropTarget(for: .compose, isEnabled: !isSending)
    }

    func ingest(_ urls: [URL]) {
        guard !isSending else { return }
        guard let context = attachmentContext else {
            sendError = "No account selected"
            return
        }
        Task {
            do {
                let added = try await store.stageOutgoingFiles(
                    urls,
                    existing: attachments,
                    accountID: context.accountID,
                    draftID: context.draftID
                )
                guard ui.overlay == .compose,
                      !isSending,
                      let currentContext = attachmentContext,
                      context.matches(currentContext)
                else {
                    await store.discardOutgoingAttachments(
                        added,
                        accountID: context.accountID,
                        draftID: context.draftID
                    )
                    return
                }
                attachments = try await ComposeAttachmentBatchApplication.apply(
                    current: attachments,
                    additions: added,
                    discardAdditions: { additions in
                        await store.discardOutgoingAttachments(
                            additions,
                            accountID: context.accountID,
                            draftID: context.draftID
                        )
                    }
                )
                sendError = nil
            } catch {
                guard !isSending else { return }
                _ = ComposeSendOwnership.applyIfCurrent(
                    captured: context,
                    current: attachmentContext,
                    overlayOpen: ui.overlay == .compose
                ) {
                    sendError = "Attachment failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func discard() {
        guard !isSending else { return }
        let context = attachmentContext
        let identity = activeComposeIdentity
        preparationLoadTask?.cancel()
        preparationLoadTask = nil
        let localBoundary = persistComposeDraft(forceDelete: true)
        composeGeneration = UUID()
        attachments = []
        to = ""; cc = ""; bcc = ""; subject = ""; bodyHTML = seededBodyHTML
        if store.isTutorialMode {
            // Match Escape recovery: a tutorial discard must return to the C
            // step instead of leaving Send Compose with no visible editor.
            store.tutorialCancelEditor()
        }
        ui.closeOverlay()
        if let context {
            _ = DraftEditorLifecycleOrchestrator.cleanupDiscardStaging(
                identity: identity,
                after: localBoundary
            ) {
                await store.discardOutgoingDraftStaging(
                    accountID: context.accountID,
                    draftID: context.draftID
                )
            }
        }
    }

    func closeForAccessibilityEscape() {
        guard !isSending else { return }
        if store.isTutorialMode {
            store.tutorialCancelEditor()
        }
        ui.closeOverlay()
    }

    var attachmentContext: ComposeAttachmentCompletionContext? {
        guard let composeAccountID else { return nil }
        return ComposeAttachmentCompletionContext(
            generation: composeGeneration,
            accountID: composeAccountID,
            draftID: composeDraftID
        )
    }

    func removeAttachment(_ attachment: OutgoingAttachment) {
        guard !isSending,
              let index = attachments.firstIndex(where: { $0.id == attachment.id })
        else { return }
        attachments.remove(at: index)
        removedAttachmentIDs.insert(attachment.id)
    }

    func focusToField() {
        let generation = composeGeneration
        subjectFocused = false
        DispatchQueue.main.async {
            guard ui.overlay == .compose, composeGeneration == generation else { return }
            focusedRecipientField = .to
        }
    }

    func focusBodyEditor() {
        let generation = composeGeneration
        focusedRecipientField = nil
        subjectFocused = false
        editorFocus.requestFocus(script: Self.focusEditorScript) {
            ComposeSendOwnership.applyIfCurrent(
                captured: focusContext(for: generation),
                current: focusContext(for: composeGeneration),
                overlayOpen: ui.overlay == .compose
            ) {}
        }
    }

    private func focusContext(
        for generation: UUID
    ) -> ComposeAttachmentCompletionContext {
        // Tutorial compose has no account, but still needs generation-owned
        // editor focus. Empty is a local focus sentinel, never an engine scope.
        ComposeAttachmentCompletionContext(
            generation: generation,
            accountID: composeAccountID ?? "",
            draftID: composeDraftID
        )
    }

    func applyLink() {
        if let url = ComposeChrome.normalizedURL(from: linkURL) {
            attributes.addLink(url: url)
        }
        linkURL = ""
        showLinkField = false
    }
}
