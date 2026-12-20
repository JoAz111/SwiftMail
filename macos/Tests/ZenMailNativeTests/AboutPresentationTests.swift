// SPDX-License-Identifier: MIT
//
// This file contains executable tests for About Presentation Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@Suite("About window presentation")
struct AboutPresentationTests {
    @Test("The standard app-info command opens one branded native About window")
    func appOwnsACompactAboutScene() throws {
        let app = try productionSource("App/ZenMailNativeApp.swift")
        let about = try productionSource("Views/ZenMailAboutView.swift")

        #expect(app.contains("Window(\"About ZenMail\", id: ZenMailAboutView.windowID)"))
        #expect(app.contains(".windowResizability(.contentSize)"))
        #expect(app.contains(".defaultSize(width: 360, height: 300)"))
        #expect(app.contains(".windowStyle(.hiddenTitleBar)"))
        #expect(app.contains("ZenMailAboutCommands("))
        #expect(about.contains("CommandGroup(replacing: .appInfo)"))
        #expect(about.contains("openWindow(id: ZenMailAboutView.windowID)"))
    }

    @Test("About is a quiet identity surface backed by shipped bundle metadata")
    func aboutUsesRealBundleMetadataWithoutPromotionalChrome() throws {
        let source = try productionSource("Views/ZenMailAboutView.swift")

        #expect(source.contains("NSApplication.shared.applicationIconImage"))
        #expect(!source.contains(#"forResource: "zenmail-app-icon""#))
        #expect(source.contains("CFBundleShortVersionString"))
        #expect(source.contains("CFBundleVersion"))
        #expect(source.contains("ZenPalette.bgPrimary"))
        #expect(source.contains(".frame(width: 360, height: 300, alignment: .top)"))
        #expect(source.contains("© 2026 SwiftMail contributors · MIT License"))
        #expect(!source.contains("RadialGradient"))
        #expect(!source.contains("aboutLink"))
        #expect(!source.contains("Button(\"Check for Updates\""))
        #expect(source.contains(".accessibilityLabel(\"ZenMail app icon\")"))
    }

    private func productionSource(_ relativePath: String) throws -> String {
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
