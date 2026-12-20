// SPDX-License-Identifier: MIT

import Testing
@testable import SwiftMail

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
