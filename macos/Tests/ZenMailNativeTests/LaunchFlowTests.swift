// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Launch Flow Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@Suite struct LaunchFlowTests {
    @Test func firstRunConnectsGmailBeforeOnboarding() {
        #expect(LaunchFlowStage.resolve(
            onboardingLoaded: true,
            onboardingCompleted: false,
            tutorialActive: false,
            signedIn: false
        ) == .gmailConnection)

        #expect(LaunchFlowStage.resolve(
            onboardingLoaded: true,
            onboardingCompleted: true,
            tutorialActive: false,
            signedIn: false
        ) == .gmailConnection)
    }

    @Test func signedInUserCompletesOnboardingBeforeTheMailbox() {
        #expect(LaunchFlowStage.resolve(
            onboardingLoaded: true,
            onboardingCompleted: false,
            tutorialActive: false,
            signedIn: true
        ) == .onboarding)

        #expect(LaunchFlowStage.resolve(
            onboardingLoaded: true,
            onboardingCompleted: true,
            tutorialActive: false,
            signedIn: true
        ) == .mailbox)
    }

    @Test func tutorialRunsBeforeTheMailboxOnlyAfterAccountConnection() {
        #expect(LaunchFlowStage.resolve(
            onboardingLoaded: true,
            onboardingCompleted: false,
            tutorialActive: true,
            signedIn: true
        ) == .tutorial)
    }
}
