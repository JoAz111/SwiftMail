// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension ReplyCardView {
    func chooseAttachments() {
        guard !isSending else { return }
        let panel = NSOpenPanel()
        let descriptor = OutgoingAttachmentAccessibility.openPanel(for: .reply)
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
        OutgoingAttachmentAccessibility.dropTarget(for: .reply, isEnabled: !isSending)
    }

    func ingest(_ urls: [URL]) {
        guard !isSending, let accountID = activeAccountID, let draftID = activeDraftKey else { return }
        let generation = attachmentGeneration
        Task {
            do {
                let added = try await store.stageOutgoingFiles(
                    urls,
                    existing: attachments,
                    accountID: accountID,
                    draftID: draftID
                )
                guard isVisible,
                      !isSending,
                      activeAccountID == accountID,
                      activeDraftKey == draftID,
                      attachmentGeneration == generation
                else {
                    await store.discardOutgoingAttachments(added, accountID: accountID, draftID: draftID)
                    return
                }
                attachments = try await ComposeAttachmentBatchApplication.apply(
                    current: attachments,
                    additions: added,
                    discardAdditions: { additions in
                        await store.discardOutgoingAttachments(
                            additions,
                            accountID: accountID,
                            draftID: draftID
                        )
                    }
                )
                sendError = nil
            } catch {
                guard !isSending else { return }
                let presentation = ComposeAttachmentCompletionContext(
                    generation: generation,
                    accountID: accountID,
                    draftID: draftID
                )
                _ = ComposeSendOwnership.applyIfCurrent(
                    captured: presentation,
                    current: replyPresentationContext,
                    overlayOpen: isVisible
                ) {
                    sendError = "Attachment failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func removeAttachment(_ attachment: OutgoingAttachment) {
        guard !isSending,
              let index = attachments.firstIndex(where: { $0.id == attachment.id })
        else { return }
        attachments.remove(at: index)
    }

    func discard() {
        guard !isSending else { return }
        guard let accountID = activeAccountID, let draftID = activeDraftKey else {
            closeReplyCardForDiscard()
            return
        }
        let identity = activeDraftIdentity
        let localBoundary = closeReplyDraftSession(forceDelete: true)
        attachmentGeneration = UUID()
        attachments = []
        bodyHTML = seededBodyHTML
        seedRecipients()
        closeReplyCardForDiscard()
        _ = DraftEditorLifecycleOrchestrator.cleanupDiscardStaging(
            identity: identity,
            after: localBoundary
        ) {
            await store.discardOutgoingDraftStaging(accountID: accountID, draftID: draftID)
        }
    }

    private func closeReplyCardForDiscard() {
        if store.isTutorialMode {
            // Discard is equivalent to Escape during the walkthrough: rewind
            // to the instruction that can reopen the editor.
            store.tutorialCancelEditor()
        } else {
            store.hideReplyCard()
        }
    }
}
