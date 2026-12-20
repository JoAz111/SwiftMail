// SPDX-License-Identifier: MIT

import SwiftUI

/// The reader fills the star immediately. Only starring triggers the accent.
struct StarSymbol: View {
    let isStarred: Bool
    var size: CGFloat = 12
    var inactiveColor = AppPalette.textMuted

    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @State private var activation = 0

    var body: some View {
        ZStack {
            Image(systemName: "star")
                .opacity(isStarred ? 0 : 1)
                .scaleEffect(isStarred ? 0.78 : 1)

            Image(systemName: "star.fill")
                .foregroundStyle(AppPalette.starred)
                .opacity(isStarred ? 1 : 0)
                .scaleEffect(isStarred ? 1 : 0.78)
        }
        .font(.system(size: size, weight: .regular))
        .foregroundStyle(inactiveColor)
        .symbolEffect(.bounce, options: .speed(1.8), value: activation)
        .symbolEffectsRemoved(!motionAllowed)
        .animation(
            motionAllowed ? AppAnimation.release : nil,
            value: isStarred
        )
        .onChange(of: isStarred) { oldValue, newValue in
            if motionAllowed, !oldValue, newValue {
                activation += 1
            }
        }
        .accessibilityHidden(true)
    }
}
