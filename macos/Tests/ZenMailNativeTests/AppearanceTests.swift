// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Appearance Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import SwiftUI
import Testing
@testable import ZenMailNative

@Test func systemAppearanceFollowsSystemColorSchemeForEmailRendering() {
    #expect(Appearance.system.rendersEmailDark(systemColorScheme: .dark))
    #expect(!Appearance.system.rendersEmailDark(systemColorScheme: .light))
}

@Test func explicitLightAppearanceKeepsEmailRenderingLight() {
    #expect(!Appearance.light.rendersEmailDark(systemColorScheme: .dark))
    #expect(!Appearance.light.rendersEmailDark(systemColorScheme: .light))
}

@Test func explicitDarkAppearanceKeepsEmailRenderingDark() {
    #expect(Appearance.dark.rendersEmailDark(systemColorScheme: .light))
    #expect(Appearance.dark.rendersEmailDark(systemColorScheme: .dark))
}

@Test func messageBackgroundPreferenceCanKeepEmailRenderingLight() {
    for appearance in Appearance.allCases {
        #expect(!appearance.rendersEmailDark(
            systemColorScheme: .dark,
            useDarkMessageBackgrounds: false
        ))
    }
}
