// SPDX-License-Identifier: MIT

import Testing
import SwiftUI
@testable import SwiftMail

@Test func metricsMatchSpecTokens() {
    #expect(LayoutMetrics.sidebarWidth == 220)
    #expect(LayoutMetrics.radiusSm == 8)
    #expect(LayoutMetrics.radiusMd == 16)
    #expect(LayoutMetrics.radiusLg == 16)
    #expect(LayoutMetrics.rowMinHeight == 45)
}

@Test func titlebarChromeOnlyReservesTrafficLightsWhenTheyExist() {
    // Hiding the sidebar in a normal window still leaves the traffic lights in
    // this row. True full screen removes them, so the toggle and tabs should
    // reclaim that space without colliding with one another.
    #expect(TitlebarLayout.sidebarToggleLeading(sidebarVisible: false, isFullScreen: false) == 80)
    #expect(TitlebarLayout.contentLeading(
        sidebarVisible: false,
        isFullScreen: false,
        ordinaryInset: 16
    ) == 118)

    #expect(TitlebarLayout.sidebarToggleLeading(sidebarVisible: false, isFullScreen: true) == 16)
    #expect(TitlebarLayout.contentLeading(
        sidebarVisible: false,
        isFullScreen: true,
        ordinaryInset: 16
    ) == 56)

    // A visible sidebar owns the toggle's placement even in full screen, while
    // the content keeps its normal inset on the other side of the divider.
    #expect(TitlebarLayout.sidebarToggleLeading(sidebarVisible: true, isFullScreen: true) == 80)
    #expect(TitlebarLayout.contentLeading(
        sidebarVisible: true,
        isFullScreen: true,
        ordinaryInset: 24
    ) == 24)
}
