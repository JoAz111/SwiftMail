// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

/// Quiet toolbar button: icon + small shortcut-key hint.
struct ToolbarIcon: View {
    let systemImage: String
    let key: String
    let help: String
    let disabled: Bool
    let action: () -> Void

    init(
        _ systemImage: String,
        key: String,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.key = key
        self.help = help
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            icon
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(MailButtonStyle(.icon))
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .help(key.isEmpty ? help : "\(help) (\(key))")
        .accessibilityLabel(help)
        .accessibilityIdentifier("reading-action.\(systemImage)")
    }

    var icon: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(AppPalette.textSecondary)
    }
}

/// Star-specific toolbar control so its optimistic state can carry the shared
/// filled color and motion without complicating every quiet toolbar icon.
struct StarToolbarIcon: View {
    let isStarred: Bool
    let action: () -> Void

    var help: String {
        isStarred ? "Unstar" : "Star"
    }

    var body: some View {
        Button(action: action) {
            starSymbol
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(MailButtonStyle(.icon))
        .help("\(help) (S)")
        .accessibilityLabel(help)
        .accessibilityIdentifier("reading-action.\(isStarred ? "star.fill" : "star")")
    }

    private var starSymbol: some View {
        StarSymbol(
            isStarred: isStarred,
            size: 13,
            inactiveColor: AppPalette.textSecondary
        )
    }
}

/// The summary action occupies one stable toolbar slot: Apple Intelligence at
/// rest, then the working orb for the full lifetime of the streamed result.
struct ToolbarSummaryControl: View {
    let isSummarizing: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: "apple.intelligence")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(AppPalette.textSecondary)
                    .opacity(isSummarizing ? 0 : 1)

                WorkingOrbView(isAnimating: isSummarizing)
                    .opacity(isSummarizing ? 1 : 0)
            }
            .frame(width: 20, height: 20)
            .padding(.horizontal, 7)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(MailButtonStyle(.icon))
        .disabled(isSummarizing)
        .opacity(1)
        .help(isSummarizing ? "Summarizing with Apple Intelligence…" : "Summarize with Apple Intelligence")
        .accessibilityLabel("Summarize with Apple Intelligence")
        .accessibilityValue(isSummarizing ? "In progress" : "Ready")
        .accessibilityIdentifier("reading-action.apple-intelligence")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isSummarizing)
    }
}
