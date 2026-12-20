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
            .overlay(ZenPalette.border)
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
                    .zenTypography(13, .medium)
                    .foregroundStyle(ZenPalette.textPrimary)
                if let detail {
                    Text(detail)
                        .zenTypography(12)
                        .foregroundStyle(ZenPalette.textMuted)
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
            ZenPalette.bgPrimary,
            in: RoundedRectangle(cornerRadius: ZenMetrics.cardRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ZenMetrics.cardRadius)
                .stroke(ZenPalette.border, lineWidth: 1)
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
                .zenTypography(15, .semibold)
                .foregroundStyle(ZenPalette.textPrimary)
            if let blurb {
                Text(blurb)
                    .zenTypography(12.5)
                    .foregroundStyle(ZenPalette.textMuted)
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
                .zenTypography(12)
                .foregroundStyle(ZenPalette.statusError)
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
                .zenTypography(12, .medium)
                .foregroundStyle(destructive ? Color(nsColor: .systemRed) : ZenPalette.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    ZenPalette.bgPrimary,
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                        .stroke(ZenPalette.border, lineWidth: 1)
                }
        }
        .buttonStyle(ZenButtonStyle(.action))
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
                .zenTypography(13, .medium)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background(
                    Color(hex: 0x2A2A2E),
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                )
        }
        .buttonStyle(ZenButtonStyle(.action))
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
            .font(mono ? ZenType.mono(12.5) : ZenType.sans(13))
            .tracking(mono ? 0 : ZenType.letterSpacing)
            .foregroundStyle(ZenPalette.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(ZenPalette.bgPrimary, in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius))
            .overlay(RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius).stroke(ZenPalette.border, lineWidth: 1))
            .onSubmit(onSubmit)
    }
}

// MARK: - General
