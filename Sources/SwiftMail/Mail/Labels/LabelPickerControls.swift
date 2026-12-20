// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct LabelPickerKeyboardMonitor: NSViewRepresentable {
    let onCommand: (LabelPickerKeyboardCommand) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCommand: onCommand)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.onCommand = onCommand
        context.coordinator.start()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onCommand = onCommand
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var onCommand: (LabelPickerKeyboardCommand) -> Void
        private var monitor: Any?

        init(onCommand: @escaping (LabelPickerKeyboardCommand) -> Void) {
            self.onCommand = onCommand
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let command = LabelPickerKeyboardCommand.command(for: KeyPress(event: event))
                else { return event }
                self?.onCommand(command)
                return nil
            }
        }

        func stop() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

struct LabelColorSwatchPicker: View {
    let selection: LabelPastel
    let onSelect: (LabelPastel) -> Void

    private let columns = Array(
        repeating: GridItem(.fixed(22), spacing: 7),
        count: 6
    )

    var body: some View {
        LazyVGrid(columns: columns, spacing: 7) {
            ForEach(LabelPastel.choices) { color in
                Button {
                    onSelect(color)
                } label: {
                    Circle()
                        .fill(Color(hexString: color.backgroundHex) ?? AppPalette.borderSolid)
                        .frame(width: 20, height: 20)
                        .overlay {
                            if selection == color {
                                Circle()
                                    .strokeBorder(.primary.opacity(0.8), lineWidth: 2)
                                    .padding(2)
                            }
                        }
                        .scaleEffect(selection == color ? 1.08 : 1)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(color.name)
                .accessibilityLabel(color.name)
                .accessibilityAddTraits(selection == color ? .isSelected : [])
            }
        }
        .frame(width: 167)
    }
}

struct LabelPickerDropDelegate: DropDelegate {
    let targetID: GmailLabel.ID
    let canReorder: Bool
    @Binding var draggedID: GmailLabel.ID?
    @Binding var dropTargetID: GmailLabel.ID?
    let animation: Animation?
    let move: (GmailLabel.ID, GmailLabel.ID) -> Void

    func dropEntered(info _: DropInfo) {
        guard canReorder, let draggedID, draggedID != targetID else { return }
        dropTargetID = targetID
        withAnimation(animation) {
            move(draggedID, targetID)
        }
    }

    func dropExited(info _: DropInfo) {
        if dropTargetID == targetID {
            dropTargetID = nil
        }
    }

    func dropUpdated(info _: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info _: DropInfo) -> Bool {
        draggedID = nil
        dropTargetID = nil
        return canReorder
    }
}

struct LabelPickerPill: View {
    let label: GmailLabel
    let pending: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.decorativeMotionAllowed) var motionAllowed

    var body: some View {
        let colors = LabelColorPresentation.colors(for: label.colorHex, seed: label.name, colorScheme: colorScheme)
        Text(label.name)
            .font(.system(size: 11, weight: .semibold))
            .tracking(AppTypography.letterSpacing)
            .foregroundStyle(colors.foreground)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                colors.background,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay {
                if pending {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(colors.foreground.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                }
            }
            .animation(motionAllowed ? AppAnimation.release : nil, value: pending)
    }
}
