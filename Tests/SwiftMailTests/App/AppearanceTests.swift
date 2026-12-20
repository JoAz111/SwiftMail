// SPDX-License-Identifier: MIT

import SwiftUI
import Testing
@testable import SwiftMail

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
