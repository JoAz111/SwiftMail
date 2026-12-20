// SPDX-License-Identifier: MIT

// Renders primary navigation, mailbox selection, sync status, and the active-account
// footer over native sidebar material. Mailbox and account state remain in stores; this
// file maps those contracts into sidebar-specific labels, symbols, and actions.

import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    let account: Account?
    let schedule: ScheduleStore
    let auth: AuthState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("zen.sidebar.labelsExpanded") private var labelsExpanded = true
    @State private var labelsHeaderHovered = false
    @State private var creatingLabel = false
    @State private var newLabel = ""
    @State private var draggedLabelID: GmailLabel.ID?
    @State private var labelPendingDeletion: GmailLabel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
                .frame(height: ZenMetrics.titlebarHeight)

            ZenSegments(choices: [false, true], selection: $ui.showsCalendar) { calendar in
                HStack(spacing: 5) {
                    Image(systemName: calendar ? "calendar" : "envelope")
                        .font(.system(size: 12, weight: .medium))
                    Text(calendar ? "Calendar" : "Mail")
                }
                .help(calendar ? "Calendar (⌘2)" : "Mail (⌘1)")
            }
            .accessibilityLabel("Workspace")
            .padding(.horizontal, 9).padding(.bottom, 9)

            if ui.showsCalendar {
                ScheduleSidebar(schedule: schedule, auth: auth)
            } else {
                mailSidebar
            }
            AccountFooter(ui: ui, account: account)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { SidebarGlassView().ignoresSafeArea() }
        .alert(
            "Delete label?",
            isPresented: Binding(
                get: { labelPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented { labelPendingDeletion = nil }
                }
            ),
            presenting: labelPendingDeletion
        ) { label in
            Button("Delete \(label.name)", role: .destructive) {
                labelPendingDeletion = nil
                _ = store.deleteLabel(label)
            }
            Button("Cancel", role: .cancel) {
                labelPendingDeletion = nil
            }
        } message: { label in
            Text("This removes \(label.name) from Gmail and every conversation using it. The emails themselves will not be deleted.")
        }
    }
    @ViewBuilder
    private var mailSidebar: some View {
        Button { ui.toggle(.commandPalette) } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
                Text("Search mail").zenTypography(13)
                Spacer(minLength: 3)
                Text("⌘K").zenTypography(12)
            }
            .foregroundStyle(ZenPalette.textMuted)
            .padding(.horizontal, 10).frame(height: 32)
            .background(ZenPalette.bgActive, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(ZenPalette.border, lineWidth: 0.5) }
        }
        .buttonStyle(ZenButtonStyle(.row))
        .accessibilityIdentifier("sidebar.commandPalette")
        .help("Search mail and commands (⌘K)")
        .padding(.horizontal, 12).padding(.vertical, 11)

        // User labels are unbounded. Keep the sync state and account footer
        // pinned while the navigation region scrolls at compact heights.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Mailboxes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZenPalette.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 21).padding(.vertical, 9)
                    .accessibilityAddTraits(.isHeader)
                MailboxNavigation(
                    active: store.selectedUserLabelID == nil ? store.mailbox : nil,
                    unreadCount: store.unreadInboxCount,
                    navigate: store.selectMailbox
                )
                .frame(maxWidth: .infinity)
                .frame(height: MailboxNavigation.height)
                .padding(.horizontal, 8)

                if !store.userLabels.isEmpty {
                    VStack(spacing: 0) {
                        Button {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
                                labelsExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 20, height: 20)
                                    .rotationEffect(.degrees(labelsExpanded ? 90 : 0))
                                    .accessibilityHidden(true)

                                Text("Labels")
                                    .zenTypography(12, .medium)

                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 34)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(ZenPalette.textMuted)
                        .accessibilityIdentifier("sidebar.labels.toggle")
                        .accessibilityLabel("Labels")
                        .accessibilityValue(labelsExpanded ? "Expanded" : "Collapsed")
                        .accessibilityHint(labelsExpanded ? "Collapses custom labels" : "Expands custom labels")
                        .accessibilityAddTraits(.isHeader)
                        .background(
                            labelsHeaderHovered ? ZenPalette.bgHover : .clear,
                            in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                        )
                        .onHover { labelsHeaderHovered = $0 }
                        .overlay(alignment: .trailing) {
                            Button {
                                newLabel = ""
                                creatingLabel = true
                            } label: {
                                Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(ZenPalette.textMuted).frame(width: 28, height: 28)
                            }
                            .buttonStyle(ZenButtonStyle(.icon)).help("New label")
                            .accessibilityLabel("New label")
                            .alert("New label", isPresented: $creatingLabel) {
                                TextField("Label name", text: $newLabel)
                                Button("Cancel", role: .cancel) {}
                                Button("Create") {
                                    let name = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                                    _ = store.createLabel(name: name, pastel: .leastUsed(in: store.userLabels))
                                    labelsExpanded = true
                                }.disabled(newLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        if labelsExpanded {
                            VStack(spacing: 0) {
                                ForEach(store.userLabels) { label in
                                    SidebarLabelRow(
                                        label: label,
                                        isActive: store.selectedUserLabelID == label.id,
                                        draggedLabelID: $draggedLabelID,
                                        onMove: { draggedID, targetID in
                                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.14)) {
                                                store.moveLabel(id: draggedID, to: targetID)
                                            }
                                        },
                                        onColorChange: { pastel in
                                            _ = store.setLabelColor(label, pastel: pastel)
                                        },
                                        onDelete: {
                                            labelPendingDeletion = label
                                        }
                                    ) {
                                        Task { @MainActor in
                                            await store.selectUserLabel(label)
                                        }
                                    }
                                }
                            }
                            .transition(
                                reduceMotion
                                    ? .identity
                                    : .move(edge: .top).combined(with: .opacity)
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)
        }

        if store.draftDurabilityDegraded {
            SidebarStatusRow(status: SidebarStatusPresentation(
                label: "Draft not saved",
                systemImage: "exclamationmark.triangle",
                tint: ZenPalette.statusError
            ))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        } else if let notice = store.mailboxActionRejectionNotice {
            SidebarStatusRow(status: SidebarStatusPresentation(
                label: notice,
                systemImage: "exclamationmark.triangle",
                tint: ZenPalette.statusError
            ))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        } else if let status = sidebarStatus(for: store.syncStatus) {
            SidebarStatusRow(
                status: store.syncProgressText.map {
                    SidebarStatusPresentation(
                        label: $0,
                        systemImage: status.systemImage,
                        tint: status.tint
                    )
                } ?? status,
                animates: store.syncStatus == .syncing
            )
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
    }
}

private struct SidebarLabelRow: View {
    let label: GmailLabel
    let isActive: Bool
    @Binding var draggedLabelID: GmailLabel.ID?
    let onMove: (GmailLabel.ID, GmailLabel.ID) -> Void
    let onColorChange: (LabelPastel) -> Void
    let onDelete: () -> Void
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isDropTargeted = false
    @State private var colorPickerPresented = false

    private var dotColor: Color {
        LabelColorPresentation.colors(
            for: label.colorHex,
            seed: label.name,
            colorScheme: colorScheme
        ).background
    }

    private var unreadAccessibilityValue: String {
        guard let count = label.unreadThreadCount else { return "" }
        return count == 1 ? "1 unread thread" : "\(count) unread threads"
    }

    var body: some View {
        ZStack {
            Button(action: action) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            HStack(spacing: 10) {
                Button {
                    colorPickerPresented.toggle()
                } label: {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 9, height: 9)
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                        .scaleEffect(colorPickerPresented ? 1.22 : 1)
                }
                .buttonStyle(.plain)
                .help("Change \(label.name) color")
                .accessibilityLabel("Change \(label.name) color")
                .popover(isPresented: $colorPickerPresented, arrowEdge: .leading) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Label color")
                            .zenTypography(11, .semibold)
                            .foregroundStyle(ZenPalette.textPrimary)
                        LabelColorSwatchPicker(
                            selection: LabelPastel.matching(label.colorHex, seed: label.name)
                        ) {
                            colorPickerPresented = false
                            onColorChange($0)
                        }
                    }
                    .padding(12)
                }

                Button(action: action) {
                    HStack(spacing: 8) {
                        Text(label.name)
                            .zenTypography(13)
                            .foregroundStyle(ZenPalette.textPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        if let count = label.unreadThreadCount, count > 0 {
                            Text("\(count)")
                                .zenTypography(12)
                                .monospacedDigit()
                                .foregroundStyle(ZenPalette.textMuted)
                                .frame(minWidth: 20, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label.name)
                .accessibilityValue(unreadAccessibilityValue)
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 34)
        .background(
            isActive || isDropTargeted
                ? ZenPalette.navActive
                : (isHovered ? ZenPalette.bgHover : Color.clear),
            in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
        )
        .scaleEffect(isDropTargeted ? 1.015 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.78), value: isDropTargeted)
        .contentShape(Rectangle())
        .help("Drag \(label.name) to reorder")
        .onDrag {
            draggedLabelID = label.id
            return NSItemProvider(object: label.id as NSString)
        } preview: {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 9, height: 9)
                Text(label.name)
                    .zenTypography(12, .medium)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            .scaleEffect(1.03)
        }
        .onHover { isHovered = $0 }
        .onDrop(
            of: [UTType.plainText, MailboxDrag.type],
            delegate: SidebarLabelDropDelegate(
                targetID: label.id,
                draggedID: $draggedLabelID,
                isTargeted: $isDropTargeted,
                reduceMotion: reduceMotion,
                move: onMove
            )
        )
        .contextMenu {
            Button("Delete Label…", role: .destructive, action: onDelete)
        }
    }
}

private struct SidebarLabelDropDelegate: DropDelegate {
    let targetID: GmailLabel.ID
    @Binding var draggedID: GmailLabel.ID?
    @Binding var isTargeted: Bool
    let reduceMotion: Bool
    let move: (GmailLabel.ID, GmailLabel.ID) -> Void

    func dropEntered(info: DropInfo) {
        if info.hasItemsConforming(to: [MailboxDrag.type]) {
            isTargeted = MailboxDrag.apply != nil
            return
        }
        guard let draggedID, draggedID != targetID else { return }
        isTargeted = true
        withAnimation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.82)) {
            move(draggedID, targetID)
        }
    }

    func dropExited(info _: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: info.hasItemsConforming(to: [MailboxDrag.type]) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        isTargeted = false
        if info.hasItemsConforming(to: [MailboxDrag.type]) {
            return MailboxDrag.apply?(targetID) ?? false
        }
        return true
    }
}

private struct SidebarStatusPresentation {
    let label: String
    let systemImage: String
    let tint: Color
}

private func sidebarStatus(for status: SyncStatus) -> SidebarStatusPresentation? {
    switch status {
    case .idle:
        nil
    case .syncing:
        SidebarStatusPresentation(label: "Syncing", systemImage: "arrow.triangle.2.circlepath", tint: ZenPalette.textMuted)
    case .offline:
        SidebarStatusPresentation(label: "Offline", systemImage: "wifi.slash", tint: ZenPalette.statusWarning)
    case .syncError(let message):
        SidebarStatusPresentation(label: message, systemImage: "exclamationmark.triangle", tint: ZenPalette.statusError)
    case .processingAction:
        SidebarStatusPresentation(label: "Updating", systemImage: "tray.and.arrow.down", tint: ZenPalette.textMuted)
    case .sending:
        SidebarStatusPresentation(label: "Sending", systemImage: "paperplane", tint: ZenPalette.textMuted)
    case .loginFailed:
        SidebarStatusPresentation(label: "Sign in again", systemImage: "person.crop.circle.badge.exclamationmark", tint: ZenPalette.statusError)
    case .clockMismatch:
        SidebarStatusPresentation(label: "Check clock", systemImage: "clock.badge.exclamationmark", tint: ZenPalette.statusWarning)
    }
}

private struct SidebarStatusRow: View {
    let status: SidebarStatusPresentation
    var animates = false
    @Environment(\.decorativeMotionAllowed) private var motionAllowed

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: status.systemImage)
                .font(.system(size: ZenMetrics.navigationIconSize, weight: .medium))
                .frame(width: ZenMetrics.navigationIconSize, height: ZenMetrics.navigationIconSize)
                .symbolEffect(
                    .rotate.wholeSymbol,
                    options: .repeating.speed(0.85),
                    isActive: animates && motionAllowed
                )

            Text(status.label)
                .zenTypography(11, .medium)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .foregroundStyle(status.tint)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SidebarSymbol: View {
    let systemImage: String

    init(_ systemImage: String) { self.systemImage = systemImage }

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: ZenMetrics.navigationIconSize, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .frame(width: 20, height: 20)
    }
}

private struct AccountFooter: View {
#if DEBUG
    @Environment(AvatarStore.self) private var avatars
#endif
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @Bindable var ui: AppUI
    let account: Account?
    @State private var isHovered = false

    private var name: String { account?.displayName ?? account?.email ?? "SwiftMail" }
    private var email: String { account?.email ?? "Not signed in" }

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(ZenPalette.borderSolid)

            Button { ui.showAccountMenu.toggle() } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(account.map(AccountAvatar.color(for:)) ?? AvatarColor.fill(for: email))
                        .frame(width: 26, height: 26)
                        .overlay {
                            Text(String(name.prefix(1)).uppercased())
                                .zenTypography(12, .semibold)
                                .foregroundStyle(Color.white.opacity(0.92))
                        }
#if DEBUG
                        .overlay {
                            if avatars.isPreview {
                                SenderAvatar(sender: name, email: email, avatarText: String(name.prefix(1)), size: 26)
                            }
                        }
#endif

                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .zenTypography(12, .semibold)
                            .foregroundStyle(ZenPalette.textPrimary)
                            .lineLimit(1)
                        Text(email)
                            .zenTypography(10)
                            .foregroundStyle(ZenPalette.textMuted)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.system(size: ZenMetrics.navigationIconSize))
                        .foregroundStyle(ZenPalette.textMuted)
                        .rotationEffect(.degrees(ui.showAccountMenu ? 180 : 0))
                        .animation(motionAllowed ? ZenAnim.settle : nil, value: ui.showAccountMenu)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (ui.showAccountMenu || isHovered) ? ZenPalette.bgHover : .clear,
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account menu")
            .accessibilityValue("\(email), \(ui.showAccountMenu ? "Expanded" : "Collapsed")")
            .accessibilityAddTraits(ui.showAccountMenu ? .isSelected : [])
            .onHover { isHovered = $0 }
            .padding(8)
        }
    }
}
