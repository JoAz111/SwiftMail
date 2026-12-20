// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Onboarding Figma Motion Timeline Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@testable import ZenMailNative

@Suite("Figma onboarding motion timelines")
struct OnboardingFigmaMotionTimelineTests {
    @Test("Each screen keeps its authored cohort duration")
    func authoredDurations() {
        #expect(WelcomeMotionTimeline.duration == 3)
        #expect(GoalMotionTimeline.duration == 3)
        #expect(WorkflowMotionTimeline.duration == 3.2)
        #expect(AIMotionTimeline.duration == 3.2)
        #expect(ReadyMotionTimeline.duration == 3.2)

        let start = Date(timeIntervalSinceReferenceDate: 100)
        #expect(abs(FigmaMotionProgress.loop(
            at: start.addingTimeInterval(1.6),
            from: start,
            duration: 3.2
        ) - 0.5) < 0.000_001)
        #expect(abs(FigmaMotionProgress.loop(
            at: start.addingTimeInterval(3.2),
            from: start,
            duration: 3.2
        )) < 0.000_001)
    }

    @Test("Welcome resolves sample mail into the local preview")
    func welcomeResolution() {
        let state = WelcomeMotionTimeline.state(at: 1)
        #expect(state.mailAOpacity == 0)
        #expect(state.mailBOpacity == 0)
        #expect(state.mailCOpacity == 0)
        #expect(state.shieldOpacity == 1)
        #expect(state.shieldScale == 1)
        #expect(state.trayScale == 1)
        #expect(state.labelOpacity == 1)
    }

    @Test("Goal resolves on Focus after visiting all three lanes")
    func goalResolution() {
        let state = GoalMotionTimeline.state(at: 1)
        #expect(state.speedOpacity == 0.36)
        #expect(state.focusOpacity == 1)
        #expect(state.zeroOpacity == 0.36)
        #expect(state.lensY == 0)
        #expect(state.lensScale == 1)
        #expect(state.labelOpacity == 1)
    }

    @Test("Workflow uses the authored step cut and clears the active mail")
    func workflowResolution() {
        #expect(WorkflowMotionTimeline.state(at: 0.275).secondRowOpacity == 1)
        #expect(WorkflowMotionTimeline.state(at: 0.28125).secondRowOpacity == 0)

        let state = WorkflowMotionTimeline.state(at: 1)
        #expect(state.thirdRowY == -105)
        #expect(state.activeOpacity == 0)
        #expect(state.activeX == 588)
        #expect(state.activeY == 160)
        #expect(state.jOpacity == 0.58)
        #expect(state.eOpacity == 0.58)
        #expect(state.labelOpacity == 1)
    }

    @Test("AI resolves with categorization and the summary visible")
    func aiResolution() {
        let state = AIMotionTimeline.state(at: 1)
        #expect(state.sourceOpacity == 0.16)
        #expect(state.sourceX == -82)
        #expect(state.summaryOpacity == 1)
        #expect(state.labelOpacity == 1)
    }

    @Test("Ready resolves all five keys without moving real mail")
    func readyResolution() {
        let state = ReadyMotionTimeline.state(at: 1)
        #expect(state.inboxY == 0)
        #expect(state.inboxScale == 1)
        #expect(state.keyOpacities == Array(repeating: 1, count: 5))
        #expect(state.keyYs == Array(repeating: 0, count: 5))
        #expect(state.keyScales == Array(repeating: 1, count: 5))
        #expect(state.labelOpacity == 1)
    }
}
