// SPDX-License-Identifier: MIT

import SwiftUI

struct InboxZeroView: View {
    let celebrate: Bool

    var body: some View {
        VStack(spacing: 10) {
            InboxZeroMark(celebrate: celebrate)
            Text("Inbox Zero")
                .zenTypography(16, .semibold)
                .foregroundStyle(ZenPalette.textPrimary)
            Text("You're all caught up.")
                .zenTypography(13)
                .foregroundStyle(ZenPalette.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Only clearing the last conversation earns a check. An already empty inbox stays still.
struct InboxZeroMark: View {
    let celebrate: Bool
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @State private var appeared = false

    var body: some View {
        ZStack {
            if !celebrate {
                Image(systemName: "tray")
            } else if appeared || !motionAllowed {
                Image(systemName: "checkmark.circle")
                    .transition(.symbolEffect(.drawOn, options: .speed(1.6)))
            }
        }
        .font(.system(size: 34, weight: .light))
        .foregroundStyle(ZenPalette.textMuted)
        .frame(width: 44, height: 40)
        .symbolEffectsRemoved(!motionAllowed)
        .accessibilityHidden(true)
        .onAppear { withAnimation(motionAllowed ? ZenAnim.settle : nil) { appeared = true } }
    }
}
