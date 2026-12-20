// SPDX-License-Identifier: MIT

// Category and bulk-action chrome around the single AppKit conversation table.

import SwiftUI

struct ThreadListView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    let titlebarLeadingInset: CGFloat
    /// False while a thread covers the list. The list stays mounted (keeping
    /// its scroll position and rows) but must not take accessibility focus or
    /// reconcile selection behind the reading pane.
    var isPresented = true
    @Environment(AvatarStore.self) private var avatars
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.decorativeMotionAllowed) private var motionAllowed

    private var counts: [String: Int] {
        store.threadListProjection.counts
    }

    private var tabs: [String] {
        store.threadListProjection.tabs
    }

    private var listRows: ThreadListRows {
        store.threadListProjection.rows(
            mailbox: store.mailbox,
            activeCategory: ui.activeCategory
        )
    }

    private var displayThreads: [MailThread] {
        listRows.threads
    }

    private var displayThreadIDs: [MailThread.ID] {
        listRows.ids
    }

    private var threadListIdentity: String {
        store.selectedUserLabelID.map { "label:\($0)" } ?? store.mailbox.id
    }

    private var bulkSelectionScopeIdentity: String {
        "\(store.visibleAccountID ?? "none"):\(threadListIdentity):\(ui.activeCategory)"
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.hasBulkSelection {
                bulkSelectionBar
            } else {
                toolbar
            }

            if store.threads.isEmpty {
                if store.isPreparingInbox {
                    Spacer()
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Preparing your inbox…")
                            .mailTypography(14)
                            .foregroundStyle(AppPalette.textMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    Spacer()
                } else if store.mailbox == .inbox {
                    InboxZeroView(celebrate: store.justHitInboxZero)
                } else {
                    Spacer()
                    Text("No messages")
                        .mailTypography(14)
                        .foregroundStyle(AppPalette.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Spacer()
                }
            } else {
                if displayThreads.isEmpty {
                    EmptyCategoryView(category: ui.activeCategory)
                } else {
                    mailboxTable
                }
            }
        }
        .background(AppPalette.bgPrimary)
        .accessibilityIdentifier("mail.threadList.\(store.mailbox.rawValue)")
        .onChange(of: tabs, initial: true) { _, tabs in
            ui.reconcileCategory(among: tabs)
        }
        .onChange(of: displayThreadIDs, initial: true) { _, _ in
            guard isPresented else { return }
            reconcileVisibleRows()
        }
        .onChange(of: isPresented) { _, isPresented in
            // Returning from a thread does what re-mounting used to do.
            guard isPresented else { return }
            reconcileVisibleRows()
        }
        .onChange(of: bulkSelectionScopeIdentity) { _, _ in
            store.clearBulkSelection()
        }
    }

    @State private var checkingMail = false

    private var toolbar: some View {
        HStack(spacing: 12) {
            Text(store.selectedUserLabel?.name ?? store.mailbox.title)
                .font(.system(size: 20, weight: .semibold)).tracking(-0.45).lineLimit(1)
                .foregroundStyle(AppPalette.textPrimary)
            Spacer(minLength: 0)
            if let text = store.offlineStatusText {
                OfflineStatusPill(text: text)
            }
            if store.mailbox == .inbox, store.selectedUserLabelID == nil, !tabs.isEmpty {
                CategoryTabsView(tabs: tabs, counts: counts, active: $ui.activeCategory)
            }
            HStack(spacing: 4) {
                Button {
                    checkingMail = true
                    Task {
                        await store.checkMail()
                        checkingMail = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
                }
                .buttonStyle(MailButtonStyle(.icon))
                .disabled(checkingMail).opacity(checkingMail ? 0.45 : 1)
                .help("Check mail").accessibilityLabel("Check mail")
                Menu {
                    Button("Unread") { search("is:unread") }
                    Button("Starred") { search("is:starred") }
                    Button("With attachments") { search("has:attachment") }
                    Button("From me") { search("from:me") }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle").frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Search across mail").accessibilityLabel("Search across mail")
            }
            .font(.system(size: 14, weight: .medium)).foregroundStyle(AppPalette.textSecondary)
            Button { ui.toggle(.compose) } label: {
                Label("Compose", systemImage: "square.and.pencil")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppPalette.bgPrimary)
                    .padding(.horizontal, 13).frame(height: 31)
                    .background(AppPalette.textPrimary, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(MailButtonStyle(.action)).fixedSize()
            .help("Compose (C)").accessibilityIdentifier("sidebar.compose")
        }
        .padding(.leading, titlebarLeadingInset + 6).padding(.trailing, 17)
        .frame(height: LayoutMetrics.mailboxToolbarHeight)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func search(_ query: String) {
        ui.mailSearchSeed = query
        ui.overlay = .commandPalette
    }

    private var bulkSelectionBar: some View {
        HStack(spacing: 12) {
            Text("\(store.bulkSelectionCount) selected")
                .mailTypography(13, .semibold)
                .monospacedDigit()
                .contentTransition(motionAllowed ? .numericText(value: Double(store.bulkSelectionCount)) : .identity)
                .animation(motionAllowed ? AppAnimation.release : nil, value: store.bulkSelectionCount)
                .foregroundStyle(AppPalette.textPrimary)

            Spacer(minLength: 12)

            Button {
                store.archiveBulkSelection()
            } label: {
                Label("Archive", systemImage: "archivebox")
                    .mailTypography(12, .semibold)
                    .foregroundStyle(AppPalette.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        AppPalette.bgPrimary.opacity(0.62),
                        in: Capsule(style: .continuous)
                    )
            }
            .buttonStyle(MailButtonStyle(.action))

            Button {
                store.clearBulkSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppPalette.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MailButtonStyle(.icon))
            .help("Clear selection")
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.leading, titlebarLeadingInset)
        .padding(.trailing, 12)
        .frame(height: LayoutMetrics.mailboxToolbarHeight)
        .background(AppPalette.bulkSelectionFill)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(store.bulkSelectionCount) messages selected")
    }

    private var mailboxTable: some View {
        MailboxTable(
            rows: listRows,
            scope: bulkSelectionScopeIdentity,
            mailbox: store.mailbox,
            selectedID: store.selectedThreadID,
            selectedIDs: store.bulkSelectedThreadIDs,
            revealID: store.selectionScrollTargetID,
            draftIDs: Set(store.collapsedReplyDrafts.values.filter {
                $0.accountID == store.visibleAccountID
            }.map(\.threadID)),
            isPresented: isPresented,
            store: store,
            avatars: avatars,
            darkMode: ui.rendersEmailDark(systemColorScheme: colorScheme),
            remoteImages: ui.loadRemoteImages,
            motionAllowed: motionAllowed,
            open: openThread,
            snooze: { thread in
                store.select(thread)
                ui.showSnoozePicker = true
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reconcileVisibleRows() {
        store.reconcileSelection(among: displayThreads)
        store.reconcileBulkSelection(among: displayThreadIDs)
        if !store.threads.isEmpty, displayThreads.isEmpty {
            store.threadListNeedsRowsForEmptyProjection()
        }
    }

    private func openThread(_ thread: MailThread) {
        if store.mailbox == .drafts {
            Task {
                if await store.beginDraft(threadID: thread.id) {
                    ui.overlay = .compose
                }
            }
        } else {
            store.open(thread)
        }
    }
}

private struct EmptyCategoryView: View {
    let category: String

    var body: some View {
        Spacer()
        Text("No \(category.lowercased()) messages")
            .mailTypography(14)
            .foregroundStyle(AppPalette.textMuted)
            .frame(maxWidth: .infinity, alignment: .center)
        Spacer()
    }
}
