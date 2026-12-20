// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import SwiftMail

@Suite("Silent email tracker protection")
struct SilentTrackerProtectionTests {
    @Test func openingAThreadDoesNotScanOrPresentTrackerCounts() throws {
        let source = try sourceText("Mail/Reader/ReadingPaneView.swift")

        #expect(!source.contains("scanTrackerMetadata"))
        #expect(!source.contains("TrackerProtectionChip"))
        #expect(!source.contains("blockedTrackerCount"))
        #expect(!source.contains("MailTrackerRuleSet"))
    }

    @Test func settingsDoNotExposeTrackerStatusOrCounts() throws {
        let source = try sourceText("Settings/SettingsView.swift")

        #expect(!source.localizedCaseInsensitiveContains("tracker"))
    }

    @Test func webKitBlockingRemainsInstalledWithoutPresentationMetadata() throws {
        let warmer = try sourceText("Mail/Reader/HTML/WebKitWarmer.swift")
        let resources = try sourceText("Mail/Reader/HTML/MailRenderingResources.swift")

        #expect(warmer.contains("installTrackerRulesIfNeeded"))
        #expect(warmer.contains("configuration.userContentController.add(trackerRules)"))
        #expect(resources.contains("WKContentRuleListStore.default()"))
        #expect(resources.contains("compileContentRuleList"))
    }

    private func sourceText(_ relativePath: String) throws -> String {
        try String(contentsOf: sourceURL(relativePath), encoding: .utf8)
    }

    private func sourceURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/SwiftMail/\(relativePath)")
            .standardizedFileURL
    }
}
