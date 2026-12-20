// SPDX-License-Identifier: MIT

// Presents account switching and account-level navigation above the sidebar footer.
// Authentication and mailbox ownership remain in `AuthState` and `MailStore`; this file
// only coordinates their user-initiated transitions and renders the dropdown chrome.

import SwiftUI

enum AccountDropdownLayout {
    static let maximumUnscrolledAccounts = 5

    static func needsScrolling(accountCount: Int) -> Bool {
        accountCount > maximumUnscrolledAccounts
    }
}

/// Anchored above the account footer so it can extend beyond the sidebar.
struct AccountDropdown: View {
    @Bindable var auth: AuthState
    @Bindable var ui: AppUI

    var body: some View {
        VStack(spacing: 2) {
            accountList
            Divider().overlay(ZenPalette.border).padding(.vertical, 4)
            actionRow(icon: "plus", title: "Add Account") {
                ui.showAccountMenu = false
                ui.presentSettings(sectionID: "accounts")
            }
            actionRow(icon: "gearshape", title: "Settings") {
                ui.presentSettings()
                ui.showAccountMenu = false
            }
        }
        .padding(4)
        .frame(width: 260)
        .zenOverlayGlass(cornerRadius: ZenMetrics.radiusMd)
        .shadow(color: .black.opacity(0.25), radius: 32, y: 8)
        .zenPanelEntrance()
    }

    @ViewBuilder
    private var accountList: some View {
        if AccountDropdownLayout.needsScrolling(accountCount: auth.accounts.count) {
            ScrollView {
                accountRows
            }
            .frame(maxHeight: 280)
        } else {
            accountRows
        }
    }

    private var accountRows: some View {
        LazyVStack(spacing: 2) {
            ForEach(auth.accounts) { account in
                accountRow(account, isActive: account.id == auth.activeAccount?.id)
            }
        }
    }

    private func accountRow(_ account: Account, isActive: Bool) -> some View {
        let name = account.displayName ?? account.email
        return Button {
            ui.showAccountMenu = false
            guard !isActive else { return }
            Task {
                await auth.switchAccount(to: account)
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(AccountAvatar.color(for: account))
                    .frame(width: 28, height: 28)
                    .overlay {
                        Text(String(name.prefix(1)).uppercased())
                            .zenTypography(13, .semibold)
                            .foregroundStyle(Color.white.opacity(0.92))
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).zenTypography(13, .medium).foregroundStyle(ZenPalette.textPrimary).lineLimit(1)
                    Text(account.email).zenTypography(11).foregroundStyle(ZenPalette.textMuted).lineLimit(1)
                }
                Spacer()
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ZenPalette.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? ZenPalette.bgActive : .clear, in: RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.row))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func actionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(ZenPalette.bgHover).frame(width: 28, height: 28)
                    Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(ZenPalette.textSecondary)
                }
                Text(title).zenTypography(13).foregroundStyle(ZenPalette.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.row))
    }
}
