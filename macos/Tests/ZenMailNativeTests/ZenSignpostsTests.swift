// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Zen Signposts. Instruments budgets
// (`compose.open`, `search.local`, `launch.interactive`, `action.optimistic`,
// `nav.select`) are durations, so each must be a real begin/end interval whose
// state machine tolerates repeated begins and stray ends: `OSSignposter`
// asserts when one interval state is ended twice.

import Testing
@testable import ZenMailNative

@Suite("Zen signpost intervals", .serialized)
struct ZenSignpostsTests {
    @Test func composeOpenIsMeasuredFromRequestToPresentation() {
        ZenSignposts.composeOpenPresented()
        #expect(!ZenSignposts.isIntervalOpen("compose.open"))

        ZenSignposts.composeOpenRequested()
        #expect(ZenSignposts.isIntervalOpen("compose.open"))

        ZenSignposts.composeOpenPresented()
        #expect(!ZenSignposts.isIntervalOpen("compose.open"))
    }

    @Test func repeatedBeginsReplaceAndRepeatedEndsAreNoOps() {
        ZenSignposts.searchLocalBegan()
        ZenSignposts.searchLocalBegan()
        #expect(ZenSignposts.isIntervalOpen("search.local"))

        ZenSignposts.searchLocalPublished()
        ZenSignposts.searchLocalPublished()
        #expect(!ZenSignposts.isIntervalOpen("search.local"))
    }

    @Test func triageAndNavigationBudgetsAreIndependentIntervals() {
        ZenSignposts.actionOptimisticBegan()
        ZenSignposts.navSelectBegan()
        #expect(ZenSignposts.isIntervalOpen("action.optimistic"))
        #expect(ZenSignposts.isIntervalOpen("nav.select"))

        ZenSignposts.navSelectPublished()
        #expect(ZenSignposts.isIntervalOpen("action.optimistic"))
        #expect(!ZenSignposts.isIntervalOpen("nav.select"))

        ZenSignposts.actionOptimisticCommitted()
        #expect(!ZenSignposts.isIntervalOpen("action.optimistic"))
    }

    @Test func launchInteractiveClosesTheLaunchInterval() {
        ZenSignposts.launchStarted()
        #expect(ZenSignposts.isIntervalOpen("launch.interactive"))

        ZenSignposts.launchInteractive()
        #expect(!ZenSignposts.isIntervalOpen("launch.interactive"))
        // Unwired begin (or a second interactive) must not assert.
        ZenSignposts.launchInteractive()
        #expect(!ZenSignposts.isIntervalOpen("launch.interactive"))
    }

    /// Every compose entry point assigns `overlay` directly (palette, forward,
    /// drafts), not only `toggle`, so the interval must start on the state edge.
    @Test func anyTransitionIntoComposeBeginsTheIntervalAndLeavingEndsIt() {
        ZenSignposts.composeOpenPresented()
        let ui = AppUI()

        ui.overlay = .compose
        #expect(ZenSignposts.isIntervalOpen("compose.open"))

        ui.closeOverlay()
        #expect(!ZenSignposts.isIntervalOpen("compose.open"))

        ui.toggle(.compose)
        #expect(ZenSignposts.isIntervalOpen("compose.open"))
        ZenSignposts.composeOpenPresented()

        // Re-assigning the same overlay is not a new open.
        ui.overlay = .compose
        #expect(!ZenSignposts.isIntervalOpen("compose.open"))
        ui.closeOverlay()
    }
}
