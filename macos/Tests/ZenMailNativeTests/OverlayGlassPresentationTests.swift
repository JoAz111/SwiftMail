// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Overlay Glass Presentation Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@Suite("Overlay Liquid Glass presentation")
struct OverlayGlassPresentationTests {
    @Test func appLevelOverlaysShareNativeGlassWithAnAccessibilityFallback() throws {
        let surface = try viewSource("OverlayGlassSurface.swift")

        // Floating panels should use the system's adaptive macOS 26 material,
        // while Reduce Transparency must retain an opaque, legible surface.
        #expect(surface.contains(#"@Environment(\.accessibilityReduceTransparency)"#))
        #expect(surface.contains(".glassEffect(.regular.interactive(), in: shape)"))
        #expect(surface.contains("ZenPalette.bgSurface"))

        for file in [
            "Overlays.swift",
            "LabelPickerView.swift",
            "SnoozePickerView.swift",
            "AccountDropdown.swift",
        ] {
            #expect(try viewSource(file).contains(".zenOverlayGlass("))
        }
    }

    @Test func pendingSendUsesOneQuietHierarchicalGlassReceipt() throws {
        let content = try viewSource("ContentView.swift")
        let surface = try viewSource("OverlayGlassSurface.swift")

        #expect(content.contains("private struct UndoSendReceipt: View"))
        #expect(content.contains("Message queued"))
        #expect(content.contains("Your message will send shortly."))
        #expect(content.contains(#"Image(systemName: "xmark")"#))
        #expect(content.contains(".frame(width: 28, height: 28)"))
        #expect(content.contains(".frame(width: 360, alignment: .leading)"))
        #expect(content.contains(
            ".zenOverlayGlass(cornerRadius: ZenMetrics.radiusLg, interactive: false)"
        ))
        #expect(content.contains("pendingSendsOutsideOpenedThread.reversed()"))
        #expect(!content.contains("GeometryReader { proxy in"))
        #expect(surface.contains(".glassEffect(.regular, in: shape)"))
    }

    private func viewSource(_ filename: String) throws -> String {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: packageRoot.appending(path: "Sources/ZenMailNative/Views/\(filename)"),
            encoding: .utf8
        )
    }
}
