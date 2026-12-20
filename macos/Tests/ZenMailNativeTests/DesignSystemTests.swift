// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Design System Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import SwiftUI
import Testing
@testable import ZenMailNative

@Suite("ZenMail design system")
struct DesignSystemTests {
    @Test("UI typography resolves to the four-step SF Pro scale")
    func typographyUsesCanonicalScaleWeightAndTracking() {
        #expect(ZenType.resolvedSize(for: 9) == 12)
        #expect(ZenType.resolvedSize(for: 12) == 12)
        #expect(ZenType.resolvedSize(for: 12.5) == 13)
        #expect(ZenType.resolvedSize(for: 13) == 13)
        #expect(ZenType.resolvedSize(for: 15) == 14)
        #expect(ZenType.resolvedSize(for: 24) == 24)
        #expect(ZenType.resolvedSize(for: 42) == 24)

        #expect(ZenType.resolvedWeight(for: .light) == .regular)
        #expect(ZenType.resolvedWeight(for: .regular) == .regular)
        #expect(ZenType.resolvedWeight(for: .medium) == .medium)
        #expect(ZenType.resolvedWeight(for: .semibold) == .medium)
        #expect(ZenType.resolvedWeight(for: .bold) == .medium)
        #expect(ZenType.letterSpacing == -0.15)
    }

    @Test("Light appearance uses the approved neutral hierarchy without sacrificing muted contrast")
    func paletteUsesApprovedHierarchy() {
        #expect(hex(ZenPalette.textPrimary, appearance: .aqua) == "292929")
        #expect(hex(ZenPalette.textSecondary, appearance: .aqua) == "5D5D5D")
        #expect(hex(ZenPalette.textDisabled, appearance: .aqua) == "9E9E9E")
        #expect(hex(ZenPalette.textMuted, appearance: .aqua) == "65656A")
    }

    @Test("Navigation and settings groups share one restrained geometry vocabulary")
    func geometryUsesEightAndSixteenPointRadii() {
        #expect(ZenMetrics.navigationIconSize == 14)
        #expect(ZenMetrics.cardIconSize == 20)
        #expect(ZenMetrics.navigationRadius == 8)
        #expect(ZenMetrics.cardRadius == 16)
    }

    @Test("Shared app chrome consumes the design tokens instead of one-off geometry")
    func primaryChromeUsesSharedTokens() throws {
        let sidebar = try source("Views/SidebarView.swift")
        let settings = try source("Views/SettingsView.swift")
        let onboarding = try source("Views/OnboardingVisuals.swift")
        let about = try source("Views/ZenMailAboutView.swift")
        let compose = try source("Views/ComposeChrome.swift")

        #expect(sidebar.contains("ZenMetrics.navigationIconSize"))
        #expect(sidebar.contains("ZenMetrics.navigationRadius"))
        #expect(settings.contains("ZenMetrics.cardRadius"))
        #expect(settings.contains("private struct SettingsGroup<Content: View>"))
        #expect(settings.contains("private struct SettingsGroupDivider: View"))
        #expect(settings.contains(".settingsGroupSurface()"))
        #expect(settings.contains("in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)"))
        #expect(onboarding.contains("in: Capsule()"))
        #expect(about.contains(".background(ZenPalette.bgPrimary)"))
        // The primary Send action must invert with the appearance instead of
        // disappearing into the dark composer canvas.
        #expect(compose.contains(".foregroundStyle(ZenPalette.bgPrimary)"))
        #expect(compose.contains(".background(ZenPalette.textPrimary, in: Capsule())"))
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
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceRoot = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative")
        return try String(
            contentsOf: sourceRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
