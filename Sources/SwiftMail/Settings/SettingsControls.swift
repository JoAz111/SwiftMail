// SPDX-License-Identifier: MIT

import SwiftUI

/// One semantic block in a pane: heading, optional explanation, then content.
struct SettingsSectionBlock<Content: View>: View {
    let title: String
    var blurb: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, blurb: blurb)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One outlined container holding related setting rows.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }
}

struct SettingsGroupDivider: View {
    var body: some View {
        Divider()
            .overlay(AppPalette.border)
            .padding(.horizontal, 16)
    }
}

/// One settings row: title + optional description on the left, one distinct
/// control or action on the right.
struct SettingsCard<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .mailTypography(13, .medium)
                    .foregroundStyle(AppPalette.textPrimary)
                if let detail {
                    Text(detail)
                        .mailTypography(12)
                        .foregroundStyle(AppPalette.textMuted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 24)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 58)
    }
}

/// A card whose content stacks vertically (editors, lists, forms).
struct SettingsStackCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsGroupSurface()
    }
}

extension View {
    func settingsGroupSurface() -> some View {
        background(
            AppPalette.bgPrimary,
            in: RoundedRectangle(cornerRadius: LayoutMetrics.cardRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LayoutMetrics.cardRadius)
                .stroke(AppPalette.border, lineWidth: 1)
        }
    }
}

/// Section header inside a pane ("Permissions"-style), with optional blurb.
struct SectionHeader: View {
    let title: String
    var blurb: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .mailTypography(15, .semibold)
                .foregroundStyle(AppPalette.textPrimary)
            if let blurb {
                Text(blurb)
                    .mailTypography(12.5)
                    .foregroundStyle(AppPalette.textMuted)
                    .lineSpacing(2)
            }
        }
    }
}

struct SettingSwitch: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

/// Inline error line shown under a pane's controls when a backend call fails.
struct InlineError: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .mailTypography(12)
                .foregroundStyle(AppPalette.statusError)
                .accessibilityAnnouncement(message)
        }
    }
}

struct SecondaryButton: View {
    let title: String
    var destructive = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .mailTypography(12, .medium)
                .foregroundStyle(destructive ? Color(nsColor: .systemRed) : AppPalette.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    AppPalette.bgPrimary,
                    in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                        .stroke(AppPalette.border, lineWidth: 1)
                }
        }
        .buttonStyle(MailButtonStyle(.action))
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

struct PrimaryButton: View {
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .mailTypography(13, .medium)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background(
                    Color(hex: 0x2A2A2E),
                    in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                )
        }
        .buttonStyle(MailButtonStyle(.action))
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

/// Small rounded text input matching the card row aesthetic.
struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String
    var mono = false
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(mono ? AppTypography.mono(12.5) : AppTypography.sans(13))
            .tracking(mono ? 0 : AppTypography.letterSpacing)
            .foregroundStyle(AppPalette.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(AppPalette.bgPrimary, in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius))
            .overlay(RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius).stroke(AppPalette.border, lineWidth: 1))
            .onSubmit(onSubmit)
    }
}

// MARK: - General
