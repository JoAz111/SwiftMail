// SPDX-License-Identifier: MIT
//
// This file contains executable tests for App UI Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@Suite("App UI state")
struct AppUITests {
    @Test func removedDynamicCategoryFallsBackToPriority() {
        let ui = AppUI()
        ui.activeCategory = "Receipts"

        ui.reconcileCategory(among: ["Priority", "Social", "Other"])

        #expect(ui.activeCategory == "Priority")
    }

    @Test func existingCategorySurvivesCountRefresh() {
        let ui = AppUI()
        ui.activeCategory = "Social"

        ui.reconcileCategory(among: ["Priority", "Social", "Other"])

        #expect(ui.activeCategory == "Social")
    }

    @Test func repeatedReadingScrollsRemainDistinctRequests() throws {
        let ui = AppUI()

        ui.requestReadingScroll(.down)
        let first = try #require(ui.readingScrollRequest)
        ui.requestReadingScroll(.down)
        let second = try #require(ui.readingScrollRequest)

        #expect(first.direction == .down)
        #expect(second.direction == .down)
        #expect(second.revision == first.revision + 1)
    }
}
