// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import Testing
@testable import SwiftMail

@Suite("SwiftMail design system")
struct DesignSystemTests {
    @Test("UI typography resolves to the four-step SF Pro scale")
    func typographyUsesCanonicalScaleWeightAndTracking() {
        #expect(AppTypography.resolvedSize(for: 9) == 12)
        #expect(AppTypography.resolvedSize(for: 12) == 12)
        #expect(AppTypography.resolvedSize(for: 12.5) == 13)
        #expect(AppTypography.resolvedSize(for: 13) == 13)
        #expect(AppTypography.resolvedSize(for: 15) == 14)
        #expect(AppTypography.resolvedSize(for: 24) == 24)
        #expect(AppTypography.resolvedSize(for: 42) == 24)

        #expect(AppTypography.resolvedWeight(for: .light) == .regular)
        #expect(AppTypography.resolvedWeight(for: .regular) == .regular)
        #expect(AppTypography.resolvedWeight(for: .medium) == .medium)
        #expect(AppTypography.resolvedWeight(for: .semibold) == .medium)
        #expect(AppTypography.resolvedWeight(for: .bold) == .medium)
        #expect(AppTypography.letterSpacing == -0.15)
    }

    @Test("Light appearance uses the approved neutral hierarchy without sacrificing muted contrast")
    func paletteUsesApprovedHierarchy() {
        #expect(hex(AppPalette.textPrimary, appearance: .aqua) == "292929")
        #expect(hex(AppPalette.textSecondary, appearance: .aqua) == "5D5D5D")
        #expect(hex(AppPalette.textDisabled, appearance: .aqua) == "9E9E9E")
        #expect(hex(AppPalette.textMuted, appearance: .aqua) == "65656A")
    }

    @Test("Navigation and settings groups share one restrained geometry vocabulary")
    func geometryUsesEightAndSixteenPointRadii() {
        #expect(LayoutMetrics.navigationIconSize == 14)
        #expect(LayoutMetrics.cardIconSize == 20)
        #expect(LayoutMetrics.navigationRadius == 8)
        #expect(LayoutMetrics.cardRadius == 16)
    }

    @Test("Shared app chrome consumes the design tokens instead of one-off geometry")
    func primaryChromeUsesSharedTokens() throws {
        let sidebar = try source("App/Sidebar/SidebarView.swift")
        let settings = try source("Settings/SettingsView.swift")
        let onboarding = try source("Onboarding/Motion/OnboardingVisuals.swift")
        let about = try source("Settings/SwiftMailAboutView.swift")
        let compose = try source("Mail/Compose/ComposeChrome.swift")

        #expect(sidebar.contains("LayoutMetrics.navigationIconSize"))
        #expect(sidebar.contains("LayoutMetrics.navigationRadius"))
        #expect(settings.contains("LayoutMetrics.cardRadius"))
        #expect(settings.contains("private struct SettingsGroup<Content: View>"))
        #expect(settings.contains("private struct SettingsGroupDivider: View"))
        #expect(settings.contains(".settingsGroupSurface()"))
        #expect(settings.contains("in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)"))
        #expect(onboarding.contains("in: Capsule()"))
        #expect(about.contains(".background(AppPalette.bgPrimary)"))
        // The primary Send action must invert with the appearance instead of
        // disappearing into the dark composer canvas.
        #expect(compose.contains(".foregroundStyle(AppPalette.bgPrimary)"))
        #expect(compose.contains(".background(AppPalette.textPrimary, in: Capsule())"))
    }

    private func hex(_ color: Color, appearance: NSAppearance.Name) -> String {
        var resolved = NSColor.clear
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        }
        return String(
            format: "%02X%02X%02X",
            Int((resolved.redComponent * 255).rounded()),
            Int((resolved.greenComponent * 255).rounded()),
            Int((resolved.blueComponent * 255).rounded())
        )
    }

    private func source(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sourceRoot = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SwiftMail")
        return try String(
            contentsOf: sourceRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
