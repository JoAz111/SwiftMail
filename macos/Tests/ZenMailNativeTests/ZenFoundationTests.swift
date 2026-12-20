// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Zen Foundation Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
import SwiftUI
@testable import ZenMailNative

@Test func metricsMatchSpecTokens() {
    #expect(ZenMetrics.sidebarWidth == 220)
    #expect(ZenMetrics.radiusSm == 8)
    #expect(ZenMetrics.radiusMd == 16)
    #expect(ZenMetrics.radiusLg == 16)
    #expect(ZenMetrics.rowMinHeight == 45)
}

@Test func titlebarChromeOnlyReservesTrafficLightsWhenTheyExist() {
    // Hiding the sidebar in a normal window still leaves the traffic lights in
    // this row. True full screen removes them, so the toggle and tabs should
    // reclaim that space without colliding with one another.
    #expect(ZenTitlebarLayout.sidebarToggleLeading(sidebarVisible: false, isFullScreen: false) == 80)
    #expect(ZenTitlebarLayout.contentLeading(
        sidebarVisible: false,
        isFullScreen: false,
        ordinaryInset: 16
    ) == 118)

    #expect(ZenTitlebarLayout.sidebarToggleLeading(sidebarVisible: false, isFullScreen: true) == 16)
    #expect(ZenTitlebarLayout.contentLeading(
        sidebarVisible: false,
        isFullScreen: true,
        ordinaryInset: 16
    ) == 56)

    // A visible sidebar owns the toggle's placement even in full screen, while
    // the content keeps its normal inset on the other side of the divider.
    #expect(ZenTitlebarLayout.sidebarToggleLeading(sidebarVisible: true, isFullScreen: true) == 80)
    #expect(ZenTitlebarLayout.contentLeading(
        sidebarVisible: true,
        isFullScreen: true,
        ordinaryInset: 24
    ) == 24)
}
