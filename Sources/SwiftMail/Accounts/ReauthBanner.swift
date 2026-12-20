// SPDX-License-Identifier: MIT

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
                        .foregroundStyle(AppPalette.textSecondary)
                    Text("Reconnect \(account.email) to keep mail syncing.")
                        .mailTypography(12, .medium)
                        .foregroundStyle(AppPalette.textPrimary)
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
                    Divider().overlay(AppPalette.border)
                }
            }

            if let message {
                Text(message)
                    .mailTypography(11)
                    .foregroundStyle(AppPalette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 7)
                    .accessibilityAnnouncement(message)
            }
        }
        .background(AppPalette.bgSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppPalette.borderSolid).frame(height: 1)
        }
    }
}
