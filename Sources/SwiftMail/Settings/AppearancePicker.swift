// SPDX-License-Identifier: MIT

import SwiftUI

struct AppearancePicker: View {
    @Bindable var ui: AppUI

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            SettingsSectionBlock(
                title: "Theme",
                blurb: "Choose how SwiftMail appears on this Mac."
            ) {
                SettingsStackCard {
                    HStack(spacing: 20) {
                        ForEach(Appearance.allCases) { scheme in
                            let isSelected = ui.appearance == scheme
                            Button { ui.appearance = scheme } label: {
                                AppearanceCard(scheme: scheme, isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(scheme.title) appearance")
                            .accessibilityValue(isSelected ? "Selected" : "Not selected")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
            }

            SettingsSectionBlock(title: "Messages") {
                SettingsGroup {
                    SettingsCard(
                        title: "Use dark backgrounds for messages",
                        detail: "Adapt message colors when SwiftMail is using Dark appearance."
                    ) {
                        Toggle(
                            "Use dark backgrounds for messages",
                            isOn: $ui.useDarkMessageBackgrounds
                        )
                        .labelsHidden()
                    }
                }
            }
        }
    }
}

private struct AppearanceCard: View {
    let scheme: Appearance
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Preview tile
            ZStack(alignment: .topLeading) {
                tileBackground
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 8) {
                    // Header bar mockup
                    Capsule()
                        .fill(headerBarColor)
                        .frame(width: 60, height: 10)
                        .padding(.top, 16)
                        .padding(.leading, 16)

                    // Inner panel with list rows
                    RoundedRectangle(cornerRadius: 8)
                        .fill(innerPanelColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 80)
                        .padding(.horizontal, 12)
                        .overlay(
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(0..<3, id: \.self) { _ in
                                    HStack(spacing: 8) {
                                        Capsule()
                                            .fill(rowPillColor)
                                            .frame(width: 28, height: 7)
                                        Capsule()
                                            .fill(rowLineColor)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 5)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10),
                            alignment: .leading
                        )
                        .padding(.horizontal, 12)
                }
            }
            .frame(height: 150)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        isSelected ? Color(nsColor: .controlAccentColor) : Color.clear,
                        lineWidth: 2.5
                    )
                    .padding(1)
            )

            // Label
            Text(scheme.title)
                .mailTypography(16)
                .foregroundStyle(isSelected ? AppPalette.textPrimary : AppPalette.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Colors per scheme

    @ViewBuilder
    private var tileBackground: some View {
        switch scheme {
        case .system:
            LinearGradient(
                stops: [
                    .init(color: Color(hex: 0x9B9B9B), location: 0.5),
                    .init(color: Color(hex: 0x3A3A3C), location: 0.5)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .light:
            Color(hex: 0xECECEC)
        case .dark:
            Color(hex: 0x3A3A3C)
        }
    }

    private var innerPanelColor: Color {
        switch scheme {
        case .system: Color(hex: 0xC8C8C8).opacity(0.5) // blended mid-point hint
        case .light:  Color(hex: 0xFFFFFF)
        case .dark:   Color(hex: 0x2A2A2E)
        }
    }

    private var headerBarColor: Color {
        switch scheme {
        case .system: Color(hex: 0xAAAAAA)
        case .light:  Color(hex: 0xC0C0C0)
        case .dark:   Color(hex: 0x5A5A5E)
        }
    }

    private var rowPillColor: Color {
        switch scheme {
        case .system: Color(hex: 0xAAAAAA)
        case .light:  Color(hex: 0xAAAAAA)
        case .dark:   Color(hex: 0x5A5A60)
        }
    }

    private var rowLineColor: Color {
        switch scheme {
        case .system: Color(hex: 0xC4C4C4)
        case .light:  Color(hex: 0xD0D0D0)
        case .dark:   Color(hex: 0x48484C)
        }
    }
}
