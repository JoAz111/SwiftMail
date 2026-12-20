// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Offline Status Pill surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

import SwiftUI

/// Compact, read-only projection of durable queued work while reachability is
/// offline. Queue ownership remains in the engine; this view never polls.
struct OfflineStatusPill: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .zenTypography(11, .medium)
        }
        .foregroundStyle(ZenPalette.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(ZenPalette.bgSurface, in: Capsule())
        .overlay { Capsule().stroke(ZenPalette.border) }
        .accessibilityLabel(text)
    }
}
