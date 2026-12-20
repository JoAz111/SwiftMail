// SPDX-License-Identifier: MIT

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
                .mailTypography(11, .medium)
        }
        .foregroundStyle(AppPalette.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(AppPalette.bgSurface, in: Capsule())
        .overlay { Capsule().stroke(AppPalette.border) }
        .accessibilityLabel(text)
    }
}
