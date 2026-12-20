// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Palette Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import Testing
@testable import ZenMailNative

/// Resolve a dynamic NSColor under a specific appearance.
private func resolved(_ color: NSColor, appearance: NSAppearance.Name) -> NSColor {
    var result = color
    NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
        result = color.usingColorSpace(.sRGB) ?? color
    }
    return result
}

private func brightness(_ color: NSColor) -> CGFloat {
    let c = color.usingColorSpace(.sRGB) ?? color
    return (c.redComponent + c.greenComponent + c.blueComponent) / 3
}

private func relativeLuminance(_ color: NSColor) -> CGFloat {
    let color = color.usingColorSpace(.sRGB) ?? color
    func linear(_ component: CGFloat) -> CGFloat {
        component <= 0.04045
            ? component / 12.92
            : pow((component + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(color.redComponent)
        + 0.7152 * linear(color.greenComponent)
        + 0.0722 * linear(color.blueComponent)
}

private func contrastRatio(_ first: NSColor, _ second: NSColor) -> CGFloat {
    let firstLuminance = relativeLuminance(first)
    let secondLuminance = relativeLuminance(second)
    let lighter = max(firstLuminance, secondLuminance)
    let darker = min(firstLuminance, secondLuminance)
    return (lighter + 0.05) / (darker + 0.05)
}

@Test func emailDarkCanvasMatchesReadingPaneBackground() {
    // The email frame paints its own opaque canvas inside the reading pane.
    // If its dark color drifts from ZenPalette.bgPrimary, every open email
    // renders as a slightly-off dark box with a visible seam.
    let paneBackground = resolved(ZenPalette.bgPrimaryNS, appearance: .darkAqua)
    let hex = String(
        format: "#%02x%02x%02x",
        Int((paneBackground.redComponent * 255).rounded()),
        Int((paneBackground.greenComponent * 255).rounded()),
        Int((paneBackground.blueComponent * 255).rounded())
    )

    #expect(hex == MailFrameFormatter.darkCanvasCSSColor)
}

@Test func menuSurfaceFollowsTheSystemAppearance() {
    // The account dropdown's surface was hardcoded #1A1A1C, so the menu stayed
    // dark in light mode. It must resolve light under aqua, dark under darkAqua.
    let light = resolved(ZenPalette.menuSurfaceNS, appearance: .aqua)
    let dark = resolved(ZenPalette.menuSurfaceNS, appearance: .darkAqua)

    #expect(brightness(light) > 0.7, "light-mode menu surface must be light")
    #expect(brightness(dark) < 0.3, "dark-mode menu surface must stay dark")
}

@Test func unreadIndicatorIsCharcoalInLightModeAndWhiteInDarkMode() {
    let light = resolved(ZenPalette.unreadIndicatorNS, appearance: .aqua)
    let dark = resolved(ZenPalette.unreadIndicatorNS, appearance: .darkAqua)

    #expect(brightness(light) < 0.5)
    #expect(dark.redComponent == 1)
    #expect(dark.greenComponent == 1)
    #expect(dark.blueComponent == 1)
}

@Test func starredUsesTheExactProductYellow() {
    let color = ZenPalette.starredNS.usingColorSpace(.sRGB) ?? ZenPalette.starredNS

    #expect(Int((color.redComponent * 255).rounded()) == 0xFE)
    #expect(Int((color.greenComponent * 255).rounded()) == 0xCA)
    #expect(Int((color.blueComponent * 255).rounded()) == 0x32)
    #expect(color.alphaComponent == 1)
}

@Test func mutedTextMeetsNormalTextContrastInBothAppearances() {
    // ZenMail uses the muted token for labels as small as 8.5-13 points, so
    // it must meet the 4.5:1 normal-text threshold rather than relying on the
    // more permissive large-text threshold.
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let text = resolved(ZenPalette.textMutedNS, appearance: appearance)
        let background = resolved(ZenPalette.bgPrimaryNS, appearance: appearance)
        #expect(
            contrastRatio(text, background) >= 4.5,
            "muted text must remain readable against the primary surface in \(appearance.rawValue)"
        )
    }
}

@Test func statusTextMeetsNormalTextContrastOnPrimaryAndSidebarSurfaces() {
    // Error and warning labels are frequently 11-12 points. Their meaning is
    // also expressed by text and symbols, but the colored text itself must
    // remain readable rather than becoming a low-contrast decoration.
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let surfaces = [
            resolved(ZenPalette.bgPrimaryNS, appearance: appearance),
            resolved(ZenPalette.bgSurfaceNS, appearance: appearance),
        ]
        let statuses = [
            resolved(ZenPalette.statusErrorNS, appearance: appearance),
            resolved(ZenPalette.statusWarningNS, appearance: appearance),
        ]
        for surface in surfaces {
            for status in statuses {
                #expect(contrastRatio(status, surface) >= 4.5)
            }
        }
    }
}
