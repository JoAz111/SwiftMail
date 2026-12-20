// SPDX-License-Identifier: MIT

// Presents an opened conversation, its attachments, and the persistent inline reply card.
// Message loading and actions remain in `MailStore`; HTML isolation stays in the rendering
// pipeline, while this file coordinates view-local sizing, avatar, download, and draft state.

import SwiftUI
import InfomaniakRichHTMLEditor
import AppKit
import UniformTypeIdentifiers

struct ReadingPaneDocumentCacheKey: Equatable {
    let threadID: MailThread.ID?
    let documentRevision: UInt64
    let pendingSendStates: [PendingSendRenderState]
    let remoteImages: Bool
    let darkMode: Bool
}

enum InlineReplyViewportPlacement {
    static func scrollOffset(
        bodyOriginY: CGFloat,
        anchorY: CGFloat,
        replyHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return max(0, bodyOriginY + anchorY + replyHeight - viewportHeight)
    }
}

private struct ReadingPaneMetadataKey: Equatable {
    let threadID: MailThread.ID?
    let revision: UInt64
    let pendingSendStates: [PendingSendRenderState]
}

private struct ReplyQuoteRenderInput: Equatable, Sendable {
    let targetMessageID: MailMessage.ID?
    let bodyHTML: String
    let inlineImageResources: [String: EmailInlineImageResource]
    let darkMode: Bool
}

enum ReplyQuoteRenderWorker {
    static func render(
        priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () async -> EmailHTMLDocument.RenderedDocument
    ) async -> EmailHTMLDocument.RenderedDocument? {
        // A structured child is cancelled together with its parent. A detached
        // task only learned of cancellation once a handler was installed, so a
        // cancel landing before that let a stale quote through.
        await withTaskGroup(of: EmailHTMLDocument.RenderedDocument?.self) { group in
            group.addTask(priority: priority) {
                guard !Task.isCancelled else { return nil }
                let document = await operation()
                guard !Task.isCancelled else { return nil }
                return document
            }
            return await group.next() ?? nil
        }
    }
}

struct ReadingPaneView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    @Bindable var settings: SettingsStore
    @Bindable var intelligence: IntelligenceStore
    let titlebarLeadingInset: CGFloat
    var mailChromeDisabled = false
    var replyEditorEnabled = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AvatarStore.self) private var avatars
    @State private var allowedImageRevision: UInt64?
    @State private var renderMetadata = ReadingPaneRenderMetadata.empty
    @State private var renderedDocument = EmailDocumentRenderCache.lightPlaceholder
    @State private var renderedDocumentKey: ReadingPaneDocumentCacheKey?
    @State private var scrollPosition = ScrollPosition(y: 0)
    @State private var shield = MailShieldStore()
    @State private var inlineReplyAnchor: WebKitWarmer.InlineReplyAnchor?
    @State private var replyBodyOrigin = CGPoint.zero
    @State private var replyEditorSize = CGSize(width: 640, height: 260)
    @State private var readingViewportHeight: CGFloat = 0
    @State private var attachmentQuickLookRequest: AttachmentQuickLookRequest?
    @State private var attachmentOperationTask: Task<Void, Never>?
    private let threadBottomAnchor = "thread-bottom"

    private var rendersEmailDark: Bool {
        ui.rendersEmailDark(systemColorScheme: colorScheme)
    }

    private var documentRenderKey: ReadingPaneDocumentCacheKey {
        let remoteImages = !blocksRemoteImages
        return ReadingPaneDocumentCacheKey(
            threadID: renderMetadata.threadID,
            documentRevision: renderMetadata.revision,
            pendingSendStates: renderMetadata.pendingSendStates,
            remoteImages: remoteImages,
            darkMode: rendersEmailDark
        )
    }

    private var documentRenderInput: EmailDocumentRenderInput {
        renderMetadata.documentRenderInput(
            remoteImages: !blocksRemoteImages,
            darkMode: rendersEmailDark,
            currentUserEmail: store.activeAccountEmail
        )
    }

    /// Immutable Gmail ids are the reading pane's asset handles. A cold build
    /// still hashes complete content to mint WebKit URLs, but a warm selection
    /// reaches the document cache without rescanning HTML or inline image data.
    private var documentAssetKey: EmailDocumentAssetKey? {
        renderMetadata.documentAssetKey(
            remoteImages: !blocksRemoteImages,
            darkMode: rendersEmailDark
        )
    }

    private var presentedDocument: EmailHTMLDocument.RenderedDocument? {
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

    private var inlinePendingSends: [PendingSendPresentation] {
        store.pendingSendsForOpenedThread
    }

    private var inlinePendingSendStates: [PendingSendRenderState] {
        inlinePendingSends.map(PendingSendRenderState.init)
    }

    private var presentsReplyCard: Bool {
        store.isReplyCardVisible && (inlinePendingSends.isEmpty || !store.isSending)
    }

    private var inlineReplyPresentation: WebKitWarmer.InlineReplyPresentation {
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

    private var inlineReplyOverlayVisible: Bool {
        guard presentsReplyCard,
              let activeMessageID = inlineReplyPresentation.activeMessageID,
              let inlineReplyAnchor
        else { return false }
        return inlineReplyAnchor.messageID == activeMessageID
    }

    private var inlineReplyOverlayWidth: CGFloat {
        max(320, inlineReplyAnchor?.width ?? replyEditorSize.width)
    }

    private var inlineReplyOverlayOffset: CGSize {
        guard let inlineReplyAnchor else {
            return CGSize(width: -10_000, height: 0)
        }
        return CGSize(
            width: replyBodyOrigin.x + inlineReplyAnchor.x,
            height: replyBodyOrigin.y + inlineReplyAnchor.y
        )
    }

    var body: some View {
        Group {
            VStack(spacing: 0) {
                if let thread = store.openedThread {
                    HStack(spacing: 8) {
                        Button {
                            store.closeThread()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "chevron.left").fontWeight(.semibold)
                                Text(store.selectedUserLabel?.name ?? store.mailbox.title)
                                    .lineLimit(1).truncationMode(.tail)
                            }
                            .frame(height: 30).padding(.horizontal, 6)
                        }
                        .buttonStyle(ZenButtonStyle(.row))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ZenPalette.textSecondary)
                        .help("Back (Esc)")
                        .accessibilityIdentifier("reading-action.chevron.left")

                        Spacer(minLength: 2)
                        if let text = store.offlineStatusText { OfflineStatusPill(text: text) }
                        if max(thread.messageCount, store.openedMessages.count) > 3 {
                            ToolbarIcon("arrow.down.to.line", key: "", help: "Jump to latest message") {
                                guard let document = presentedDocument else { return }
                                Task {
                                    guard let y = await WebKitWarmer.shared.latestMessageY(in: document),
                                          store.openedThreadID == thread.id else { return }
                                    scrollPosition.scrollTo(y: max(0, replyBodyOrigin.y + y - 8))
                                }
                            }
                            toolbarDivider
                        }
                        toolbarActions(for: thread).fixedSize()
                    }
                    .padding(.leading, titlebarLeadingInset)
                    .padding(.trailing, 16)
                    .frame(height: ZenMetrics.titlebarHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Divider().overlay(ZenPalette.border) }
                    .disabled(mailChromeDisabled)
                    .allowsHitTesting(!mailChromeDisabled)
                    .accessibilityHidden(mailChromeDisabled)
                }

                // Per-message cards (sender headers live inside the HTML).
                // The web view self-sizes so
                // the SwiftUI ScrollView remains the only scroll surface.
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let thread = store.openedThread {
                                Color.clear
                                    .frame(height: 0)
                                    .id(thread.id)

                                VStack(alignment: .leading, spacing: 9) {
                                    Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                                        .font(.system(size: 24, weight: .semibold))
                                        .foregroundStyle(ZenPalette.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                    let labels = store.appliedUserLabels(to: thread.id)
                                    let count = max(thread.messageCount, store.openedMessages.count)
                                    if count > 1 || !labels.isEmpty {
                                        HStack(spacing: 10) {
                                            if count > 1 {
                                                Text("\(count) messages")
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(ZenPalette.textMuted)
                                            }
                                            ThreadLabelChips(labels: labels)
                                        }
                                    }
                                }
                                .padding(.horizontal, 24).padding(.top, 14)
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Group {
                                    if store.openedLoadFailed {
                                        HStack {
                                            Text(store.openedMessages.isEmpty ? "Message unavailable" : "Couldn’t refresh this message")
                                            Button("Retry") { store.retryOpenedMessage() }
                                                .accessibilityIdentifier("reading.retry")
                                        }
                                        .padding(.horizontal, 24)
                                        .padding(.top, 12)
                                    }
                                    if !ui.loadRemoteImages && blocksRemoteImages && renderMetadata.containsRemoteImages {
                                        Button("Load remote images") {
                                            allowedImageRevision = store.openedDocumentRevision
                                        }
                                        .buttonStyle(.bordered)
                                        .zenTypography(12, .medium)
                                        .padding(.horizontal, 24)
                                        .padding(.top, 12)
                                    }

                                    if let verdict = shield.verdict(
                                        for: thread.id,
                                        accountEmail: store.activeAccountEmail
                                    ) {
                                        MailShieldWarningView(verdict: verdict)
                                            .padding(.horizontal, 24)
                                            .padding(.top, 12)
                                    }

                                    if let message = summaryMessage,
                                       intelligence.displayedMessageID == message.id,
                                       intelligence.isSummaryRequested,
                                       intelligence.summaryText != nil || intelligence.errorMessage != nil {
                                        MailSummaryText(
                                            summary: intelligence.summaryText,
                                            errorMessage: intelligence.errorMessage
                                        )
                                        .padding(.horizontal, 24)
                                        .padding(.top, 12)
                                    }

                                    ForEach(renderMetadata.messages) { message in
                                        if let invite = message.calendarInvite {
                                            CalendarInviteCard(
                                                invite: invite,
                                                response: store.calendarResponse(for: message),
                                                onRespond: { response in
                                                    _ = store.respondToInvite(message, response: response)
                                                }
                                            )
                                            .padding(.horizontal, 24)
                                        }
                                    }

                                    if thread.isFollowUp {
                                        FollowUpChip()
                                            .padding(.horizontal, 24)
                                    }

                                    ReadingPaneEmailBody(
                                        document: presentedDocument,
                                        presentationID: thread.id,
                                        onMessageAction: handleMessageAction,
                                        inlineReplyPresentation: inlineReplyPresentation,
                                        onInlineReplyAnchor: { anchor in
                                            if inlineReplyAnchor != anchor {
                                                inlineReplyAnchor = anchor
                                            }
                                        },
                                        onPresented: presentationHandler(for: thread.id)
                                    )
                                    .onGeometryChange(for: CGPoint.self) { proxy in
                                        proxy.frame(in: .named("reading-conversation")).origin
                                    } action: { origin in
                                        if replyBodyOrigin != origin {
                                            replyBodyOrigin = origin
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.top, 4)

                                    if !presentsReplyCard, presentedDocument != nil, !store.openedMessages.isEmpty {
                                        replyActions
                                    }
                                }
                                .disabled(mailChromeDisabled)
                                .allowsHitTesting(!mailChromeDisabled)
                                .accessibilityHidden(mailChromeDisabled)
                            } else {
                                ContentUnavailableView("No email selected", systemImage: "envelope")
                                    .foregroundStyle(ZenPalette.textMuted)
                                    .frame(maxWidth: .infinity, minHeight: 240)
                            }

                            Color.clear
                                .frame(height: 24)
                                .id(threadBottomAnchor)
                        }
                        .frame(maxWidth: 892)
                        .overlay(alignment: .topLeading) {
                            // One rich editor stays warm. WebKit reserves the
                            // selected message's slot; this native surface is
                            // merely positioned over that trusted geometry.
                            ReplyCardView(
                                store: store,
                                settings: settings,
                                darkMode: rendersEmailDark,
                                placementReady: inlineReplyOverlayVisible
                            )
                            .frame(width: inlineReplyOverlayWidth)
                            .onGeometryChange(for: CGSize.self) { proxy in
                                proxy.size
                            } action: { size in
                                guard size.width > 0, size.height > 0 else { return }
                                if abs(replyEditorSize.width - size.width) > 1
                                    || abs(replyEditorSize.height - size.height) > 1 {
                                    replyEditorSize = size
                                }
                            }
                            .offset(inlineReplyOverlayOffset)
                            .opacity(inlineReplyOverlayVisible ? 1 : 0)
                            .disabled(!replyEditorEnabled || !inlineReplyOverlayVisible)
                            .allowsHitTesting(replyEditorEnabled && inlineReplyOverlayVisible)
                            .accessibilityHidden(!replyEditorEnabled || !inlineReplyOverlayVisible)
                        }
                        .coordinateSpace(name: "reading-conversation")
                        .frame(maxWidth: .infinity)
                        .animation(
                            reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.1),
                            value: inlinePendingSends.map(\.id)
                        )
                    }
                    .scrollPosition($scrollPosition)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        guard height > 0, abs(readingViewportHeight - height) > 1 else { return }
                        readingViewportHeight = height
                    }
                    .onChange(of: ui.readingScrollRequest) { _, request in
                        guard let request else { return }
                        let step: CGFloat = 96
                        let targetY = max(
                            0,
                            (scrollPosition.y ?? 0) + step * CGFloat(request.direction.rawValue)
                        )
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
                            scrollPosition.scrollTo(y: targetY)
                        }
                    }
                    .onChange(of: inlineReplyAnchor) { _, _ in
                        scrollInlineReplyToViewportBottom()
                    }
                    .onChange(of: readingViewportHeight) { _, _ in
                        scrollInlineReplyToViewportBottom()
                    }
                    .onChange(of: inlinePendingSends.map(\.id)) { oldIDs, newIDs in
                        guard newIDs.count > oldIDs.count else { return }
                        withAnimation(
                            reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.1)
                        ) {
                            scrollProxy.scrollTo(threadBottomAnchor, anchor: .bottom)
                        }
                    }
                    .onChange(of: renderedDocumentKey) { _, _ in
                        guard !inlinePendingSends.isEmpty else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            scrollProxy.scrollTo(threadBottomAnchor, anchor: .bottom)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .onChange(of: ui.loadRemoteImages) { allowedImageRevision = nil }
                    .onChange(of: store.openedThreadID, initial: true) { _, id in
                        presentWarmDocumentOrReset()
                        inlineReplyAnchor = nil
                        replyBodyOrigin = .zero
                        attachmentOperationTask?.cancel()
                        attachmentOperationTask = nil
                        attachmentQuickLookRequest = nil
                        WebKitWarmer.shared.setMessageAvatars([:], for: .reading)
                        guard let id else { return }
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            scrollProxy.scrollTo(id, anchor: .top)
                        }
                    }
                    .task(id: metadataKey) {
                        await rebuildRenderMetadata()
                    }
                    .task(id: renderMetadata.revision) {
                        await loadMessageAvatars()
                    }
                    .task(id: documentRenderKey) {
                        await renderEmailDocument()
                    }
                    .task(id: renderMetadata.summaryMessage?.id) {
                        intelligence.display(renderMetadata.summaryMessage)
                    }
                    .task(id: renderMetadata.revision) {
                        await analyzeShield()
                    }
                }
            }
        }
        .background(ZenPalette.bgPrimary)
        .background {
            AttachmentQuickLookHost(request: attachmentQuickLookRequest)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onDisappear {
            attachmentOperationTask?.cancel()
            attachmentOperationTask = nil
        }
    }

    private func scrollInlineReplyToViewportBottom() {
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

    private var replyActions: some View {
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

    private func toolbarActions(for thread: MailThread) -> some View {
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

    private var toolbarDivider: some View {
        Rectangle()
            .fill(ZenPalette.border)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 5)
    }

    private func presentationHandler(for threadID: String) -> (() -> Void)? {
        guard let key = renderedDocumentKey, key.threadID == threadID, key == documentRenderKey,
              let account = store.visibleAccountID else { return nil }
        return { [store] in
            store.presentedMessage(accountID: account, threadID: threadID, revision: key.documentRevision)
        }
    }

    private var blocksRemoteImages: Bool {
        blocksRemoteImages(for: renderMetadata)
    }

    private func blocksRemoteImages(for metadata: ReadingPaneRenderMetadata) -> Bool {
        // The scanner decides whether to offer the button. CSP must deny
        // network access even for an image source the scanner did not see.
        metadata.threadID != store.openedThreadID
            || metadata.revision != store.openedDocumentRevision
            || (!ui.loadRemoteImages && allowedImageRevision != metadata.revision)
    }

    private var metadataKey: ReadingPaneMetadataKey {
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
    private func presentWarmDocumentOrReset() {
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
    private func rebuildRenderMetadata() async {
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

    private func renderEmailDocument() async {
        let key = documentRenderKey
        guard renderedDocumentKey != key else { return }
        let input = documentRenderInput
        ZenSignposts.openRenderStarted()
        let document = await EmailDocumentRenderCache.shared.document(
            for: input,
            assetKey: documentAssetKey
        )
        ZenSignposts.openRenderCompleted()
        guard !Task.isCancelled, key == documentRenderKey else { return }
        renderedDocument = document
        renderedDocumentKey = key
    }

    private func handleMessageAction(_ action: WebKitWarmer.MessageAction) {
        switch action.kind {
        case .reply:
            store.showReplyCard(mode: .reply, targetMessageID: action.messageID)
        case .replyAll:
            store.showReplyCard(mode: .replyAll, targetMessageID: action.messageID)
        case .forward:
            if store.beginForward(messageID: action.messageID) {
                ui.overlay = .compose
            }
        case .undoSend:
            guard let pending = inlinePendingSends.first(where: {
                PendingSendMessageProjection.messageID(for: $0) == action.messageID
            }), pending.canUndo else { return }
            undoPendingSend(presentationID: pending.id)
        case .resumeDraft:
            guard let threadID = store.openedThreadID else { return }
            let draft = store.collapsedReplyDraft(
                threadID: threadID,
                targetMessageID: action.messageID
            )
            store.showReplyCard(
                mode: draft?.replyMode ?? .reply,
                targetMessageID: action.messageID
            )
        case .openAttachment:
            openAttachment(messageID: action.messageID, attachmentID: action.attachmentID)
        case .saveAttachment:
            saveAttachment(messageID: action.messageID, attachmentID: action.attachmentID)
        }
    }

    private func attachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID?
    ) -> MessageAttachment? {
        guard let attachmentID else { return nil }
        return renderMetadata.attachmentsByMessageID[messageID]?.first {
            !$0.inline && $0.id == attachmentID
        }
    }

    private func openAttachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID?
    ) {
        guard attachmentOperationTask == nil,
              let attachment = attachment(messageID: messageID, attachmentID: attachmentID),
              let threadID = store.openedThreadID
        else { return }
        attachmentOperationTask = Task { @MainActor in
            defer { attachmentOperationTask = nil }
            do {
                let path = try await store.openAttachment(attachment)
                try Task.checkCancellation()
                guard store.openedThreadID == threadID else { return }
                attachmentQuickLookRequest = AttachmentQuickLookRequest(path: path)
            } catch {
                return
            }
        }
    }

    private func saveAttachment(
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID?
    ) {
        guard attachmentOperationTask == nil,
              let attachment = attachment(messageID: messageID, attachmentID: attachmentID),
              let threadID = store.openedThreadID
        else { return }
        attachmentOperationTask = Task { @MainActor in
            defer { attachmentOperationTask = nil }
            do {
                let path = try await store.saveAttachmentToDownloads(attachment)
                try Task.checkCancellation()
                guard store.openedThreadID == threadID else { return }
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } catch {
                return
            }
        }
    }

    private var summaryMessage: MailMessage? {
        renderMetadata.summaryMessage
    }

    private func analyzeShield() async {
        guard let threadID = renderMetadata.threadID else { return }
        await shield.analyze(
            threadID: threadID,
            messages: renderMetadata.authoritativeMessages,
            accountEmail: store.activeAccountEmail,
            attachmentsByMessageID: renderMetadata.attachmentsByMessageID
        )
    }

    private func undoPendingSend(presentationID: UUID) {
        Task { @MainActor in
            if case .cancelled = await store.undoPendingSend(
                presentationID: presentationID
            ) {
                ui.overlay = .compose
            }
        }
    }

    @MainActor
    private func loadMessageAvatars() async {
        let metadata = renderMetadata
        var loaded: [String: String] = [:]
        for address in metadata.avatarAddresses {
            guard !Task.isCancelled else { return }
            if let uri = await avatars.avatar(
                email: address.email,
                senderName: address.senderName
            ) {
                guard !Task.isCancelled else { return }
                loaded[address.email.lowercased()] = uri
            }
        }
        guard !Task.isCancelled,
              renderMetadata.threadID == metadata.threadID,
              renderMetadata.revision == metadata.revision
        else { return }
        WebKitWarmer.shared.setMessageAvatars(loaded, for: .reading)
    }
}

/// Owns high-frequency ResizeObserver updates so WebKit height changes
/// invalidate only the body slot, not the full reading-pane hierarchy.
private struct ReadingPaneEmailBody: View {
    let document: EmailHTMLDocument.RenderedDocument?
    let presentationID: String
    var surface: WebKitWarmer.Surface = .reading
    let onMessageAction: (WebKitWarmer.MessageAction) -> Void
    var inlineReplyPresentation: WebKitWarmer.InlineReplyPresentation = .empty
    var onInlineReplyAnchor: (WebKitWarmer.InlineReplyAnchor?) -> Void = { _ in }
    var onPresented: (() -> Void)?
    @State private var bodyHeight: CGFloat = 120

    var body: some View {
        // Stays mounted while the next thread's document is built (`nil`):
        // the web view is masked and the previous height is kept until the
        // new document measures, so a thread switch neither re-hosts WebKit
        // nor collapses the body to its minimum.
        EmailBodyWebView(
            document: document,
            contentHeight: $bodyHeight,
            surface: surface,
            presentationID: presentationID,
            onMessageAction: onMessageAction,
            inlineReplyPresentation: inlineReplyPresentation,
            onInlineReplyAnchor: onInlineReplyAnchor,
            onPresented: onPresented
        )
        .frame(height: max(bodyHeight, 120))
        .onChange(of: presentationID, initial: true) {
            onInlineReplyAnchor(nil)
        }
    }
}

private struct ReplyQuoteHTMLView: View {
    let document: EmailHTMLDocument.RenderedDocument
    let presentationID: String

    var body: some View {
        ReadingPaneEmailBody(
            document: document,
            presentationID: presentationID,
            surface: .replyQuote,
            onMessageAction: { _ in }
        )
    }
}

private struct FollowUpChip: View {
    var body: some View {
        Label("Follow Up", systemImage: "bell.badge")
            .zenTypography(11, .medium)
            .foregroundStyle(ZenPalette.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(ZenPalette.bgHover, in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MailSummaryText: View {
    let summary: String?
    let errorMessage: String?

    @ViewBuilder
    var body: some View {
        if let summary {
            Text(summary)
                .zenTypography(14)
                .foregroundStyle(ZenPalette.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let errorMessage {
            Text(errorMessage)
                .zenTypography(13)
                .foregroundStyle(ZenPalette.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ThreadLabelChips: View {
    let labels: [GmailLabel]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 5) {
            ForEach(labels.prefix(3)) { label in
                let colors = colors(for: label)
                Text(label.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(colors.background.mix(with: colorScheme == .dark ? .white : .black, by: 0.42))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(colors.background.opacity(colorScheme == .dark ? 0.17 : 0.13),
                                in: RoundedRectangle(cornerRadius: 5))
                    .help(label.name)
            }
            if labels.count > 3 {
                Text("+\(labels.count - 3)").font(.caption).foregroundStyle(ZenPalette.textMuted)
            }
        }
        .lineLimit(1)
    }

    private func colors(for label: GmailLabel) -> LabelColorPresentation.Colors {
        LabelColorPresentation.colors(
            for: label.colorHex,
            seed: label.name,
            colorScheme: colorScheme
        )
    }
}

private struct CalendarInviteCard: View {
    let invite: ICSInvite
    let response: ICSRSVPResponse?
    let onRespond: (ICSRSVPResponse) -> Void
    @State private var handoffError: String?

    private var presentation: ICSInvitePresentation { ICSInvitePresentation(invite: invite) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: invite.method == .cancel ? "calendar.badge.exclamationmark" : "calendar")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(ZenPalette.textSecondary)
                Text(presentation.title)
                    .zenTypography(15, .semibold)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let status = presentation.statusText {
                    Text(status)
                        .zenTypography(11, .semibold)
                        .foregroundStyle(ZenPalette.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                inviteDetail("clock", text: dateText)
                if let location = presentation.locationText {
                    inviteDetail("mappin.and.ellipse", text: location)
                }
                if let organizer = presentation.organizerText {
                    inviteDetail("person", text: organizer)
                }
                if let details = presentation.detailsText {
                    inviteDetail("text.alignleft", text: details, lineLimit: 4)
                }
            }

            HStack(spacing: 8) {
                if invite.method == .request, invite.organizer != nil {
                    if let response {
                        Text(responseLabel(response))
                            .zenTypography(12, .medium)
                            .foregroundStyle(ZenPalette.textSecondary)
                    } else {
                        responseButton("Accept", response: .accepted)
                        responseButton("Maybe", response: .tentative)
                        responseButton("Decline", response: .declined)
                    }
                }
                Spacer(minLength: 8)
                Button("Add to Calendar") { openInCalendar() }
                    .buttonStyle(.bordered)
                    .zenTypography(12, .medium)
            }

            if let handoffError {
                Text(handoffError)
                    .zenTypography(11)
                    .foregroundStyle(ZenPalette.textMuted)
            }
        }
        .padding(16)
        .background(ZenPalette.bgHover, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(ZenPalette.border) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar invitation: \(presentation.title)")
    }

    private var dateText: String {
        presentation.startText == presentation.endText
            ? presentation.startText
            : "\(presentation.startText) – \(presentation.endText)"
    }

    private func inviteDetail(_ symbol: String, text: String, lineLimit: Int = 2) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 14)
                .foregroundStyle(ZenPalette.textMuted)
            Text(text)
                .zenTypography(12.5)
                .foregroundStyle(ZenPalette.textSecondary)
                .lineLimit(lineLimit)
        }
    }

    private func responseButton(_ label: String, response: ICSRSVPResponse) -> some View {
        Button(label) { onRespond(response) }
            .buttonStyle(.bordered)
            .zenTypography(12, .medium)
    }

    private func responseLabel(_ response: ICSRSVPResponse) -> String {
        switch response {
        case .accepted: "Accepted"
        case .tentative: "Maybe"
        case .declined: "Declined"
        }
    }

    private func openInCalendar() {
        do {
            let url = try CalendarInviteFileWriter().write(invite)
            guard NSWorkspace.shared.open(url) else {
                handoffError = "Calendar could not open this invitation."
                return
            }
            handoffError = nil
        } catch {
            handoffError = "Calendar could not open this invitation."
        }
    }
}

/// Compact attachment chips below the email body. Click downloads to the cache
/// and presents Quick Look; the context menu saves to ~/Downloads and reveals
/// in Finder.
private struct AttachmentBar: View {
    @Bindable var store: MailStore
    let threadID: MailThread.ID
    let attachments: [MessageAttachment]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var busyID: MessageAttachment.PresentationID?
    @State private var operationToken: UUID?
    @State private var operationTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var showsAllAttachments = false
    @State private var quickLookRequest: AttachmentQuickLookRequest?
    @State private var hoveredID: MessageAttachment.PresentationID?
    @FocusState private var focusedID: MessageAttachment.PresentationID?

    private let columns = [
        GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 6, alignment: .leading)
    ]

    private var visibleAttachments: [MessageAttachment] {
        ThreadAttachmentPresentation.visible(attachments, expanded: showsAllAttachments)
    }

    private var hiddenAttachmentCount: Int {
        ThreadAttachmentPresentation.hiddenCount(attachments, expanded: showsAllAttachments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(visibleAttachments, id: \.presentationID) { attachment in
                    card(attachment)
                }
            }

            if attachments.count > ThreadAttachmentPresentation.collapsedLimit {
                Button {
                    showsAllAttachments.toggle()
                } label: {
                    Text(
                        showsAllAttachments
                            ? "Show fewer attachments"
                            : "Show \(hiddenAttachmentCount) more attachments"
                    )
                    .zenTypography(11.5, .medium)
                    .foregroundStyle(ZenPalette.textSecondary)
                }
                .buttonStyle(ZenButtonStyle(.action))
                .accessibilityIdentifier("reading.attachments.disclosure")
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .bottomLeading) {
            if let errorMessage {
                Text(errorMessage)
                    .zenTypography(11)
                    .foregroundStyle(ZenPalette.textSecondary)
                    .padding(.top, 6)
                    .offset(y: 20)
            }
        }
        .padding(.bottom, errorMessage == nil ? 0 : 20)
        .background {
            AttachmentQuickLookHost(request: quickLookRequest)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onChange(of: threadID) { _, _ in
            cancelOperation()
            showsAllAttachments = false
            quickLookRequest = nil
            hoveredID = nil
            focusedID = nil
        }
        .onDisappear { cancelOperation() }
    }

    private func card(_ attachment: MessageAttachment) -> some View {
        let presentationID = attachment.presentationID
        let isHovered = hoveredID == presentationID
        let isFocused = focusedID == presentationID
        let isBusy = busyID == presentationID

        return Button {
            run(attachment, failureMessage: "This attachment could not be opened.") { path in
                guard let request = AttachmentQuickLookRequest(path: path) else {
                    return false
                }
                quickLookRequest = request
                return true
            } action: {
                try await store.openAttachment(attachment)
            }
        } label: {
            HStack(spacing: 7) {
                Image(nsImage: NSWorkspace.shared.icon(
                    for: ThreadAttachmentPresentation.contentType(for: attachment)
                ))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 18, height: 18)
                .opacity(isBusy ? 0.58 : 1)
                .accessibilityHidden(true)

                Text(attachment.filename)
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 232, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(AttachmentChipButtonStyle(
            isHovered: isHovered,
            isFocused: isFocused,
            isBusy: isBusy,
            reduceMotion: reduceMotion
        ))
        .focused($focusedID, equals: presentationID)
        .onHover { hovered in
            if hovered {
                hoveredID = presentationID
            } else if hoveredID == presentationID {
                hoveredID = nil
            }
        }
        .accessibilityLabel(Text(attachment.filename))
        .accessibilityHint(Text("Opens in Quick Look"))
        .accessibilityValue(Text(isBusy ? "Opening, \(attachment.detailLabel)" : attachment.detailLabel))
        .help("\(attachment.filename) · \(attachment.detailLabel)")
        .contextMenu {
            Button("Save to Downloads") {
                run(attachment, failureMessage: "This attachment could not be saved.") { path in
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    return true
                } action: {
                    try await store.saveAttachmentToDownloads(attachment)
                }
            }
            .disabled(busyID != nil)
        }
        .disabled(busyID != nil)
    }

    /// Shared busy-guarded download flow for open/save.
    private func run(
        _ attachment: MessageAttachment,
        failureMessage: String,
        onSuccess: @escaping (String) -> Bool,
        action: @escaping () async throws -> String
    ) {
        guard busyID == nil else { return }
        let token = UUID()
        operationToken = token
        busyID = attachment.presentationID
        errorMessage = nil
        operationTask = Task { @MainActor in
            do {
                let path = try await action()
                try Task.checkCancellation()
                guard operationToken == token,
                      store.openedThreadID == threadID
                else { return }
                if !onSuccess(path) {
                    errorMessage = failureMessage
                }
            } catch is CancellationError {
                return
            } catch {
                guard operationToken == token,
                      store.openedThreadID == threadID
                else { return }
                errorMessage = failureMessage
            }
            if operationToken == token {
                busyID = nil
                operationToken = nil
                operationTask = nil
            }
        }
    }

    private func cancelOperation() {
        operationTask?.cancel()
        operationTask = nil
        operationToken = nil
        busyID = nil
        errorMessage = nil
    }
}

private struct AttachmentChipButtonStyle: ButtonStyle {
    let isHovered: Bool
    let isFocused: Bool
    let isBusy: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .background {
                shape.fill(
                    configuration.isPressed || isBusy
                        ? ZenPalette.bgActive
                        : (isHovered ? ZenPalette.bgHover : ZenPalette.bgSurface)
                )
            }
            .overlay {
                shape.stroke(
                    isFocused
                        ? ZenPalette.textSecondary.opacity(0.75)
                        : ZenPalette.textMuted.opacity(isHovered ? 0.62 : 0.45),
                    lineWidth: isFocused ? 2 : 1
                )
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.08),
                value: configuration.isPressed
            )
    }
}

/// Quiet toolbar button: icon + small shortcut-key hint.
private struct ToolbarIcon: View {
    let systemImage: String
    let key: String
    let help: String
    let disabled: Bool
    let action: () -> Void

    init(
        _ systemImage: String,
        key: String,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.key = key
        self.help = help
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            icon
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .help(key.isEmpty ? help : "\(help) (\(key))")
        .accessibilityLabel(help)
        .accessibilityIdentifier("reading-action.\(systemImage)")
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(ZenPalette.textSecondary)
    }
}

/// Star-specific toolbar control so its optimistic state can carry the shared
/// filled color and motion without complicating every quiet toolbar icon.
private struct StarToolbarIcon: View {
    let isStarred: Bool
    let action: () -> Void


    private var help: String {
        isStarred ? "Unstar" : "Star"
    }

    var body: some View {
        Button(action: action) {
            starSymbol
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .help("\(help) (S)")
        .accessibilityLabel(help)
        .accessibilityIdentifier("reading-action.\(isStarred ? "star.fill" : "star")")
    }

    private var starSymbol: some View {
        StarSymbol(
            isStarred: isStarred,
            size: 13,
            inactiveColor: ZenPalette.textSecondary
        )
    }
}

/// The summary action occupies one stable toolbar slot: Apple Intelligence at
/// rest, then the working orb for the full lifetime of the streamed result.
private struct ToolbarSummaryControl: View {
    let isSummarizing: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: "apple.intelligence")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(ZenPalette.textSecondary)
                    .opacity(isSummarizing ? 0 : 1)

                WorkingOrbView(isAnimating: isSummarizing)
                    .opacity(isSummarizing ? 1 : 0)
            }
            .frame(width: 20, height: 20)
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .disabled(isSummarizing)
        .opacity(1)
        .help(isSummarizing ? "Summarizing with Apple Intelligence…" : "Summarize with Apple Intelligence")
        .accessibilityLabel("Summarize with Apple Intelligence")
        .accessibilityValue(isSummarizing ? "In progress" : "Ready")
        .accessibilityIdentifier("reading-action.apple-intelligence")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isSummarizing)
    }
}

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

/// Inline reply card mirroring the full-screen compose surface — recipients,
/// body editor, formatting toolbar, and Send button — so replying feels like a
/// compact compose. Hidden and non-interactive until Reply/Reply All opens it.
private struct ReplyCardView: View {
    @Bindable var store: MailStore
    @Bindable var settings: SettingsStore
    let darkMode: Bool
    let placementReady: Bool

    @State private var to = ""
    @State private var cc = ""
    @State private var bcc = ""
    @State private var bodyHTML = ""
    @State private var showRecipients = false
    @State private var showCcBcc = false
    @State private var showLinkField = false
    @State private var showQuotedMessage = false
    @State private var renderedReplyQuote: EmailHTMLDocument.RenderedDocument?
    @State private var renderedReplyQuoteInput: ReplyQuoteRenderInput?
    @State private var linkURL = ""
    @State private var sendError: String?
    @State private var isSending = false
    @State private var bodyEditor: RichHTMLEditorView?
    @State private var activeDraftKey: String?
    @State private var activeDraftIdentity: DraftEditorLifecycleIdentity?
    @State private var resumableReplyIdentities: [DraftEditorSlot: DraftEditorLifecycleIdentity] = [:]
    @State private var replyRestoresPersistedDraft = false
    @State private var seededBodyHTML = ""
    @State private var seededDraftRequest: DraftSaveRequest?
    @State private var activeDraftMode = DraftMode.reply
    @State private var activeThreadID: String?
    @State private var activeReplyToRFCMessageID: String?
    @State private var activeSubject = ""
    @State private var activeAccountID: String?
    @State private var attachments: [OutgoingAttachment] = []
    @State private var attachmentGeneration = UUID()
    @State private var selectedFromIdentity: SendAsIdentity?
    @State private var appliedRecipientSeed: ReplyRecipientSeed?
    @State private var recipientEnvelopeConflict = false
    @State private var injectedSignatureFooter: String?
    @State private var draftRevisionState = DraftEditorRevisionState()
    @State private var draftSession: DraftAutosaveSession?
    @State private var draftSessionTask: Task<DraftAutosaveSession?, Never>?
    @State private var draftTeardownTask: Task<DraftEditorLifecycleLocalBoundaryResult, Never>?
    @State private var draftStatusTask: Task<Void, Never>?
    @State private var draftNotSaved = false
    @State private var draftLocalOnly = false
    @StateObject private var attributes = TextAttributes()
    @State private var editorFocus = ComposeEditorFocusCoordinator()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isVisible: Bool { store.isReplyCardVisible }

    private static let focusEditorScript = """
    (() => {
      const editor = document.getElementById("swift-rich-html-editor");
      if (!editor) return false;
      editor.focus();
      const target = editor.firstChild || editor;
      const range = document.createRange();
      range.setStart(target, 0);
      range.collapse(true);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      window.scrollTo(0, 0);
      editor.scrollTop = 0;
      return document.activeElement === editor || editor.contains(document.activeElement);
    })()
    """

    var body: some View {
        VStack(spacing: 0) {
            header

            if authenticatedFromIdentities.count > 1 {
                FromIdentityPicker(
                    identities: authenticatedFromIdentities,
                    fallbackEmail: store.activeAccountEmail,
                    selection: selectedFromIdentity,
                    onSelect: selectFromIdentity
                )
                .padding(.horizontal, 18)
            }

            if recipientsVisible {
                recipients
            }

            if recipientsVisible {
                Rectangle()
                    .fill(ZenPalette.border)
                    .frame(height: 1)
                    .padding(.horizontal, 18)
            }

            ComposeBodyEditor(
                html: $bodyHTML,
                attributes: attributes,
                minHeight: replyEditorMinimumHeight,
                onEditorReady: { editor in
                    bodyEditor = editor
                    editorFocus.attach(editor)
                },
                onEditorLoaded: { editor in
                    editorFocus.editorDidLoad(editor)
                }
            )
                .allowsHitTesting(!isSending)
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 4)
                .frame(minHeight: replyEditorMinimumHeight, maxHeight: 320)
                .dropDestination(for: URL.self, isEnabled: !isSending) { urls, _ in
                    guard !urls.isEmpty else { return }
                    ingest(urls)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(attachmentDropDescriptor.label))
                .accessibilityHint(Text(attachmentDropDescriptor.hint))
                .accessibilityValue(Text(attachmentDropDescriptor.value))
                .accessibilityIdentifier(attachmentDropDescriptor.identifier)
                .help(attachmentDropDescriptor.help)

            quotedMessageDisclosure

            if !attachments.isEmpty {
                OutgoingAttachmentChips(
                    attachments: attachments,
                    surface: .reply,
                    onRemove: removeAttachment,
                    removalDisabled: isSending
                )
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            if showLinkField {
                ComposeLinkField(linkURL: $linkURL, onApply: applyLink)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }

            footer
        }
        .frame(maxWidth: .infinity)
        .background(ZenPalette.bgPrimary, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(ZenPalette.border) }
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .disabled(isSending)
        .accessibilityIdentifier("reply.card")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isVisible)
        // R opens the thread and reply card in one state transaction during
        // the tutorial. In that path this view is first mounted already
        // visible, so the initial callback must seed recipients/draft identity;
        // otherwise Send's ownership guard has no context and silently exits.
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible {
                prefill()
            } else {
                editorFocus.cancel()
                showQuotedMessage = false
                _ = closeReplyDraftSession()
            }
        }
        // Reply → Reply All (or vice-versa) swaps recipients while the card is
        // already open; re-seed To/Cc so Reply All picks up the extra people.
        .onChange(of: replyContextIdentity) { _, _ in
            if isVisible {
                transitionReplyMode()
            }
        }
        .onChange(of: placementReady) { _, ready in
            if ready, isVisible {
                focusBodyEditor()
            }
        }
        .onChange(of: replyRecipientSeed) { _, refreshedSeed in
            guard isVisible, let refreshedSeed else { return }
            refreshAutomaticRecipients(with: refreshedSeed)
        }
        .onChange(of: replyDraftRequest) { _, request in
            guard let request else { return }
            stageReplyUserMutation(request)
        }
        .task(id: replyQuoteRenderInput) {
            await renderReplyQuoteDocument()
        }
    }

    private var replyEditorMinimumHeight: CGFloat {
        150
    }

    @ViewBuilder
    private var quotedMessageDisclosure: some View {
        if let context = replyContext, !context.quotedHTML.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        showQuotedMessage.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "ellipsis")
                        Text(showQuotedMessage ? "Hide quoted message" : "Show quoted message")
                    }
                    .zenTypography(11, .medium)
                    .foregroundStyle(ZenPalette.textSecondary)
                }
                .buttonStyle(ZenButtonStyle(.action))
                .accessibilityIdentifier("reply-quoted-message-toggle")

                if showQuotedMessage,
                   let input = replyQuoteRenderInput,
                   renderedReplyQuoteInput == input,
                   let renderedReplyQuote {
                    ReplyQuoteHTMLView(
                        document: renderedReplyQuote,
                        presentationID: [
                            input.targetMessageID ?? "quote",
                            renderedReplyQuote.entryPath,
                        ].joined(separator: ":")
                    )
                        .accessibilityIdentifier("reply-quoted-message-preview")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
    }

    private var replyContext: ReplyContext? {
        store.replyContext(ownEmails: authenticatedFromIdentities.map(\.email))
    }

    private var replyQuoteRenderInput: ReplyQuoteRenderInput? {
        guard let context = replyContext, !context.quotedHTML.isEmpty else { return nil }
        let inlineImageResources: [String: EmailInlineImageResource]
        if let targetMessageID = context.targetMessageID {
            inlineImageResources = store.openedInlineImageResources[targetMessageID] ?? [:]
        } else {
            inlineImageResources = [:]
        }
        return ReplyQuoteRenderInput(
            targetMessageID: context.targetMessageID,
            bodyHTML: context.quotedHTML,
            inlineImageResources: inlineImageResources,
            darkMode: darkMode
        )
    }

    private func renderReplyQuoteDocument() async {
        guard let input = replyQuoteRenderInput else {
            renderedReplyQuote = nil
            renderedReplyQuoteInput = nil
            return
        }
        // ReplyBuilder's quote is already sanitized at the engine/persistence
        // boundary. Document construction only applies rendering policy and CID
        // resource URLs, and runs independently of reply visibility or focus.
        guard let document = await ReplyQuoteRenderWorker.render(operation: {
            EmailHTMLDocument.makeRenderedQuote(
                bodyHTML: input.bodyHTML,
                inlineImageResources: input.inlineImageResources,
                darkMode: input.darkMode
            )
        }) else { return }
        guard !Task.isCancelled, replyQuoteRenderInput == input else { return }
        renderedReplyQuote = document
        renderedReplyQuoteInput = input
    }

    private var authenticatedFromIdentities: [SendAsIdentity] {
        SendAsIdentitySelection.authenticatedIdentities(
            gmailIdentities: settings.identities,
            accountEmail: store.activeAccountEmail
        )
    }

    private var replyContextIdentity: String {
        guard let replyContext else { return "none" }
        return "\(replyContext.mode)|\(replyContext.targetMessageID ?? "latest")"
    }

    private var replyRecipientSeed: ReplyRecipientSeed? {
        replyContext.map(ReplyRecipientSeed.init(context:))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                toggleRecipientDisclosure()
            } label: {
                replyHeaderLabel
            }
            .buttonStyle(ZenButtonStyle(.row))
            .accessibilityValue(showRecipients ? "Expanded" : "Collapsed")
            .accessibilityHint(showRecipients ? "Hide recipient fields" : "Show To, Cc, and Bcc fields")
            Spacer()
            if !store.isTutorialMode {
                Button { store.hideReplyCard() } label: {
                    Image(systemName: "chevron.down").frame(width: 26, height: 26)
                }
                .buttonStyle(ZenButtonStyle(.icon)).foregroundStyle(ZenPalette.textMuted)
                .help("Collapse reply (Esc)").accessibilityLabel("Collapse reply")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 40)
    }

    private var replyHeaderLabel: some View {
        HStack(spacing: 7) {
            Image(systemName: store.replyMode == .replyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
                .foregroundStyle(ZenPalette.textSecondary)
            Text(replyRecipientTitle).foregroundStyle(ZenPalette.textPrimary)
            Image(systemName: showRecipients ? "chevron.up" : "chevron.down")
                .font(.system(size: 10)).foregroundStyle(ZenPalette.textMuted)
        }
        .zenTypography(13, .semibold)
        .lineLimit(1)
    }

    private var replyRecipientTitle: String {
        let context = replyContext
        let toRecipients = RecipientParsing.parse(to)
        let ccRecipients = RecipientParsing.parse(cc)
        let bccRecipients = RecipientParsing.parse(bcc)
        return ReplyRecipientSummary.title(
            to: toRecipients.isEmpty ? context?.to ?? [] : toRecipients,
            cc: ccRecipients.isEmpty ? context?.cc ?? [] : ccRecipients,
            bcc: bccRecipients,
            displayNames: context?.recipientDisplayNames ?? [:]
        )
    }

    private var recipientsVisible: Bool {
        showRecipients
    }

    private func toggleRecipientDisclosure() {
        showRecipients.toggle()
        if showRecipients {
            showCcBcc = !RecipientParsing.parse(cc).isEmpty
                || !RecipientParsing.parse(bcc).isEmpty
        } else {
            showCcBcc = false
        }
    }

    private var recipients: some View {
        VStack(spacing: 4) {
            RecipientInput(placeholder: "To", text: $to, store: store, trailing: ccBccToggle)
            if showCcBcc {
                RecipientInput(placeholder: "Cc", text: $cc, store: store)
                RecipientInput(placeholder: "Bcc", text: $bcc, store: store)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private var ccBccToggle: AnyView? {
        guard !showCcBcc else { return nil }
        return AnyView(
            Button { showCcBcc = true } label: {
                HStack(spacing: 3) {
                    Text("Cc Bcc")
                        .zenTypography(12)
                        .foregroundStyle(ZenPalette.textMuted)
                    Text("⌘⇧C")
                        .zenTypography(10)
                        .foregroundStyle(ZenPalette.textMuted)
                        .opacity(0.7)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(ZenButtonStyle(.action))
        )
    }

    private var footer: some View {
        HStack(spacing: 0) {
            ComposeFormatToolbar(
                attributes: attributes,
                showLinkField: $showLinkField,
                onDiscard: discard,
                onAttach: chooseAttachments,
                attachmentSurface: .reply,
                attachmentPickerDisabled: isSending
            )

            Spacer()

            if let editorError = draftNotSaved ? "Draft not saved" : sendError ?? (draftLocalOnly ? "Draft saved only on this Mac. Check Gmail for other edits." : nil) {
                Text(editorError)
                    .zenTypography(12)
                    .foregroundStyle(ZenPalette.statusError)
                    .lineLimit(1)
                    .padding(.trailing, 12)
                    .accessibilityAnnouncement(editorError)
            }

            ComposeSendButton(isSending: isSending, action: send)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    /// Full reset when the card first appears: recipients from the reply
    /// context, and the editor seeded with the signature
    /// (skipped in the tutorial, which wants a blank slate to type into).
    private func prefill(
        after predecessor: Task<DraftEditorLifecycleLocalBoundaryResult, Never>? = nil
    ) {
        guard let context = replyContext else { return }
        let mode: DraftMode = context.mode == .replyAll ? .replyAll : .reply
        let accountID = store.composeAccountID
        let slot = DraftEditorSlot.reply(
            threadID: context.threadID ?? context.subject,
            mode: mode,
            targetMessageID: context.targetMessageID
        )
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
            : ComposeChrome.signatureFooter(
                signatureHTML: signatureHTML
            )
        seededBodyHTML = store.isTutorialMode
            ? ""
            : ComposeChrome.composeInitialContent(
                signatureHTML: signatureHTML
            )
        seedRecipients(from: context)
        bodyHTML = seededBodyHTML
        seededDraftRequest = replyDraftRequest
        startReplyDraftSession(after: predecessor)
        if replyRestoresPersistedDraft, let identity {
            Task {
                await restoreReplyDraft(
                    identity: identity,
                    after: predecessor
                )
            }
        }
        focusBodyEditor()
    }

    private func seedRecipients() {
        guard let context = replyContext else { return }
        seedRecipients(from: context)
    }

    private func seedRecipients(from context: ReplyContext) {
        to = context.to.joined(separator: ", ")
        cc = context.cc.joined(separator: ", ")
        bcc = ""
        appliedRecipientSeed = ReplyRecipientSeed(context: context)
        recipientEnvelopeConflict = false
    }

    private func refreshAutomaticRecipients(with refreshedSeed: ReplyRecipientSeed) {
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

    private func applyLink() {
        if let url = ComposeChrome.normalizedURL(from: linkURL) {
            attributes.addLink(url: url)
        }
        linkURL = ""
        showLinkField = false
    }

    private func focusBodyEditor() {
        guard let presentation = replyPresentationContext else { return }
        editorFocus.requestFocus(script: Self.focusEditorScript) {
            ComposeSendOwnership.applyIfCurrent(
                captured: presentation,
                current: replyPresentationContext,
                overlayOpen: isVisible
            ) {}
        }
    }

    private var replyDraftRequest: DraftSaveRequest? {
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

    private func startReplyDraftSession(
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

    private func stageReplyUserMutation(_ request: DraftSaveRequest) {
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
    private func closeReplyDraftSession(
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

    private func transitionReplyMode() {
        let teardown = closeReplyDraftSession()
        prefill(after: teardown)
    }

    private func send() {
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
            to: toEmails,
            cc: RecipientParsing.parse(cc),
            bcc: RecipientParsing.parse(bcc),
            subject: context.subject,
            bodyHTML: ReplyBuilder.outgoingHTML(userHTML: bodyHTML, context: context),
            fromIdentity: fromIdentity,
            replyToRFCMessageID: context.replyToRFCMessageID,
            threadID: context.threadID,
            draftID: activeDraftKey,
            attachments: attachments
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

    private func selectFromIdentity(_ identity: SendAsIdentity) {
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

    private var replyPresentationContext: ComposeAttachmentCompletionContext? {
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
    private func restoreReplyDraft(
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

    private var hasReplyUserContent: Bool {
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

    private func chooseAttachments() {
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

    private var attachmentDropDescriptor: OutgoingAttachmentControlDescriptor {
        OutgoingAttachmentAccessibility.dropTarget(for: .reply, isEnabled: !isSending)
    }

    private func ingest(_ urls: [URL]) {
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

    private func removeAttachment(_ attachment: OutgoingAttachment) {
        guard !isSending,
              let index = attachments.firstIndex(where: { $0.id == attachment.id })
        else { return }
        attachments.remove(at: index)
    }

    private func discard() {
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
