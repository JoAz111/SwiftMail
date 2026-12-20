// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum LabelPickerKeyboardCommand: Equatable {
    case selectPrevious
    case selectNext
    case beginCreatingLabel

    static func command(for press: KeyPress) -> Self? {
        guard !press.isRepeat, !press.option, !press.control else { return nil }
        if press.command {
            return press.chars == "n" && !press.shift ? .beginCreatingLabel : nil
        }
        if press.shift { return nil }
        if press.isUp { return .selectPrevious }
        if press.isDown { return .selectNext }
        return nil
    }
}

/// Account-backed label picker. Membership and colors update optimistically;
/// ordering is a persisted ZenMail display preference because Gmail exposes no
/// custom label ordering field.
struct LabelPickerView: View {
    @Bindable var store: MailStore
    let threadID: MailThread.ID
    let onClose: () -> Void

    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @State private var query = ""
    @State private var createsLabel = false
    @State private var newLabelName = ""
    @State private var newLabelPastel = LabelPastel.choices[0]
    @State private var editingColorLabelID: GmailLabel.ID?
    @State private var feedback: String?
    @State private var feedbackTick = 0
    @State private var selectedLabelID: GmailLabel.ID?
    @State private var draggedLabelID: GmailLabel.ID?
    @State private var dropTargetLabelID: GmailLabel.ID?
    @State private var labelPendingDeletion: GmailLabel?
    @FocusState private var fieldFocused: Bool
    @FocusState private var newLabelFieldFocused: Bool

    private var labels: [GmailLabel] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return store.userLabels }
        return store.userLabels.filter { $0.name.localizedCaseInsensitiveContains(normalized) }
    }

    private var canReorder: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var labelIDs: [GmailLabel.ID] {
        labels.map(\.id)
    }

    private var targetThread: MailThread? {
        if store.openedThread?.id == threadID {
            return store.openedThread
        }
        if store.selectedThread?.id == threadID {
            return store.selectedThread
        }
        return store.threads.first { $0.id == threadID }
    }

    private var targetDescription: String? {
        guard let targetThread else { return nil }
        let sender = targetThread.senderSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = targetThread.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return [sender, subject]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea().onTapGesture(perform: onClose)

            VStack(spacing: 0) {
                header
                Divider().overlay(ZenPalette.border)
                searchField
                labelList
                Divider().overlay(ZenPalette.border)
                footer
            }
            .frame(width: 420)
            .zenOverlayGlass()
            .shadow(color: .black.opacity(0.35), radius: 36, y: 14)
            .zenPanelEntrance()
        }
        .onAppear {
            fieldFocused = true
            reconcileSelection()
        }
        .onChange(of: labelIDs) { _, _ in
            reconcileSelection()
        }
        .background {
            LabelPickerKeyboardMonitor { command in
                handleKeyboardCommand(command)
            }
        }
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
                deleteLabel(label)
            }
            Button("Cancel", role: .cancel) {
                labelPendingDeletion = nil
            }
        } message: { label in
            Text("This removes \(label.name) from Gmail and every conversation using it. The emails themselves will not be deleted.")
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Labels")
                    .zenTypography(15, .semibold)
                    .foregroundStyle(ZenPalette.textPrimary)

                if let targetDescription {
                    Text(targetDescription)
                        .zenTypography(10, .medium)
                        .foregroundStyle(ZenPalette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer()
            if let feedback {
                Label(feedback, systemImage: "checkmark")
                    .zenTypography(11, .medium)
                    .foregroundStyle(ZenPalette.textSecondary)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ZenButtonStyle(.icon))
            .foregroundStyle(ZenPalette.textMuted)
            .accessibilityLabel("Close label picker")
        }
        .padding(.horizontal, 14)
        .frame(height: targetDescription == nil ? 44 : 50)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ZenPalette.textMuted)
            TextField("Search labels", text: $query)
                .textFieldStyle(.plain)
                .zenTypography(13)
                .focused($fieldFocused)
                .onSubmit(toggleSelectedLabel)
                .onKeyPress(.escape) {
                    onClose()
                    return .handled
                }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(ZenPalette.bgHover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(10)
    }

    private var labelList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3) {
                    if labels.isEmpty {
                        Text(query.isEmpty ? "No custom labels" : "No matching labels")
                            .zenTypography(12)
                            .foregroundStyle(ZenPalette.textMuted)
                            .padding(.vertical, 20)
                    }
                    ForEach(labels) { label in
                        labelRow(label)
                            .id(label.id)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 7)
            }
            .frame(maxHeight: 390)
            .onChange(of: selectedLabelID) { _, selectedID in
                guard let selectedID else { return }
                withAnimation(labelAnimation) {
                    proxy.scrollTo(selectedID, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if createsLabel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("New label name", text: $newLabelName)
                        .textFieldStyle(.plain)
                        .zenTypography(13)
                        .focused($newLabelFieldFocused)
                        .onSubmit(createLabel)
                    Button("Cancel") {
                        withAnimation(labelAnimation) { createsLabel = false }
                    }
                    .buttonStyle(.plain)
                    .zenTypography(11, .medium)
                    Button("Create", action: createLabel)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newLabelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                LabelColorSwatchPicker(selection: newLabelPastel) {
                    newLabelPastel = $0
                }
            }
            .padding(12)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
            Button {
                beginCreatingLabel()
            } label: {
                HStack {
                    Label("New label", systemImage: "plus")
                    Spacer()
                    Text("⌘N")
                        .foregroundStyle(ZenPalette.textMuted)
                }
                .zenTypography(12, .semibold)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(ZenPalette.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 42)
        }
    }

    private func labelRow(_ label: GmailLabel) -> some View {
        let applied = store.isLabelApplied(label, to: threadID)
        let pending = store.pendingLabelIDs.contains(label.id)
        let keyboardSelected = selectedLabelID == label.id
        return HStack(spacing: 7) {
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
                        .zenTypography(11, .semibold)
                        .foregroundStyle(ZenPalette.textPrimary)
                    LabelColorSwatchPicker(
                        selection: LabelPastel.matching(label.colorHex, seed: label.name)
                    ) {
                        updateColor(label, pastel: $0)
                    }
                }
                .padding(12)
            }

            Spacer(minLength: 8)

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
                    .foregroundStyle(applied ? ZenPalette.textPrimary : ZenPalette.textMuted)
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
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(
            keyboardSelected || dropTargetLabelID == label.id
                ? ZenPalette.navActive
                : (applied ? ZenPalette.bgHover : Color.clear),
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
                targetID: label.id,
                canReorder: canReorder,
                draggedID: $draggedLabelID,
                dropTargetID: $dropTargetLabelID,
                animation: labelAnimation,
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

    private var labelAnimation: Animation? {
        motionAllowed ? ZenAnim.settle : nil
    }

    private func createLabel() {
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

    private func beginCreatingLabel() {
        newLabelPastel = LabelPastel.leastUsed(in: store.userLabels)
        withAnimation(labelAnimation) { createsLabel = true }
        Task { @MainActor in
            await Task.yield()
            newLabelFieldFocused = true
        }
    }

    private func deleteLabel(_ label: GmailLabel) {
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

    private func reconcileSelection() {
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

    private func handleKeyboardCommand(_ command: LabelPickerKeyboardCommand) {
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

    private func toggleSelectedLabel() {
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
}

private struct LabelPickerKeyboardMonitor: NSViewRepresentable {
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
                        .fill(Color(hexString: color.backgroundHex) ?? ZenPalette.borderSolid)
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

private struct LabelPickerDropDelegate: DropDelegate {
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

private struct LabelPickerPill: View {
    let label: GmailLabel
    let pending: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.decorativeMotionAllowed) private var motionAllowed

    var body: some View {
        let colors = LabelColorPresentation.colors(for: label.colorHex, seed: label.name, colorScheme: colorScheme)
        Text(label.name)
            .font(.system(size: 11, weight: .semibold))
            .tracking(ZenType.letterSpacing)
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
            .animation(motionAllowed ? ZenAnim.release : nil, value: pending)
    }
}
