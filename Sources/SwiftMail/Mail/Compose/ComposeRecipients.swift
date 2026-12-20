// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ComposeView {
    // A single recipient row — plain TextField with contact autocomplete and
    // optional trailing content. Suggestions render inline under the focused
    // field; clicking one completes the fragment being typed.
    @ViewBuilder
    func recipientRow(
        placeholder: String,
        text: Binding<String>,
        field: RecipientField,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(placeholder).mailTypography(13).foregroundStyle(AppPalette.textMuted)
                    .frame(width: 46, alignment: .leading)
                TextField("", text: text)
                    .textFieldStyle(.plain)
                    .mailTypography(13)
                    .foregroundStyle(AppPalette.textPrimary)
                    .frame(minHeight: 32)
                    .focused($focusedRecipientField, equals: field)
                    .accessibilityIdentifier("compose.\(placeholder.lowercased())")
                    .task(id: "\(text.wrappedValue)|\(String(describing: focusedRecipientField))") {
                        guard focusedRecipientField == field else {
                            suggestions = []
                            return
                        }
                        let request = RecipientAutocompleteRequest(text: text.wrappedValue)
                        // Keep what still matches while the debounced lookup runs.
                        suggestions = RecipientSuggestionFilter.retained(suggestions, matching: request.token)
                        if !suggestions.indices.contains(selectedSuggestionIndex) { selectedSuggestionIndex = 0 }
                        try? await Task.sleep(for: .milliseconds(150)) // debounce typing
                        guard !Task.isCancelled,
                              request.isCurrent(
                                text: text.wrappedValue,
                                isFocused: focusedRecipientField == field
                              )
                        else { return }
                        let matches = await store.contactSuggestions(for: request.token)
                        guard !Task.isCancelled,
                              request.isCurrent(
                                text: text.wrappedValue,
                                isFocused: focusedRecipientField == field
                              )
                        else { return }
                        suggestions = matches
                        selectedSuggestionIndex = 0
                    }
                    .onSubmit {
                        if acceptSelectedSuggestion(into: text) {
                            advanceAfterRecipient(field)
                        } else {
                            advanceAfterRecipient(field)
                        }
                    }
                trailing()
            }

            if focusedRecipientField == field && !suggestions.isEmpty {
                contactSuggestions(text: text, field: field)
            }
        }
    }

    private func acceptSelectedSuggestion(into text: Binding<String>) -> Bool {
        guard let contact = suggestions[safe: selectedSuggestionIndex] ?? suggestions.first else {
            return false
        }
        text.wrappedValue = RecipientParsing.completing(text.wrappedValue, with: contact.email)
        suggestions = []
        selectedSuggestionIndex = 0
        return true
    }

    private func advanceAfterRecipient(_ field: RecipientField) {
        switch field {
        case .to:
            focusedRecipientField = nil
            subjectFocused = true
        case .cc:
            focusedRecipientField = .bcc
        case .bcc:
            focusedRecipientField = nil
            subjectFocused = true
        }
    }

    private func contactSuggestions(text: Binding<String>, field: RecipientField) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, contact in
                Button {
                    text.wrappedValue = RecipientParsing.completing(text.wrappedValue, with: contact.email)
                    suggestions = []
                    selectedSuggestionIndex = 0
                    advanceAfterRecipient(field)
                } label: {
                    HStack(spacing: 8) {
                        if let name = contact.name, !name.isEmpty {
                            Text(name)
                                .mailTypography(12, .medium)
                                .foregroundStyle(AppPalette.textPrimary)
                        }
                        Text(contact.email)
                            .mailTypography(12)
                            .foregroundStyle(AppPalette.textMuted)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(index == selectedSuggestionIndex ? AppPalette.bgHover : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(contact.name.map { "\($0), \(contact.email)" } ?? contact.email)
                .accessibilityAddTraits(index == selectedSuggestionIndex ? .isSelected : [])
                .onHover { hovering in
                    if hovering { selectedSuggestionIndex = index }
                }
            }
        }
        .padding(4)
        .background(AppPalette.menuSurface, in: RoundedRectangle(cornerRadius: LayoutMetrics.radiusSm))
        .overlay { RoundedRectangle(cornerRadius: LayoutMetrics.radiusSm).stroke(AppPalette.border) }
    }
}
