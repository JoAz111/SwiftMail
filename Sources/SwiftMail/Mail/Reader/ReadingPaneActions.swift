// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ReadingPaneView {
    func scrollInlineReplyToViewportBottom() {
        guard inlineReplyOverlayVisible,
              let inlineReplyAnchor,
              readingViewportHeight > 0
        else { return }
        let targetY = InlineReplyViewportPlacement.scrollOffset(
            bodyOriginY: replyBodyOrigin.y,
            anchorY: inlineReplyAnchor.y,
            replyHeight: max(inlineReplyAnchor.height, replyEditorSize.height),
            viewportHeight: readingViewportHeight
        )
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.14)) {
            scrollPosition.scrollTo(y: targetY)
        }
    }

    var replyActions: some View {
        HStack(spacing: 8) {
            Button { store.showReplyCard(mode: .reply) } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            .help("Reply (R)")
            Button { store.showReplyCard(mode: .replyAll) } label: {
                Label("Reply All", systemImage: "arrowshape.turn.up.left.2")
            }
            .help("Reply All (Return)")
            Button { if store.beginForward() { ui.overlay = .compose } } label: {
                Label("Forward", systemImage: "arrowshape.turn.up.right")
            }
            .help("Forward (F)")
        }
        .buttonStyle(.bordered).controlSize(.regular)
        .padding(.horizontal, 24).padding(.vertical, 6)
    }

    func toolbarActions(for thread: MailThread) -> some View {
        HStack(spacing: 3) {
            if let message = summaryMessage, let accountID = store.visibleAccountID,
               settings.ai.summariesEnabled, intelligence.availability == .available {
                ToolbarSummaryControl(isSummarizing: intelligence.isSummarizing) {
                    Task { await intelligence.summarize(message, accountID: accountID) }
                }
                toolbarDivider
            }
            StarToolbarIcon(isStarred: thread.isStarred) {
                _ = store.toggleStarred(threadID: thread.id)
            }
            .id(thread.id)
            ToolbarIcon("archivebox", key: "E", help: "Archive", disabled: !store.allowsInboxTriage) {
                store.archiveThread(id: thread.id)
            }
            ToolbarIcon("clock", key: "H", help: "Snooze") { ui.showSnoozePicker = true }
            ToolbarIcon("envelope", key: "U", help: "Mark unread") {
                _ = store.markThreadUnread(id: thread.id)
            }
            if store.mailbox == .trash {
                ToolbarIcon("tray.and.arrow.up", key: "", help: "Move to Inbox") {
                    _ = store.untrashThread(id: thread.id)
                }
            } else {
                ToolbarIcon("trash", key: "#", help: "Move to Trash") {
                    _ = store.trashThread(id: thread.id)
                }
            }
            toolbarDivider
            ToolbarIcon("arrowshape.turn.up.left", key: "R", help: "Reply") {
                store.showReplyCard(mode: .reply)
            }
            Menu {
                Button("Reply All") { store.showReplyCard(mode: .replyAll) }
                Button("Forward") { if store.beginForward() { ui.overlay = .compose } }
                Divider()
                Button("Labels…") { ui.showLabelPicker = true }
                if thread.followUpDueAt != nil || thread.isFollowUp {
                    Button("Cancel Follow Up") { _ = store.setFollowUpReminder(threadID: thread.id, dueAt: nil) }
                } else {
                    Button("Follow Up If No Reply…") { ui.showFollowUpPicker = true }
                }
                if store.mailbox == .spam {
                    Button("Not Spam") { _ = store.unmarkSpamThread(id: thread.id) }
                } else if store.mailbox != .trash {
                    Button("Mark as Spam") { _ = store.markSpamThread(id: thread.id) }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 27, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More actions").accessibilityLabel("More actions")
        }
    }

    var toolbarDivider: some View {
        Rectangle()
            .fill(AppPalette.border)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 5)
    }

    func presentationHandler(for threadID: String) -> (() -> Void)? {
        guard let key = renderedDocumentKey, key.threadID == threadID, key == documentRenderKey,
              let account = store.visibleAccountID else { return nil }
        return { [store] in
            store.presentedMessage(accountID: account, threadID: threadID, revision: key.documentRevision)
        }
    }

    var blocksRemoteImages: Bool {
        blocksRemoteImages(for: renderMetadata)
    }

    func blocksRemoteImages(for metadata: ReadingPaneRenderMetadata) -> Bool {
        // The scanner decides whether to offer the button. CSP must deny
        // network access even for an image source the scanner did not see.
        metadata.threadID != store.openedThreadID
            || metadata.revision != store.openedDocumentRevision
            || (!ui.loadRemoteImages && allowedImageRevision != metadata.revision)
    }

    var metadataKey: ReadingPaneMetadataKey {
        ReadingPaneMetadataKey(
            threadID: store.openedThreadID,
            revision: store.openedDocumentRevision,
            pendingSendStates: inlinePendingSendStates
        )
    }

    /// On a warm selection, commits metadata and the cached document in this
    /// run-loop turn so `EmailBodyWebView.updateNSView` loads it immediately.
    /// A miss resets to `.empty` and the `.task` chain builds as before.
    @MainActor
    func presentWarmDocumentOrReset() {
        let key = metadataKey
        let messages = store.openedMessages
        let warm = ReadingPaneWarmPresentation.resolve(
            threadID: key.threadID,
            revision: key.revision,
            accountID: store.visibleAccountID,
            messages: messages,
            fallbackHTML: "",
            attachmentsByMessageID: Dictionary(uniqueKeysWithValues: messages.map {
                ($0.id, store.attachments(forMessage: $0.id))
            }),
            pendingSends: inlinePendingSends,
            darkMode: rendersEmailDark,
            remoteImages: { metadata in !blocksRemoteImages(for: metadata) }
        )
        guard let warm else {
            renderMetadata = .empty
            return
        }
        renderMetadata = warm.metadata
        renderedDocument = warm.document
        renderedDocumentKey = documentRenderKey
    }

    @MainActor
    func rebuildRenderMetadata() async {
        let key = metadataKey
        // The warm selection path already committed this exact snapshot.
        guard renderMetadata.threadID != key.threadID
            || renderMetadata.revision != key.revision
            || renderMetadata.pendingSendStates != key.pendingSendStates
        else { return }
        let messages = store.openedMessages
        let fallbackHTML = messages.isEmpty ? (store.openedThread?.bodyHTML ?? "") : ""
        let accountID = store.visibleAccountID
        let pendingSends = inlinePendingSends
        let attachmentsByMessageID = Dictionary(uniqueKeysWithValues: messages.map {
            ($0.id, store.attachments(forMessage: $0.id))
        })
        let metadata = await Task.detached(priority: .userInitiated) {
            ReadingPaneRenderMetadata.make(
                threadID: key.threadID,
                revision: key.revision,
                accountID: accountID,
                messages: messages,
                fallbackHTML: fallbackHTML,
                attachmentsByMessageID: attachmentsByMessageID,
                pendingSends: pendingSends
            )
        }.value
        guard !Task.isCancelled, key == metadataKey else { return }
        renderMetadata = metadata
    }

    func renderEmailDocument() async {
        let key = documentRenderKey
        guard renderedDocumentKey != key else { return }
        let input = documentRenderInput
        AppSignposts.openRenderStarted()
        let document = await EmailDocumentRenderCache.shared.document(
            for: input,
            assetKey: documentAssetKey
        )
        AppSignposts.openRenderCompleted()
        guard !Task.isCancelled, key == documentRenderKey else { return }
        renderedDocument = document
        renderedDocumentKey = key
    }
}
