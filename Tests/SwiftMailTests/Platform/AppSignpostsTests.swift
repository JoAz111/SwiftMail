// SPDX-License-Identifier: MIT
// (`compose.open`, `search.local`, `launch.interactive`, `action.optimistic`,
// `nav.select`) are durations, so each must be a real begin/end interval whose
// state machine tolerates repeated begins and stray ends: `OSSignposter`
// asserts when one interval state is ended twice.

import Testing
@testable import SwiftMail

@Suite("Zen signpost intervals", .serialized)
struct AppSignpostsTests {
    @Test func composeOpenIsMeasuredFromRequestToPresentation() {
        AppSignposts.composeOpenPresented()
        #expect(!AppSignposts.isIntervalOpen("compose.open"))

        AppSignposts.composeOpenRequested()
        #expect(AppSignposts.isIntervalOpen("compose.open"))

        AppSignposts.composeOpenPresented()
        #expect(!AppSignposts.isIntervalOpen("compose.open"))
    }

    @Test func repeatedBeginsReplaceAndRepeatedEndsAreNoOps() {
        AppSignposts.searchLocalBegan()
        AppSignposts.searchLocalBegan()
        #expect(AppSignposts.isIntervalOpen("search.local"))

        AppSignposts.searchLocalPublished()
        AppSignposts.searchLocalPublished()
        #expect(!AppSignposts.isIntervalOpen("search.local"))
    }

    @Test func triageAndNavigationBudgetsAreIndependentIntervals() {
        AppSignposts.actionOptimisticBegan()
        AppSignposts.navSelectBegan()
        #expect(AppSignposts.isIntervalOpen("action.optimistic"))
        #expect(AppSignposts.isIntervalOpen("nav.select"))

        AppSignposts.navSelectPublished()
        #expect(AppSignposts.isIntervalOpen("action.optimistic"))
        #expect(!AppSignposts.isIntervalOpen("nav.select"))

        AppSignposts.actionOptimisticCommitted()
        #expect(!AppSignposts.isIntervalOpen("action.optimistic"))
    }

    @Test func launchInteractiveClosesTheLaunchInterval() {
        AppSignposts.launchStarted()
        #expect(AppSignposts.isIntervalOpen("launch.interactive"))

        AppSignposts.launchInteractive()
        #expect(!AppSignposts.isIntervalOpen("launch.interactive"))
        // Unwired begin (or a second interactive) must not assert.
        AppSignposts.launchInteractive()
        #expect(!AppSignposts.isIntervalOpen("launch.interactive"))
    }

    /// Every compose entry point assigns `overlay` directly (palette, forward,
    /// drafts), not only `toggle`, so the interval must start on the state edge.
    @Test func anyTransitionIntoComposeBeginsTheIntervalAndLeavingEndsIt() {
        AppSignposts.composeOpenPresented()
        let ui = AppUI()

        ui.overlay = .compose
        #expect(AppSignposts.isIntervalOpen("compose.open"))

        ui.closeOverlay()
        #expect(!AppSignposts.isIntervalOpen("compose.open"))

        ui.toggle(.compose)
        #expect(AppSignposts.isIntervalOpen("compose.open"))
        AppSignposts.composeOpenPresented()

        // Re-assigning the same overlay is not a new open.
        ui.overlay = .compose
        #expect(!AppSignposts.isIntervalOpen("compose.open"))
        ui.closeOverlay()
    }
}
