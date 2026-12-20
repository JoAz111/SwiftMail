// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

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
/// ordering is a persisted SwiftMail display preference because Gmail exposes no
/// custom label ordering field.
struct LabelPickerView: View {
    @Bindable var store: MailStore
    let threadID: MailThread.ID
    let onClose: () -> Void

    @Environment(\.decorativeMotionAllowed) var motionAllowed
    @State private var query = ""
    @State var createsLabel = false
    @State var newLabelName = ""
    @State var newLabelPastel = LabelPastel.choices[0]
    @State var editingColorLabelID: GmailLabel.ID?
    @State var feedback: String?
    @State var feedbackTick = 0
    @State var selectedLabelID: GmailLabel.ID?
    @State var draggedLabelID: GmailLabel.ID?
    @State var dropTargetLabelID: GmailLabel.ID?
    @State var labelPendingDeletion: GmailLabel?
    @FocusState private var fieldFocused: Bool
    @FocusState var newLabelFieldFocused: Bool

    var labels: [GmailLabel] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return store.userLabels }
        return store.userLabels.filter { $0.name.localizedCaseInsensitiveContains(normalized) }
    }

    var canReorder: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var labelIDs: [GmailLabel.ID] {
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
                Divider().overlay(AppPalette.border)
                searchField
                labelList
                Divider().overlay(AppPalette.border)
                footer
            }
            .frame(width: 420)
            .mailOverlayGlass()
            .shadow(color: .black.opacity(0.35), radius: 36, y: 14)
            .mailPanelEntrance()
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
                    .mailTypography(15, .semibold)
                    .foregroundStyle(AppPalette.textPrimary)

                if let targetDescription {
                    Text(targetDescription)
                        .mailTypography(10, .medium)
                        .foregroundStyle(AppPalette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer()
            if let feedback {
                Label(feedback, systemImage: "checkmark")
                    .mailTypography(11, .medium)
                    .foregroundStyle(AppPalette.textSecondary)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MailButtonStyle(.icon))
            .foregroundStyle(AppPalette.textMuted)
            .accessibilityLabel("Close label picker")
        }
        .padding(.horizontal, 14)
        .frame(height: targetDescription == nil ? 44 : 50)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppPalette.textMuted)
            TextField("Search labels", text: $query)
                .textFieldStyle(.plain)
                .mailTypography(13)
                .focused($fieldFocused)
                .onSubmit(toggleSelectedLabel)
                .onKeyPress(.escape) {
                    onClose()
                    return .handled
                }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(10)
    }

    private var labelList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3) {
                    if labels.isEmpty {
                        Text(query.isEmpty ? "No custom labels" : "No matching labels")
                            .mailTypography(12)
                            .foregroundStyle(AppPalette.textMuted)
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
                        .mailTypography(13)
                        .focused($newLabelFieldFocused)
                        .onSubmit(createLabel)
                    Button("Cancel") {
                        withAnimation(labelAnimation) { createsLabel = false }
                    }
                    .buttonStyle(.plain)
                    .mailTypography(11, .medium)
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
                        .foregroundStyle(AppPalette.textMuted)
                }
                .mailTypography(12, .semibold)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppPalette.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 42)
        }
    }
}
