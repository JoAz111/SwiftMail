// SPDX-License-Identifier: MIT

// Centralizes shared layout dimensions and motion tokens for the native SwiftUI shell.
// Views compose these values but this file does not own layout state or trigger animation.

import CoreGraphics
import SwiftUI

/// Layout constants mirroring `src/lib/styles/theme.css` (spec §6).
enum LayoutMetrics {
    static let sidebarWidth: CGFloat = 220
    static let titlebarHeight: CGFloat = 44
    static let titlebarTopInset: CGFloat = 8
    static let titlebarControlClearance: CGFloat = 118
    static let sidebarToggleLeading: CGFloat = 80
    static let navigationIconSize: CGFloat = 14
    static let cardIconSize: CGFloat = 20
    static let navigationRadius: CGFloat = 8
    static let cardRadius: CGFloat = 16
    static let radiusSm = navigationRadius
    static let radiusMd = cardRadius
    static let radiusLg = cardRadius
    static let rowMinHeight: CGFloat = 38
    static let mailboxToolbarHeight: CGFloat = 58
    static let minimumSubjectWidthWithLabel: CGFloat = 230

    static func senderWidth(for listWidth: CGFloat) -> CGFloat {
        min(146, max(104, (listWidth * 0.21).rounded()))
    }
}

/// Positions the shared titlebar controls around the macOS traffic lights.
/// A normal window needs their clearance even when the sidebar is hidden;
/// true full screen does not, because AppKit removes the traffic lights.
enum TitlebarLayout {
    private static let fullScreenToggleLeading: CGFloat = 16
    private static let sidebarToggleSize: CGFloat = 28
    private static let fullScreenControlGap: CGFloat = 12

    static func sidebarToggleLeading(sidebarVisible: Bool, isFullScreen: Bool) -> CGFloat {
        guard !sidebarVisible, isFullScreen else { return LayoutMetrics.sidebarToggleLeading }
        return fullScreenToggleLeading
    }

    static func contentLeading(
        sidebarVisible: Bool,
        isFullScreen: Bool,
        ordinaryInset: CGFloat
    ) -> CGFloat {
        if sidebarVisible { return ordinaryInset }
        if !isFullScreen { return LayoutMetrics.titlebarControlClearance }
        return fullScreenToggleLeading + sidebarToggleSize + fullScreenControlGap
    }
}

/// Feedback stays local to controls. Mail content and selection never wait for a transition.
enum AppAnimation {
    static let press = Animation.easeOut(duration: 0.065)
    static let release = Animation.easeOut(duration: 0.12)
    static let settle = Animation.timingCurve(0.2, 0.8, 0.3, 1, duration: 0.15)
}
