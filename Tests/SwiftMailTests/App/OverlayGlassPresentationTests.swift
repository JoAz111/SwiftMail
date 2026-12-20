// SPDX-License-Identifier: MIT

import Foundation
import Testing

@Suite("Overlay Liquid Glass presentation")
struct OverlayGlassPresentationTests {
    @Test func appLevelOverlaysShareNativeGlassWithAnAccessibilityFallback() throws {
        let surface = try viewSource("Design/OverlayGlassSurface.swift")

        // Floating panels should use the system's adaptive macOS 26 material,
        // while Reduce Transparency must retain an opaque, legible surface.
        #expect(surface.contains(#"@Environment(\.accessibilityReduceTransparency)"#))
        #expect(surface.contains(".glassEffect(.regular.interactive(), in: shape)"))
        #expect(surface.contains("AppPalette.bgSurface"))

        for file in [
            "Mail/Compose/ComposeView.swift",
            "Mail/Labels/LabelPickerView.swift",
            "Mail/Actions/SnoozePickerView.swift",
            "App/Window/AccountDropdown.swift",
        ] {
            #expect(try viewSource(file).contains(".mailOverlayGlass("))
        }
    }

    @Test func pendingSendUsesOneQuietHierarchicalGlassReceipt() throws {
        let content = try viewSource("App/Window/ContentView.swift")
        let surface = try viewSource("Design/OverlayGlassSurface.swift")

        #expect(content.contains("private struct UndoSendReceipt: View"))
        #expect(content.contains("Message queued"))
        #expect(content.contains("Your message will send shortly."))
        #expect(content.contains(#"Image(systemName: "xmark")"#))
        #expect(content.contains(".frame(width: 28, height: 28)"))
        #expect(content.contains(".frame(width: 360, alignment: .leading)"))
        #expect(content.contains(
            ".mailOverlayGlass(cornerRadius: LayoutMetrics.radiusLg, interactive: false)"
        ))
        #expect(content.contains("pendingSendsOutsideOpenedThread.reversed()"))
        #expect(!content.contains("GeometryReader { proxy in"))
        #expect(surface.contains(".glassEffect(.regular, in: shape)"))
    }

    private func viewSource(_ filename: String) throws -> String {
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: packageRoot.appending(path: "Sources/SwiftMail/\(filename)"),
            encoding: .utf8
        )
    }
}
