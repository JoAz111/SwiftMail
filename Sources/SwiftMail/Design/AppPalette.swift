// SPDX-License-Identifier: MIT

// Defines SwiftMail's neutral, appearance-aware SwiftUI and AppKit colors. It resolves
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

private func mailDynamicNS(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
}

private func mailDynamic(light: NSColor, dark: NSColor) -> Color {
    Color(nsColor: mailDynamicNS(light: light, dark: dark))
}

// MARK: - Palette

enum AppPalette {
    /// Exposed as NSColor so appearance resolution is testable — the email
    /// dark canvas (MailFrameFormatter.darkCanvasCSSColor) must match
    /// the dark value or open emails render as a visibly off-color box.
    static let bgPrimaryNS = mailDynamicNS(light: NSColor(hexRGB: 0xFFFFFF), dark: NSColor(hexRGB: 0x1C1C1E))
    static let bgPrimary   = Color(nsColor: bgPrimaryNS)
    static let bgSecondary = mailDynamic(light: NSColor(hexRGB: 0xF5F5F7), dark: NSColor(hexRGB: 0x2C2C2E))
    static let bgSurfaceNS = mailDynamicNS(light: NSColor(hexRGB: 0xF0F0F2), dark: NSColor(hexRGB: 0x2C2C2E))
    static let bgSurface   = Color(nsColor: bgSurfaceNS)
    static let bgHover     = mailDynamic(light: NSColor(white: 0, alpha: 0.03), dark: NSColor(white: 1, alpha: 0.10))
    static let bgActive    = mailDynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.14))
    static let navActive   = mailDynamic(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.12))
    static let bulkSelectionFill = mailDynamic(
        light: NSColor(hexRGB: 0xE7F1FF),
        dark: NSColor(hexRGB: 0x36334A)
    )

    // Dark-mode text is deliberately whiter and neutral (no blue tint) than the
    // web app's #b0b2c8/#8a8ca6 — a native-app design decision, not a port bug.
    static let textPrimary   = mailDynamic(light: NSColor(hexRGB: 0x292929), dark: NSColor(hexRGB: 0xF4F4F5))
    static let textSecondary = mailDynamic(light: NSColor(hexRGB: 0x5D5D5D), dark: NSColor(hexRGB: 0xD0D0D3))
    /// Muted text is used down to caption sizes, so both appearances meet the
    /// WCAG 2.2 AA 4.5:1 normal-text contrast threshold on bgPrimary.
    static let textMutedNS   = mailDynamicNS(light: NSColor(hexRGB: 0x65656A), dark: NSColor(hexRGB: 0x9A9AA0))
    static let textMuted     = Color(nsColor: textMutedNS)
    /// The requested tertiary #9E9E9E is reserved for disabled or decorative
    /// content because it does not meet normal-text contrast on white.
    static let textDisabled  = mailDynamic(light: NSColor(hexRGB: 0x9E9E9E), dark: NSColor(hexRGB: 0x77777C))
    static let statusErrorNS = mailDynamicNS(light: NSColor(hexRGB: 0x9B1C1C), dark: NSColor(hexRGB: 0xFF8A80))
    static let statusError   = Color(nsColor: statusErrorNS)
    static let statusWarningNS = mailDynamicNS(light: NSColor(hexRGB: 0x7A4500), dark: NSColor(hexRGB: 0xFFCC80))
    static let statusWarning = Color(nsColor: statusWarningNS)
    static let statusDraft = mailDynamic(
        light: NSColor(hexRGB: 0x2F8F4E),
        dark: NSColor(hexRGB: 0x68D391)
    )
    static let unreadIndicatorNS = mailDynamicNS(
        light: NSColor(hexRGB: 0x505058),
        dark: NSColor(hexRGB: 0xFFFFFF)
    )
    static let unreadIndicator = Color(nsColor: unreadIndicatorNS)
    static let rowMetadataNS = mailDynamicNS(light: NSColor(hexRGB: 0x65656A), dark: NSColor(hexRGB: 0xAEAEB2))

    // The date carries small white numerals. Time labels sit on the canvas.
    static let calendarDate = Color(hex: 0xD7353B)
    static let calendarTimeNS = mailDynamicNS(light: NSColor(hexRGB: 0xC52D32), dark: NSColor(hexRGB: 0xFF615D))
    static let calendarTime = Color(nsColor: calendarTimeNS)

    static let starredNS = NSColor(hexRGB: 0xFECA32)
    static let starred = Color(nsColor: starredNS)
    static let border        = mailDynamic(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.12))
    static let borderSolidNS = mailDynamicNS(light: NSColor(hexRGB: 0xE0E0E2), dark: NSColor(hexRGB: 0x3E3E42))
    static let borderSolid   = Color(nsColor: borderSolidNS)
    /// Floating menu/popover surface (account dropdown): elevated white in
    /// light mode, near-black in dark. Exposed as NSColor so appearance
    /// resolution is testable.
    static let menuSurfaceNS = mailDynamicNS(light: NSColor(hexRGB: 0xFFFFFF), dark: NSColor(hexRGB: 0x1A1A1C))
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
