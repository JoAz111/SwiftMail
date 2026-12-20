// SPDX-License-Identifier: MIT

// Renders primary navigation, mailbox selection, sync status, and the active-account
// footer over native sidebar material. Mailbox and account state remain in stores; this
// file maps those contracts into sidebar-specific labels, symbols, and actions.

import SwiftUI

struct SidebarView: View {
    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    let account: Account?
    let schedule: ScheduleStore
    let auth: AuthState
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @AppStorage("swiftmail.sidebar.labelsExpanded") private var labelsExpanded = true
    @State private var labelsHeaderHovered = false
    @State private var creatingLabel = false
    @State private var newLabel = ""
    @State var draggedLabelID: GmailLabel.ID?
    @State private var labelPendingDeletion: GmailLabel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
                .frame(height: LayoutMetrics.titlebarHeight)

            MailSegments(choices: [false, true], selection: $ui.showsCalendar) { calendar in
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
                Text("Search mail").mailTypography(13)
                Spacer(minLength: 3)
                Text("⌘K").mailTypography(12)
            }
            .foregroundStyle(AppPalette.textMuted)
            .padding(.horizontal, 10).frame(height: 32)
            .background(AppPalette.bgActive, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AppPalette.border, lineWidth: 0.5) }
        }
        .buttonStyle(MailButtonStyle(.row))
        .accessibilityIdentifier("sidebar.commandPalette")
        .help("Search mail and commands (⌘K)")
        .padding(.horizontal, 12).padding(.vertical, 11)

        // User labels are unbounded. Keep the sync state and account footer
        // pinned while the navigation region scrolls at compact heights.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Mailboxes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppPalette.textMuted)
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
                                    .mailTypography(12, .medium)

                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 34)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppPalette.textMuted)
                        .accessibilityIdentifier("sidebar.labels.toggle")
                        .accessibilityLabel("Labels")
                        .accessibilityValue(labelsExpanded ? "Expanded" : "Collapsed")
                        .accessibilityHint(labelsExpanded ? "Collapses custom labels" : "Expands custom labels")
                        .accessibilityAddTraits(.isHeader)
                        .background(
                            labelsHeaderHovered ? AppPalette.bgHover : .clear,
                            in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                        )
                        .onHover { labelsHeaderHovered = $0 }
                        .overlay(alignment: .trailing) {
                            Button {
                                newLabel = ""
                                creatingLabel = true
                            } label: {
                                Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(AppPalette.textMuted).frame(width: 28, height: 28)
                            }
                            .buttonStyle(MailButtonStyle(.icon)).help("New label")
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
                tint: AppPalette.statusError
            ))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        } else if let notice = store.mailboxActionRejectionNotice {
            SidebarStatusRow(status: SidebarStatusPresentation(
                label: notice,
                systemImage: "exclamationmark.triangle",
                tint: AppPalette.statusError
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
