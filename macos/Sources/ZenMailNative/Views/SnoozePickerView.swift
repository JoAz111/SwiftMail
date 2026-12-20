// SPDX-License-Identifier: MIT

// Presents snooze presets and natural-language date parsing over the active mail surface.
// Parsing is delegated to `MailStore`; applying or dismissing the selection remains the
// caller's responsibility through closures.

import SwiftUI

struct SnoozeQueryResolution: Equatable {
    let query: String
    let option: SnoozeOption?

    /// Rows for the typed `query`. The latest landed parse stays on screen
    /// while the next keystroke's parse is in flight, so rows never blank
    /// between keystrokes; the displayed row is what Enter picks.
    static func rows(
        for query: String,
        latest: SnoozeQueryResolution?,
        presets: [SnoozeOption]
    ) -> [SnoozeOption] {
        guard !query.isEmpty else { return presets }
        return latest?.option.map { [$0] } ?? []
    }

    static func showsNoMatch(for query: String, latest: SnoozeQueryResolution?) -> Bool {
        !query.isEmpty && latest != nil && latest?.option == nil
    }
}

/// Snooze time picker, cloning the Svelte SnoozePicker: a free-text field that
/// parses natural language via the backend ("tomorrow", "in 2 hours"), above
/// quick-pick presets. Enter picks the highlighted row; Esc closes (routed in
/// ContentView). The chosen wake-up time flows out through `onPick`.
struct SnoozePickerView: View {
    @Bindable var store: MailStore
    let onPick: (Int64) -> Void
    let onClose: () -> Void
    var prompt = "Snooze until… (e.g. tomorrow, in 2 hours)"

    @State private var query = ""
    @State private var resolution: SnoozeQueryResolution?
    @State private var selectedIndex = 0
    @FocusState private var fieldFocused: Bool

    /// Presets are computed once per open so rows don't shift mid-interaction.
    @State private var quickOptions = SnoozePresets.quickOptions(now: Date())

    /// A non-empty parse replaces the presets (mirrors the Svelte picker).
    private var options: [SnoozeOption] {
        SnoozeQueryResolution.rows(for: normalizedQuery, latest: resolution, presets: quickOptions)
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    private var showsNoMatch: Bool {
        SnoozeQueryResolution.showsNoMatch(for: normalizedQuery, latest: resolution)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea().onTapGesture(perform: onClose)

            VStack(spacing: 0) {
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .zenTypography(15)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .padding(14)
                    .focused($fieldFocused)
                    .onSubmit(pickHighlighted)
                    .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
                    .onKeyPress(.downArrow) { moveSelection(1); return .handled }

                Divider().overlay(ZenPalette.border)

                VStack(spacing: 2) {
                    if showsNoMatch {
                        Text("No matching time")
                            .zenTypography(12)
                            .foregroundStyle(ZenPalette.textMuted)
                            .padding(.vertical, 14)
                    }
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        optionRow(option, isSelected: index == selectedIndex)
                    }
                }
                .padding(6)
            }
            .frame(width: 420)
            .zenOverlayGlass()
            .shadow(color: .black.opacity(0.4), radius: 40, y: 16)
            .zenPanelEntrance()
        }
        .onAppear { fieldFocused = true }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .task(id: query) {
            selectedIndex = 0
            let input = normalizedQuery
            // Keep the previous parse visible until this one lands; only a
            // cleared field drops it, so stale text never outlives presets.
            guard !input.isEmpty else {
                resolution = nil
                return
            }
            let result = await store.parseSnoozeDate(input)
            // Drop stale results if the query moved on while parsing.
            guard !Task.isCancelled, input == normalizedQuery else { return }
            resolution = SnoozeQueryResolution(query: input, option: result)
        }
    }

    private func optionRow(_ option: SnoozeOption, isSelected: Bool) -> some View {
        Button {
            onPick(option.timestamp)
        } label: {
            HStack {
                Text(option.label)
                    .zenTypography(13, .medium)
                    .foregroundStyle(ZenPalette.textPrimary)
                Spacer()
                Text(option.detail)
                    .zenTypography(12)
                    .foregroundStyle(ZenPalette.textMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(isSelected ? ZenPalette.bgActive : .clear, in: RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.row))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func pickHighlighted() {
        guard let option = options[safe: selectedIndex] ?? options.first else { return }
        onPick(option.timestamp)
    }

    private func moveSelection(_ direction: Int) {
        let next = selectedIndex + direction
        guard options.indices.contains(next) else { return }
        selectedIndex = next
    }
}
