// SPDX-License-Identifier: MIT

import Foundation
import Testing

@Suite("About window presentation")
struct AboutPresentationTests {
    @Test("The standard app-info command opens one branded native About window")
    func appOwnsACompactAboutScene() throws {
        let app = try productionSource("App/SwiftMailApp.swift")
        let about = try productionSource("Settings/SwiftMailAboutView.swift")

        #expect(app.contains("Window(\"About SwiftMail\", id: SwiftMailAboutView.windowID)"))
        #expect(app.contains(".windowResizability(.contentSize)"))
        #expect(app.contains(".defaultSize(width: 360, height: 300)"))
        #expect(app.contains(".windowStyle(.hiddenTitleBar)"))
        #expect(app.contains("SwiftMailAboutCommands("))
        #expect(about.contains("CommandGroup(replacing: .appInfo)"))
        #expect(about.contains("openWindow(id: SwiftMailAboutView.windowID)"))
    }

    @Test("About is a quiet identity surface backed by shipped bundle metadata")
    func aboutUsesRealBundleMetadataWithoutPromotionalChrome() throws {
        let source = try productionSource("Settings/SwiftMailAboutView.swift")

        #expect(source.contains("NSApplication.shared.applicationIconImage"))
        #expect(!source.contains(#"forResource: "swiftmail-app-icon""#))
        #expect(source.contains("CFBundleShortVersionString"))
        #expect(source.contains("CFBundleVersion"))
        #expect(source.contains("AppPalette.bgPrimary"))
        #expect(source.contains(".frame(width: 360, height: 300, alignment: .top)"))
        #expect(source.contains("© 2026 SwiftMail contributors · MIT License"))
        #expect(!source.contains("RadialGradient"))
        #expect(!source.contains("aboutLink"))
        #expect(!source.contains("Button(\"Check for Updates\""))
        #expect(source.contains(".accessibilityLabel(\"SwiftMail app icon\")"))
    }

    private func productionSource(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sourceRoot = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SwiftMail")
        return try String(
            contentsOf: sourceRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
