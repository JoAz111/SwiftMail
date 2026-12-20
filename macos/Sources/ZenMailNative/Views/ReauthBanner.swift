// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Reauth Banner surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

import SwiftUI

/// Stateless recovery presentation. Authentication and scheduler work remain
/// in `AuthState`; this view only preserves account order and forwards clicks.
struct ReauthBanner: View {
    let accounts: [Account]
    let message: String?
    let onReconnect: (Account) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(accounts) { account in
                HStack(spacing: 8) {
                    Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(ZenPalette.textSecondary)
                    Text("Reconnect \(account.email) to keep mail syncing.")
                        .zenTypography(12, .medium)
                        .foregroundStyle(ZenPalette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    Button("Reconnect") {
                        onReconnect(account)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)

                if account.id != accounts.last?.id {
                    Divider().overlay(ZenPalette.border)
                }
            }

            if let message {
                Text(message)
                    .zenTypography(11)
                    .foregroundStyle(ZenPalette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 7)
                    .accessibilityAnnouncement(message)
            }
        }
        .background(ZenPalette.bgSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ZenPalette.borderSolid).frame(height: 1)
        }
    }
}
