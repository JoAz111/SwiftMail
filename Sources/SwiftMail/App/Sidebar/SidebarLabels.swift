// SPDX-License-Identifier: MIT

import SwiftUI
import UniformTypeIdentifiers

struct SidebarLabelRow: View {
    let label: GmailLabel
    let isActive: Bool
    @Binding var draggedLabelID: GmailLabel.ID?
    let onMove: (GmailLabel.ID, GmailLabel.ID) -> Void
    let onColorChange: (LabelPastel) -> Void
    let onDelete: () -> Void
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var isHovered = false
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
                            .mailTypography(11, .semibold)
                            .foregroundStyle(AppPalette.textPrimary)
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
                            .mailTypography(13)
                            .foregroundStyle(AppPalette.textPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        if let count = label.unreadThreadCount, count > 0 {
                            Text("\(count)")
                                .mailTypography(12)
                                .monospacedDigit()
                                .foregroundStyle(AppPalette.textMuted)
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
                ? AppPalette.navActive
                : (isHovered ? AppPalette.bgHover : Color.clear),
            in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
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
                    .mailTypography(12, .medium)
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
