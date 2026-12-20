// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

struct UndoSendReceipt: View {
    @Environment(\.decorativeMotionAllowed) var motionAllowed
    let pending: PendingSendPresentation
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Message queued")
                        .mailTypography(13, .medium)
                        .foregroundStyle(AppPalette.textPrimary)

                    Text("Your message will send shortly.")
                        .mailTypography(12)
                        .foregroundStyle(AppPalette.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppPalette.textMuted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MailButtonStyle(.icon))
                .accessibilityLabel("Dismiss")
            }

            HStack(spacing: 12) {
                Button("Undo", action: onUndo)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .mailTypography(12, .medium)
                    .disabled(!pending.canUndo)
                    .accessibilityHint("Cancels the pending message and reopens it in compose")

                if pending.canUndo, motionAllowed, pending.createdAt < pending.executeAfter {
                    ProgressView(timerInterval: pending.createdAt...pending.executeAfter, countsDown: true)
                        .progressViewStyle(.linear)
                        .labelsHidden()
                        .controlSize(.mini)
                        .tint(AppPalette.textSecondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(12)
        .frame(width: 360, alignment: .leading)
        .mailOverlayGlass(cornerRadius: LayoutMetrics.radiusLg, interactive: false)
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .mailPanelEntrance()
        .accessibilityIdentifier("pending-send-capsule")
        .accessibilityAnnouncement(
            "Message queued. Your message will send shortly. Undo available."
        )
    }
}

struct SidebarToggleButton: View {
    @Binding var isSidebarVisible: Bool

    var body: some View {
        Button {
            isSidebarVisible.toggle()
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: LayoutMetrics.navigationIconSize))
                .foregroundStyle(AppPalette.textMuted)
                .frame(width: 28, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: LayoutMetrics.radiusSm))
        }
        .buttonStyle(MailButtonStyle(.icon))
        .accessibilityLabel(isSidebarVisible ? "Hide sidebar" : "Show sidebar")
        .accessibilityIdentifier("sidebar.toggle")
    }
}

/// Open a conversation in place of the mailbox, keeping both surfaces warm.
struct CompactMailSurface: View {
    let store: MailStore
    let ui: AppUI
    let settings: SettingsStore
    let intelligence: IntelligenceStore
    let listInset: CGFloat
    let detailInset: CGFloat

    var body: some View {
        let open = store.openedThread != nil
        MailSurfaceStack(threadIsOpen: open, tutorialMode: store.isTutorialMode) {
            ReadingPaneView(store: store, ui: ui, settings: settings, intelligence: intelligence,
                            titlebarLeadingInset: detailInset, mailChromeDisabled: store.isTutorialMode,
                            replyEditorEnabled: !store.isTutorialMode || store.currentTutorialStep.id == .sendReply)
        } threadList: {
            ThreadListView(store: store, ui: ui, titlebarLeadingInset: listInset,
                           isPresented: !open && !ui.showsCalendar)
        }
    }
}

/// Layers the thread list over the reading pane. Both stay mounted;
/// `threadIsOpen` decides which one the user can see and reach.
struct MailSurfaceStack<ReadingPane: View, ThreadList: View>: View {
    let threadIsOpen: Bool
    let tutorialMode: Bool
    @ViewBuilder let readingPane: () -> ReadingPane
    @ViewBuilder let threadList: () -> ThreadList

    var body: some View {
        ZStack {
            // Keep the real inline reply editor mounted while the list is
            // visible so its WKWebView finishes loading before the first Reply.
            readingPane()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(threadIsOpen ? 1 : 0)
                .disabled(!threadIsOpen)
                .allowsHitTesting(threadIsOpen)
                .accessibilityHidden(!threadIsOpen)

            // Hidden, never removed: an `if` here would give the list a new
            // identity on every open, discarding its scroll position, rows,
            // and avatar state. Disabled while hidden so its shortcuts
            // (e.g. Escape to clear a bulk selection) cannot fire.
            threadList()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(threadIsOpen ? 0 : 1)
                .disabled(threadIsOpen || tutorialMode)
                .allowsHitTesting(!threadIsOpen && !tutorialMode)
                .accessibilityHidden(threadIsOpen || tutorialMode)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
