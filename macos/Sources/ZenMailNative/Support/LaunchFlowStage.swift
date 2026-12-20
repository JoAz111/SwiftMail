// SPDX-License-Identifier: MIT
//
// This file provides shared Launch Flow Stage helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

enum LaunchFlowStage: Equatable, Sendable {
    case resolvingOnboarding
    case onboarding
    case tutorial
    case gmailConnection
    case mailbox

    static func resolve(
        onboardingLoaded: Bool,
        onboardingCompleted: Bool,
        tutorialActive: Bool,
        signedIn: Bool
    ) -> Self {
        guard onboardingLoaded else { return .resolvingOnboarding }
        guard signedIn else { return .gmailConnection }
        if tutorialActive { return .tutorial }
        guard onboardingCompleted else { return .onboarding }
        return .mailbox
    }
}
