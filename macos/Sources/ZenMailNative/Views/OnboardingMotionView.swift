// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Onboarding Motion View surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

import SwiftUI

/// Hosts the six Figma-authored onboarding motion studies. Each study loops at
/// its authored duration while this window is active, then resolves to its last
/// frame for Reduce Motion and under system energy pressure.
struct OnboardingMotionView: View {
    let stepID: String
    let compact: Bool

    @Environment(\.decorativeMotionAllowed) private var motionIsPermitted

    var body: some View {
        GeometryReader { geometry in
            let canvas = canvasSize(in: geometry.size)

            OnboardingFigmaMotionView(
                stepID: stepID,
                motionIsPermitted: motionIsPermitted
            )
            .frame(width: canvas.width, height: canvas.height)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .accessibilityHidden(true)
    }

    private func canvasSize(in available: CGSize) -> CGSize {
        CGSize(
            width: min(available.width, compact ? 520 : 760),
            height: min(available.height, compact ? 280 : 420)
        )
    }
}
