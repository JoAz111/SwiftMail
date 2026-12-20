// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension LabelPickerView {
    func labelRow(_ label: GmailLabel) -> some View {
        let applied = store.isLabelApplied(label, to: threadID)
        let pending = store.pendingLabelIDs.contains(label.id)
        let keyboardSelected = selectedLabelID == label.id
        return HStack(spacing: 7) {
            colorPicker(label, pending: pending)

            Spacer(minLength: 8)

            toggleLabel(label, applied: applied, pending: pending)
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(
            keyboardSelected || dropTargetLabelID == label.id
                ? AppPalette.navActive
                : (applied ? AppPalette.bgHover : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .scaleEffect(dropTargetLabelID == label.id ? 1.01 : 1)
        .contentShape(Rectangle())
        .help(canReorder && !pending ? "Drag \(label.name) to reorder" : label.name)
        .onDrag {
            guard canReorder, !pending else { return NSItemProvider() }
            draggedLabelID = label.id
            return NSItemProvider(object: label.id as NSString)
        } preview: {
            LabelPickerPill(label: label, pending: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                .scaleEffect(1.03)
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(applied ? "Applied" : "Not applied")
        .onHover { isHovered in
            if isHovered {
                selectedLabelID = label.id
            }
        }
        .onDrop(
            of: [UTType.plainText],
            delegate: LabelPickerDropDelegate(
                targetID: label.id, canReorder: canReorder, draggedID: $draggedLabelID,
                dropTargetID: $dropTargetLabelID, animation: labelAnimation,
                move: store.moveLabel(id:to:)
            )
        )
        .contextMenu {
            Button("Delete Label…", role: .destructive) {
                selectedLabelID = label.id
                labelPendingDeletion = label
            }
            .disabled(pending)
        }
    }

    var labelAnimation: Animation? {
        motionAllowed ? AppAnimation.settle : nil
    }

    func createLabel() {
        let name = newLabelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let task = store.createLabel(name: name, pastel: newLabelPastel)
        newLabelName = ""
        withAnimation(labelAnimation) { createsLabel = false }
        Task { @MainActor in
            guard let label = await task.value else {
                showFeedback("Couldn’t create")
                return
            }
            _ = store.setLabel(label, applied: true, threadID: threadID)
            showFeedback("Created & added")
        }
    }

    func beginCreatingLabel() {
        newLabelPastel = LabelPastel.leastUsed(in: store.userLabels)
        withAnimation(labelAnimation) { createsLabel = true }
        Task { @MainActor in
            await Task.yield()
            newLabelFieldFocused = true
        }
    }

    func deleteLabel(_ label: GmailLabel) {
        labelPendingDeletion = nil
        let task = store.deleteLabel(label)
        Task { @MainActor in
            if await task.value {
                showFeedback("Deleted")
            } else {
                showFeedback("Couldn’t delete")
            }
        }
    }

    private func updateColor(_ label: GmailLabel, pastel: LabelPastel) {
        editingColorLabelID = nil
        let task = store.setLabelColor(label, pastel: pastel)
        Task { @MainActor in
            if await task.value {
                showFeedback("Color updated")
            } else {
                showFeedback("Color unchanged")
            }
        }
    }

    private func showFeedback(_ message: String) {
        feedbackTick += 1
        withAnimation(labelAnimation) { feedback = message }
        let tick = feedbackTick
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard feedbackTick == tick else { return }
            withAnimation(labelAnimation) { feedback = nil }
        }
    }

    func reconcileSelection() {
        guard !labelIDs.isEmpty else {
            selectedLabelID = nil
            return
        }
        if let selectedLabelID, labelIDs.contains(selectedLabelID) { return }
        selectedLabelID = labelIDs[0]
    }

    private func moveSelection(_ offset: Int) {
        guard !labelIDs.isEmpty else { return }
        let current = selectedLabelID.flatMap(labelIDs.firstIndex(of:)) ?? 0
        let next = (current + offset % labelIDs.count + labelIDs.count) % labelIDs.count
        selectedLabelID = labelIDs[next]
    }

    func handleKeyboardCommand(_ command: LabelPickerKeyboardCommand) {
        switch command {
        case .selectPrevious:
            guard !createsLabel else { return }
            moveSelection(-1)
        case .selectNext:
            guard !createsLabel else { return }
            moveSelection(1)
        case .beginCreatingLabel:
            beginCreatingLabel()
        }
    }

    func toggleSelectedLabel() {
        guard let selectedLabelID,
              let label = labels.first(where: { $0.id == selectedLabelID }),
              !store.pendingLabelIDs.contains(label.id)
        else { return }
        let applied = store.isLabelApplied(label, to: threadID)
        withAnimation(labelAnimation) {
            _ = store.setLabel(label, applied: !applied, threadID: threadID)
            showFeedback(applied ? "Removed" : "Added")
        }
    }

    private func colorPicker(_ label: GmailLabel, pending: Bool) -> some View {
        Button {
            guard !pending else { return }
            selectedLabelID = label.id
            editingColorLabelID = label.id
        } label: {
            LabelPickerPill(label: label, pending: pending)
        }
        .buttonStyle(.plain)
        .disabled(pending)
        .help("Change \(label.name) color")
        .popover(
            isPresented: Binding(
                get: { editingColorLabelID == label.id },
                set: { isPresented in
                    if !isPresented, editingColorLabelID == label.id {
                        editingColorLabelID = nil
                    }
                }
            ),
            arrowEdge: .trailing
        ) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Label color")
                    .mailTypography(11, .semibold)
                    .foregroundStyle(AppPalette.textPrimary)
                LabelColorSwatchPicker(selection: LabelPastel.matching(label.colorHex, seed: label.name)) {
                    updateColor(label, pastel: $0)
                }
            }
            .padding(12)
        }
    }

    private func toggleLabel(_ label: GmailLabel, applied: Bool, pending: Bool) -> some View {
        Button {
            guard !pending else { return }
            selectedLabelID = label.id
            withAnimation(labelAnimation) {
                _ = store.setLabel(label, applied: !applied, threadID: threadID)
                showFeedback(applied ? "Removed" : "Added")
            }
        } label: {
            Image(systemName: applied ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(applied ? AppPalette.textPrimary : AppPalette.textMuted)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, options: .speed(2), value: applied)
                .symbolEffectsRemoved(!motionAllowed)
                .frame(width: 25, height: 25)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pending)
        .accessibilityLabel(applied ? "Remove \(label.name)" : "Add \(label.name)")
    }
}
