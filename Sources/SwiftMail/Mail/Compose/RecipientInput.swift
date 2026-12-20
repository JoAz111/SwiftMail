// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// Compact From control shared by full compose and inline reply. Selection is
/// view-owned; the send service remains the authority that validates aliases.
struct FromIdentityPicker: View {
    let identities: [SendAsIdentity]
    let fallbackEmail: String?
    let selection: SendAsIdentity?
    let onSelect: (SendAsIdentity) -> Void

    private var selectedLabel: String {
        selection?.label ?? fallbackEmail ?? "Account default"
    }

    var body: some View {
        HStack(spacing: 12) {
            Text("From")
                .mailTypography(13, .medium)
                .foregroundStyle(AppPalette.textSecondary)
                .frame(width: 46, alignment: .leading)
            if identities.count > 1 {
                Menu {
                    ForEach(identities) { identity in
                        Button {
                            onSelect(identity)
                        } label: {
                            HStack {
                                Text(identity.label)
                                if identity.id.caseInsensitiveCompare(selection?.id ?? "") == .orderedSame {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(selectedLabel)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .mailTypography(13)
                    .foregroundStyle(AppPalette.textPrimary)
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("From")
                .accessibilityValue(selectedLabel)
            } else {
                Text(selectedLabel)
                    .mailTypography(13)
                    .foregroundStyle(AppPalette.textPrimary)
                    .accessibilityLabel("From")
                    .accessibilityValue(selectedLabel)
            }
        }
        .frame(minHeight: 32)
    }
}

/// A single recipient field with inline contact autocomplete, shared by the
/// compose modal and the reply card so both read identically. Manages its own
/// focus and suggestion list; only the focused field shows suggestions.
struct RecipientInput: View {
    let placeholder: String
    @Binding var text: String
    let store: MailStore
    var trailing: AnyView? = nil

    @FocusState var focused: Bool
    @State var suggestions: [Contact] = []
    @State private var selectedSuggestionIndex = 0

    init(placeholder: String, text: Binding<String>, store: MailStore, trailing: AnyView? = nil) {
        self.placeholder = placeholder
        self._text = text
        self.store = store
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .mailTypography(13)
                    .foregroundStyle(AppPalette.textPrimary)
                    .frame(minHeight: 32)
                    .focused($focused)
                    .accessibilityLabel(placeholder)
                    .accessibilityIdentifier("compose.\(placeholder.lowercased())")
                    .task(id: "\(text)|\(focused)") {
                        guard focused else {
                            suggestions = []
                            return
                        }
                        let request = RecipientAutocompleteRequest(text: text)
                        suggestions = RecipientSuggestionFilter.retained(suggestions, matching: request.token)
                        if !suggestions.indices.contains(selectedSuggestionIndex) { selectedSuggestionIndex = 0 }
                        try? await Task.sleep(for: .milliseconds(150)) // debounce typing
                        guard !Task.isCancelled, request.isCurrent(text: text, isFocused: focused) else { return }
                        let matches = await store.contactSuggestions(for: request.token)
                        guard !Task.isCancelled, request.isCurrent(text: text, isFocused: focused) else { return }
                        suggestions = Array(matches.prefix(6))
                        selectedSuggestionIndex = 0
                    }
                    .onSubmit {
                        guard let contact = suggestions[safe: selectedSuggestionIndex] ?? suggestions.first else { return }
                        text = RecipientParsing.completing(text, with: contact.email)
                        suggestions = []
                        selectedSuggestionIndex = 0
                    }
                trailing
            }

        }
        .overlay(alignment: .topLeading) {
            if focused && !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, contact in
                        Button {
                            text = RecipientParsing.completing(text, with: contact.email)
                            suggestions = []
                            selectedSuggestionIndex = 0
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
                .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
                .offset(y: 32)
                .zIndex(1)
            }
        }
        .zIndex(focused ? 1 : 0)
    }
}
