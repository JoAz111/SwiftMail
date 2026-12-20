// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Silent Tracker Protection Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Silent email tracker protection")
struct SilentTrackerProtectionTests {
    @Test func openingAThreadDoesNotScanOrPresentTrackerCounts() throws {
        let source = try sourceText("Views/ReadingPaneView.swift")

        #expect(!source.contains("scanTrackerMetadata"))
        #expect(!source.contains("TrackerProtectionChip"))
        #expect(!source.contains("blockedTrackerCount"))
        #expect(!source.contains("MailTrackerRuleSet"))
    }

    @Test func settingsDoNotExposeTrackerStatusOrCounts() throws {
        let source = try sourceText("Views/SettingsView.swift")

        #expect(!source.localizedCaseInsensitiveContains("tracker"))
    }

    @Test func webKitBlockingRemainsInstalledWithoutPresentationMetadata() throws {
        let warmer = try sourceText("Support/WebKitWarmer.swift")
        let resources = try sourceText("Support/MailRenderingResources.swift")

        #expect(warmer.contains("installTrackerRulesIfNeeded"))
        #expect(warmer.contains("configuration.userContentController.add(trackerRules)"))
        #expect(resources.contains("WKContentRuleListStore.default()"))
        #expect(resources.contains("compileContentRuleList"))
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try String(contentsOf: sourceURL(relativePath), encoding: .utf8)
    }

    private func sourceURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/ZenMailNative/\(relativePath)")
            .standardizedFileURL
    }
}
