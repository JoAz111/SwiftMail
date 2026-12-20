// SPDX-License-Identifier: MIT

// Defines the system-font entry points used throughout SwiftMail's SwiftUI hierarchy.
// It does not apply text styles to views; callers choose semantic size and weight.

import SwiftUI

/// SwiftMail's intentionally narrow SF Pro scale. Illustration glyphs and
/// monospaced keyboard/data treatments may opt out, but application chrome
/// resolves to four sizes and two weights so hierarchy stays predictable.
enum AppTypography {
    static let letterSpacing: CGFloat = -0.15

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Font.system(
            size: resolvedSize(for: size),
            weight: resolvedWeight(for: weight)
        )
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        Font.system(size: size, weight: weight, design: .monospaced)
    }

    static func resolvedSize(for requestedSize: CGFloat) -> CGFloat {
        switch requestedSize {
        case ..<12.5: 12
        case ..<13.5: 13
        case ..<19: 14
        default: 24
        }
    }

    static func resolvedWeight(for requestedWeight: Font.Weight) -> Font.Weight {
        if requestedWeight == .ultraLight
            || requestedWeight == .thin
            || requestedWeight == .light
            || requestedWeight == .regular
        {
            return .regular
        }
        return .medium
    }
}

extension View {
    /// Applies the shared SF Pro scale and the optical tracking used by all
    /// SwiftMail-owned text. Email HTML retains the sender's own typography.
    func mailTypography(
        _ size: CGFloat,
        _ weight: Font.Weight = .regular
    ) -> some View {
        font(AppTypography.sans(size, weight))
            .tracking(AppTypography.letterSpacing)
    }
}
