// SPDX-License-Identifier: MIT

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
