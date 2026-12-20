// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Decision Purge Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Launch decision purge")
struct DecisionPurgeTests {
    @Test("Rejected migration and inactive frame-host paths are absent")
    func rejectedArchitectureIsGone() throws {
        let source = try allProductionSource()
        let forbidden = [
            ["Legacy", "Store"].joined(),
            ["Native", "Store", "Importer"].joined(),
            ["observe", "Backend", "Sync"].joined(),
            ["Mail", "Frame", "Host", ".configuration"].joined(),
            ["Mail", "Tracker", "Scanner"].joined(),
        ]

        for symbol in forbidden {
            #expect(!source.contains(symbol), "Rejected symbol remains: \(symbol)")
        }
        #expect(source.contains("enum MailRenderingResources"))
    }

    @Test("Decision purge preserves hostile-markup sanitization")
    func sanitizerBehaviorRemainsLive() {
        let sanitized = MailHTMLSanitizer.sanitize(
            "<script>window.evil = true</script><p onclick=\"evil()\">Kept</p>"
        )

        #expect(!sanitized.localizedCaseInsensitiveContains("script"))
        #expect(!sanitized.localizedCaseInsensitiveContains("onclick"))
        #expect(sanitized.contains("<p>Kept</p>"))
    }

    private func allProductionSource() throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceRoot = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative")
        let enumerator = FileManager.default.enumerator(
            at: sourceRoot,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        var source = ""
        while let file = enumerator?.nextObject() as? URL {
            guard ["swift", "js"].contains(file.pathExtension) else { continue }
            source += try String(contentsOf: file, encoding: .utf8)
        }
        return source
    }
}
