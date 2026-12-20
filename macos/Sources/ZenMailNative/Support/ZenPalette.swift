// SPDX-License-Identifier: MIT

// Defines ZenMail's neutral, appearance-aware SwiftUI and AppKit colors. It resolves
// values from the active macOS appearance but does not change application appearance;
// `AppUI` and `ContentView` own that state and side effect.

import SwiftUI
import AppKit

// MARK: - NSColor hex helper

private extension NSColor {
    convenience init(hexRGB: UInt, alpha: Double = 1) {
        self.init(
            srgbRed: Double((hexRGB >> 16) & 0xFF) / 255,
            green:   Double((hexRGB >> 8)  & 0xFF) / 255,
            blue:    Double( hexRGB        & 0xFF) / 255,
            alpha:   alpha
        )
    }
}

// MARK: - Dynamic color helper

private func zenDynamicNS(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
}

private func zenDynamic(light: NSColor, dark: NSColor) -> Color {
    Color(nsColor: zenDynamicNS(light: light, dark: dark))
}

// MARK: - Palette

enum ZenPalette {
    /// Exposed as NSColor so appearance resolution is testable — the email
    /// dark canvas (MailFrameFormatter.darkCanvasCSSColor) must match
    /// the dark value or open emails render as a visibly off-color box.
    static let bgPrimaryNS = zenDynamicNS(light: NSColor(hexRGB: 0xFFFFFF), dark: NSColor(hexRGB: 0x1C1C1E))
    static let bgPrimary   = Color(nsColor: bgPrimaryNS)
    static let bgSecondary = zenDynamic(light: NSColor(hexRGB: 0xF5F5F7), dark: NSColor(hexRGB: 0x2C2C2E))
    static let bgSurfaceNS = zenDynamicNS(light: NSColor(hexRGB: 0xF0F0F2), dark: NSColor(hexRGB: 0x2C2C2E))
    static let bgSurface   = Color(nsColor: bgSurfaceNS)
    static let bgHover     = zenDynamic(light: NSColor(white: 0, alpha: 0.03), dark: NSColor(white: 1, alpha: 0.10))
    static let bgActive    = zenDynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.14))
    static let navActive   = zenDynamic(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.12))
    static let bulkSelectionFill = zenDynamic(
        light: NSColor(hexRGB: 0xE7F1FF),
        dark: NSColor(hexRGB: 0x36334A)
    )

    // Dark-mode text is deliberately whiter and neutral (no blue tint) than the
    // web app's #b0b2c8/#8a8ca6 — a native-app design decision, not a port bug.
    static let textPrimary   = zenDynamic(light: NSColor(hexRGB: 0x292929), dark: NSColor(hexRGB: 0xF4F4F5))
    static let textSecondary = zenDynamic(light: NSColor(hexRGB: 0x5D5D5D), dark: NSColor(hexRGB: 0xD0D0D3))
    /// Muted text is used down to caption sizes, so both appearances meet the
    /// WCAG 2.2 AA 4.5:1 normal-text contrast threshold on bgPrimary.
    static let textMutedNS   = zenDynamicNS(light: NSColor(hexRGB: 0x65656A), dark: NSColor(hexRGB: 0x9A9AA0))
    static let textMuted     = Color(nsColor: textMutedNS)
    /// The requested tertiary #9E9E9E is reserved for disabled or decorative
    /// content because it does not meet normal-text contrast on white.
    static let textDisabled  = zenDynamic(light: NSColor(hexRGB: 0x9E9E9E), dark: NSColor(hexRGB: 0x77777C))
    static let statusErrorNS = zenDynamicNS(light: NSColor(hexRGB: 0x9B1C1C), dark: NSColor(hexRGB: 0xFF8A80))
    static let statusError   = Color(nsColor: statusErrorNS)
    static let statusWarningNS = zenDynamicNS(light: NSColor(hexRGB: 0x7A4500), dark: NSColor(hexRGB: 0xFFCC80))
    static let statusWarning = Color(nsColor: statusWarningNS)
    static let statusDraft = zenDynamic(
        light: NSColor(hexRGB: 0x2F8F4E),
        dark: NSColor(hexRGB: 0x68D391)
    )
    static let unreadIndicatorNS = zenDynamicNS(
        light: NSColor(hexRGB: 0x505058),
        dark: NSColor(hexRGB: 0xFFFFFF)
    )
    static let unreadIndicator = Color(nsColor: unreadIndicatorNS)
    static let rowMetadataNS = zenDynamicNS(light: NSColor(hexRGB: 0x65656A), dark: NSColor(hexRGB: 0xAEAEB2))

    // The date carries small white numerals. Time labels sit on the canvas.
    static let calendarDate = Color(hex: 0xD7353B)
    static let calendarTimeNS = zenDynamicNS(light: NSColor(hexRGB: 0xC52D32), dark: NSColor(hexRGB: 0xFF615D))
    static let calendarTime = Color(nsColor: calendarTimeNS)

    static let starredNS = NSColor(hexRGB: 0xFECA32)
    static let starred = Color(nsColor: starredNS)
    static let border        = zenDynamic(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.12))
    static let borderSolidNS = zenDynamicNS(light: NSColor(hexRGB: 0xE0E0E2), dark: NSColor(hexRGB: 0x3E3E42))
    static let borderSolid   = Color(nsColor: borderSolidNS)
    /// Floating menu/popover surface (account dropdown): elevated white in
    /// light mode, near-black in dark. Exposed as NSColor so appearance
    /// resolution is testable.
    static let menuSurfaceNS = zenDynamicNS(light: NSColor(hexRGB: 0xFFFFFF), dark: NSColor(hexRGB: 0x1A1A1C))
    static let menuSurface   = Color(nsColor: menuSurfaceNS)

    // accent is the same in both schemes
    static let accent        = Color(hex: 0x505058)
}

extension Color {
    init(hex: UInt, opacity: Double = 1) {
        self.init(
            .sRGB,
            red:     Double((hex >> 16) & 0xFF) / 255,
            green:   Double((hex >> 8)  & 0xFF) / 255,
            blue:    Double( hex        & 0xFF) / 255,
            opacity: opacity
        )
    }
}
