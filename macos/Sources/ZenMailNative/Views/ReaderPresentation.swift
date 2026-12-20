// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ReadingPaneView {
    var documentRenderKey: ReadingPaneDocumentCacheKey {
        let remoteImages = !blocksRemoteImages
        return ReadingPaneDocumentCacheKey(
            threadID: renderMetadata.threadID,
            documentRevision: renderMetadata.revision,
            pendingSendStates: renderMetadata.pendingSendStates,
            remoteImages: remoteImages,
            darkMode: rendersEmailDark
        )
    }

    var documentRenderInput: EmailDocumentRenderInput {
        renderMetadata.documentRenderInput(
            remoteImages: !blocksRemoteImages,
            darkMode: rendersEmailDark,
            currentUserEmail: store.activeAccountEmail
        )
    }

    /// Immutable Gmail ids are the reading pane's asset handles. A cold build
    /// still hashes complete content to mint WebKit URLs, but a warm selection
    /// reaches the document cache without rescanning HTML or inline image data.
    var documentAssetKey: EmailDocumentAssetKey? {
        renderMetadata.documentAssetKey(
            remoteImages: !blocksRemoteImages,
            darkMode: rendersEmailDark
        )
    }

    var presentedDocument: EmailHTMLDocument.RenderedDocument? {
        guard let renderedDocumentKey,
              renderedDocumentKey.threadID == store.openedThreadID,
              renderedDocumentKey.threadID == documentRenderKey.threadID,
              renderedDocumentKey.remoteImages == documentRenderKey.remoteImages,
              renderedDocumentKey.darkMode == documentRenderKey.darkMode
        else { return nil }
        // Attachment metadata may produce a newer document revision. Keep the
        // already committed body visible while that same-thread replacement is
        // built; missing images must never turn a readable email into a blank.
        return renderedDocument
    }

    var inlinePendingSends: [PendingSendPresentation] {
        store.pendingSendsForOpenedThread
    }

    var inlinePendingSendStates: [PendingSendRenderState] {
        inlinePendingSends.map(PendingSendRenderState.init)
    }

    var presentsReplyCard: Bool {
        store.isReplyCardVisible && (inlinePendingSends.isEmpty || !store.isSending)
    }

    var inlineReplyPresentation: WebKitWarmer.InlineReplyPresentation {
        let threadID = store.openedThreadID
        let markers = threadID.map { store.collapsedReplyDrafts(threadID: $0) } ?? []
        return WebKitWarmer.InlineReplyPresentation(
            activeMessageID: presentsReplyCard ? store.replyContext?.targetMessageID : nil,
            activeHeight: presentsReplyCard ? max(220, replyEditorSize.height) : 0,
            draftMarkers: markers.map {
                WebKitWarmer.InlineReplyDraftMarker(
                    messageID: $0.targetMessageID,
                    title: $0.markerTitle,
                    preview: $0.preview
                )
            }
        )
    }

    var inlineReplyOverlayVisible: Bool {
        guard presentsReplyCard,
              let activeMessageID = inlineReplyPresentation.activeMessageID,
              let inlineReplyAnchor
        else { return false }
        return inlineReplyAnchor.messageID == activeMessageID
    }

    var inlineReplyOverlayWidth: CGFloat {
        max(320, inlineReplyAnchor?.width ?? replyEditorSize.width)
    }

    var inlineReplyOverlayOffset: CGSize {
        guard let inlineReplyAnchor else {
            return CGSize(width: -10_000, height: 0)
        }
        return CGSize(
            width: replyBodyOrigin.x + inlineReplyAnchor.x,
            height: replyBodyOrigin.y + inlineReplyAnchor.y
        )
    }
}
