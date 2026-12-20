// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

/// Every input that changes the Zen card document.
struct ZenDocumentKey: Equatable, Sendable {
    let threadID: MailThread.ID
    let bodyHTML: String
    let remoteImages: Bool
    let darkMode: Bool
}

/// The Zen card document, built once per `ZenDocumentKey` away from `body`.
struct ZenRenderedDocument: Equatable, Sendable {
    let key: ZenDocumentKey
    let document: EmailHTMLDocument.RenderedDocument

    static func needsRender(_ current: ZenRenderedDocument?, for key: ZenDocumentKey) -> Bool {
        current?.key != key
    }

    /// Builds the document off the main actor; the HTML/CSS assembly and
    /// entry-path hashing scale with the body size.
    static func render(_ key: ZenDocumentKey) async -> ZenRenderedDocument {
        await Task.detached(priority: .userInitiated) {
            ZenRenderedDocument(
                key: key,
                document: EmailHTMLDocument.makeRendered(
                    bodyHTML: key.bodyHTML,
                    remoteImages: key.remoteImages,
                    darkMode: key.darkMode
                )
            )
        }.value
    }

    /// A stale document stays mounted (the pooled web view keeps its page),
    /// but another thread's body is never shown under this thread's subject.
    func isPresentable(for threadID: MailThread.ID) -> Bool {
        key.threadID == threadID
    }
}

/// Full-screen distraction-free triage: animated
/// countdown counter, one email card at a time, keyboard-first action bar,
/// and an Inbox Zero celebration with session stats.
struct ZenModeView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.decorativeMotionAllowed) private var allowsDecorativeMotion
    @State private var bodyHeight: CGFloat = 400
    @State private var renderedDocument: ZenRenderedDocument?

    private var rendersEmailDark: Bool {
        ui.rendersEmailDark(systemColorScheme: colorScheme)
    }

    private func documentKey(for thread: MailThread) -> ZenDocumentKey {
        ZenDocumentKey(
            threadID: thread.id,
            bodyHTML: store.zenBodyHTML,
            remoteImages: ui.loadRemoteImages,
            darkMode: rendersEmailDark
        )
    }

    var body: some View {
        ZStack {
            AppPalette.bgPrimary.ignoresSafeArea()

            if store.isTutorialCelebrating {
                tutorialCelebration
            } else if store.isZenEmpty {
                emptyState
            } else if store.isZenCelebrating {
                celebration
            } else if let thread = store.selectedThread {
                VStack(spacing: 0) {
                    counter

                    VStack(alignment: .leading, spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                Color.clear
                                    .frame(height: 0)
                                    .id(thread.id)
                                messageHeader(thread)
                                if let renderedDocument {
                                    EmailBodyWebView(
                                        document: renderedDocument.document,
                                        contentHeight: $bodyHeight,
                                        surface: .zen,
                                        presentationID: renderedDocument.key.threadID
                                    )
                                    .frame(height: max(bodyHeight, 120))
                                    .opacity(renderedDocument.isPresentable(for: thread.id) ? 1 : 0)
                                }
                            }
                            .onChange(of: store.selectedThreadID, initial: true) { _, id in
                                guard id == thread.id else { return }
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    proxy.scrollTo(thread.id, anchor: .top)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    ZenActionBar(
                        store: store,
                        onSnooze: { ui.showSnoozePicker = true },
                        onReply: { mode in
                            ui.closeOverlay()
                            store.openSelectedThread()
                            store.showReplyCard(mode: mode)
                        },
                        onForward: {
                            if store.beginForward() {
                                ui.overlay = .compose
                            }
                        }
                    )
                }
                .frame(maxWidth: ZenActionBarLayout.columnWidth)
                .padding(.top, 40)
                .padding(.horizontal, 24)
                .padding(.bottom, 22)
                .task(id: store.selectedThreadID) {
                    bodyHeight = 400
                    await store.loadZenMessages()
                }
                .task(id: documentKey(for: thread)) {
                    let key = documentKey(for: thread)
                    guard ZenRenderedDocument.needsRender(renderedDocument, for: key) else { return }
                    let rendered = await ZenRenderedDocument.render(key)
                    guard !Task.isCancelled else { return }
                    renderedDocument = rendered
                }
            }
        }
    }

    private func messageHeader(_ thread: MailThread) -> some View {
        let latest = store.zenMessage
        let sender = latest?.senderName ?? thread.sender
        let email = latest?.senderEmail ?? thread.senderEmail
        return VStack(alignment: .leading, spacing: 21) {
            Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                .font(.system(size: 26, weight: .semibold)).tracking(-0.45)
                .foregroundStyle(AppPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 11) {
                SenderAvatar(sender: sender, email: email, avatarText: String(sender.prefix(1)), size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(sender).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppPalette.textPrimary)
                    Text(email).mailTypography(12).foregroundStyle(AppPalette.textMuted)
                }.lineLimit(1)
                Spacer()
                if thread.messageCount > 1 {
                    Button {
                        ui.closeOverlay()
                        store.openSelectedThread()
                    } label: {
                        Label("\(thread.messageCount)", systemImage: "bubble.left.and.bubble.right")
                            .padding(.horizontal, 7).frame(height: 25)
                            .background(AppPalette.bgSecondary, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(MailButtonStyle(.row))
                    .accessibilityLabel("Open all \(thread.messageCount) messages")
                    .help("Open full conversation")
                }
                Text(thread.rowDateLabel).help(thread.fullDateLabel)
                Button {
                    _ = store.toggleStarred(threadID: thread.id)
                } label: {
                    Image(systemName: thread.isStarred ? "star.fill" : "star")
                        .font(.system(size: 15)).frame(width: 27, height: 27)
                        .foregroundStyle(thread.isStarred ? AppPalette.starred : AppPalette.textMuted)
                }
                .buttonStyle(MailButtonStyle(.icon))
                .accessibilityLabel(thread.isStarred ? "Unstar" : "Star")
            }
            .font(.system(size: 12)).foregroundStyle(AppPalette.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13).padding(.top, 24).padding(.bottom, 14)
    }

    private var counter: some View {
        let left = store.threads.count
        let total = max(1, left + store.zenActioned)
        return HStack(spacing: 12) {
            Label("Zen Mode", systemImage: "circle.lefthalf.filled")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            ProgressView(value: Double(store.zenActioned), total: Double(total))
                .progressViewStyle(.linear).tint(AppPalette.textSecondary)
                .frame(width: 108).accessibilityLabel("Mail triaged")
            Text("\(left) left").monospacedDigit()
                .contentTransition(allowsDecorativeMotion ? .numericText(countsDown: true) : .identity)
            Divider().frame(height: 15)
            Button { ui.closeOverlay() } label: {
                HStack(spacing: 7) {
                    Text("Exit")
                    Text("esc").font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 5).frame(height: 18)
                        .background(AppPalette.bgActive, in: RoundedRectangle(cornerRadius: 4))
                }.frame(height: 28)
            }
            .buttonStyle(MailButtonStyle(.row))
            .accessibilityLabel("Exit Zen Mode")
        }
        .font(.system(size: 13)).foregroundStyle(AppPalette.textMuted)
        .padding(.horizontal, 12).padding(.bottom, 13)
        .overlay(alignment: .bottom) { Divider() }
        .animation(allowsDecorativeMotion ? AppAnimation.settle : nil, value: left)
    }

    /// Shown when Zen was entered with nothing to triage; exits on its own.
    private var emptyState: some View {
        VStack(spacing: 12) {
            InboxZeroMark(celebrate: false)
            Text("Nothing to triage")
                .mailTypography(16)
                .foregroundStyle(AppPalette.textMuted)
        }
        .task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  ui.overlay == .zen,
                  store.isZenEmpty
            else { return }
            ui.closeOverlay()
        }
    }

    private var celebration: some View {
        VStack(spacing: 12) {
            InboxZeroMark(celebrate: true)
            Text("Inbox Zero")
                .mailTypography(34, .bold)
                .foregroundStyle(AppPalette.textPrimary)
            Text("\(store.zenActioned) email\(store.zenActioned == 1 ? "" : "s") triaged in \(elapsedString)")
                .mailTypography(14)
                .foregroundStyle(AppPalette.textMuted)
        }
        .task {
            do {
                try await Task.sleep(for: .seconds(3.5))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  ui.overlay == .zen,
                  store.isZenCelebrating
            else { return }
            ui.closeOverlay()
        }
    }

    private var elapsedString: String {
        let elapsed = max(0, Int(Date().timeIntervalSince(store.zenStartedAt).rounded()))
        let minutes = elapsed / 60
        let seconds = elapsed % 60
        return minutes > 0 ? "\(minutes)m \(String(format: "%02d", seconds))s" : "\(seconds)s"
    }

    /// Calm tutorial handoff. No auto-exit — Esc is the documented dismissal
    /// and is routed by TutorialKeyRouter to finishTutorial.
    private var tutorialCelebration: some View {
        VStack(spacing: 0) {
            Image(systemName: "checkmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(OnboardingVisualStyle.ink)
                .frame(width: 48, height: 48)
                .background(Color.white.opacity(0.92), in: Circle())
                .padding(.top, 36)

            Text("You know the flow.")
                .mailTypography(34, .semibold)
                .tracking(-0.75)
                .foregroundStyle(OnboardingVisualStyle.inkText)
                .padding(.top, 20)

            Text("You finished the tutorial.")
                .mailTypography(13)
                .foregroundStyle(OnboardingVisualStyle.inkSecondary)
                .padding(.top, 10)

            OnboardingKeycap(text: "Esc", compact: true)
                .padding(.top, 22)

            Text("Press Esc to continue.")
                .mailTypography(10.5)
                .foregroundStyle(OnboardingVisualStyle.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
        }
        .padding(34)
        .frame(maxWidth: 540)
        .background(OnboardingVisualStyle.ink, in: RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .stroke(OnboardingVisualStyle.inkHairline, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.24), radius: 30, y: 14)
        .padding(30)
    }
}
