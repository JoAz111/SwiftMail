// SPDX-License-Identifier: MIT

import Testing
@testable import SwiftMail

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
