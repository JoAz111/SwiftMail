// SPDX-License-Identifier: MIT

// Presents an opened conversation, its attachments, and the persistent inline reply card.
// Message loading and actions remain in `MailStore`; HTML isolation stays in the rendering
// pipeline, while this file coordinates view-local sizing, avatar, download, and draft state.

import SwiftUI
import AppKit

struct ReadingPaneView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    @Bindable var settings: SettingsStore
    @Bindable var intelligence: IntelligenceStore
    let titlebarLeadingInset: CGFloat
    var mailChromeDisabled = false
    var replyEditorEnabled = true
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(AvatarStore.self) var avatars
    @State var allowedImageRevision: UInt64?
    @State var renderMetadata = ReadingPaneRenderMetadata.empty
    @State var renderedDocument = EmailDocumentRenderCache.lightPlaceholder
    @State var renderedDocumentKey: ReadingPaneDocumentCacheKey?
    @State var scrollPosition = ScrollPosition(y: 0)
    @State var shield = MailShieldStore()
    @State var inlineReplyAnchor: WebKitWarmer.InlineReplyAnchor?
    @State var replyBodyOrigin = CGPoint.zero
    @State var replyEditorSize = CGSize(width: 640, height: 260)
    @State var readingViewportHeight: CGFloat = 0
    @State var attachmentQuickLookRequest: AttachmentQuickLookRequest?
    @State var attachmentOperationTask: Task<Void, Never>?
    private let threadBottomAnchor = "thread-bottom"

    var rendersEmailDark: Bool {
        ui.rendersEmailDark(systemColorScheme: colorScheme)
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
                        .buttonStyle(MailButtonStyle(.row))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppPalette.textSecondary)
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
                    .frame(height: LayoutMetrics.titlebarHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Divider().overlay(AppPalette.border) }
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
                                        .foregroundStyle(AppPalette.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                    let labels = store.appliedUserLabels(to: thread.id)
                                    let count = max(thread.messageCount, store.openedMessages.count)
                                    if count > 1 || !labels.isEmpty {
                                        HStack(spacing: 10) {
                                            if count > 1 {
                                                Text("\(count) messages")
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(AppPalette.textMuted)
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
                                        .mailTypography(12, .medium)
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
                                    .foregroundStyle(AppPalette.textMuted)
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
        .background(AppPalette.bgPrimary)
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
}
