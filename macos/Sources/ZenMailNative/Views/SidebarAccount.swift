// SPDX-License-Identifier: MIT

import SwiftUI

struct SidebarStatusPresentation {
    let label: String
    let systemImage: String
    let tint: Color
}

func sidebarStatus(for status: SyncStatus) -> SidebarStatusPresentation? {
    switch status {
    case .idle:
        nil
    case .syncing:
        SidebarStatusPresentation(label: "Syncing", systemImage: "arrow.triangle.2.circlepath", tint: ZenPalette.textMuted)
    case .offline:
        SidebarStatusPresentation(label: "Offline", systemImage: "wifi.slash", tint: ZenPalette.statusWarning)
    case .syncError(let message):
        SidebarStatusPresentation(label: message, systemImage: "exclamationmark.triangle", tint: ZenPalette.statusError)
    case .processingAction:
        SidebarStatusPresentation(label: "Updating", systemImage: "tray.and.arrow.down", tint: ZenPalette.textMuted)
    case .sending:
        SidebarStatusPresentation(label: "Sending", systemImage: "paperplane", tint: ZenPalette.textMuted)
    case .loginFailed:
        SidebarStatusPresentation(label: "Sign in again", systemImage: "person.crop.circle.badge.exclamationmark", tint: ZenPalette.statusError)
    case .clockMismatch:
        SidebarStatusPresentation(label: "Check clock", systemImage: "clock.badge.exclamationmark", tint: ZenPalette.statusWarning)
    }
}

struct SidebarStatusRow: View {
    let status: SidebarStatusPresentation
    var animates = false
    @Environment(\.decorativeMotionAllowed) private var motionAllowed

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: status.systemImage)
                .font(.system(size: ZenMetrics.navigationIconSize, weight: .medium))
                .frame(width: ZenMetrics.navigationIconSize, height: ZenMetrics.navigationIconSize)
                .symbolEffect(
                    .rotate.wholeSymbol,
                    options: .repeating.speed(0.85),
                    isActive: animates && motionAllowed
                )

            Text(status.label)
                .zenTypography(11, .medium)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .foregroundStyle(status.tint)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SidebarSymbol: View {
    let systemImage: String

    init(_ systemImage: String) { self.systemImage = systemImage }

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: ZenMetrics.navigationIconSize, weight: .regular))
            .symbolRenderingMode(.monochrome)
            .frame(width: 20, height: 20)
    }
}

struct AccountFooter: View {
#if DEBUG
    @Environment(AvatarStore.self) private var avatars
#endif
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @Bindable var ui: AppUI
    let account: Account?
    @State var isHovered = false

    var name: String { account?.displayName ?? account?.email ?? "SwiftMail" }
    private var email: String { account?.email ?? "Not signed in" }

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(ZenPalette.borderSolid)

            Button { ui.showAccountMenu.toggle() } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(account.map(AccountAvatar.color(for:)) ?? AvatarColor.fill(for: email))
                        .frame(width: 26, height: 26)
                        .overlay {
                            Text(String(name.prefix(1)).uppercased())
                                .zenTypography(12, .semibold)
                                .foregroundStyle(Color.white.opacity(0.92))
                        }
#if DEBUG
                        .overlay {
                            if avatars.isPreview {
                                SenderAvatar(sender: name, email: email, avatarText: String(name.prefix(1)), size: 26)
                            }
                        }
#endif

                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .zenTypography(12, .semibold)
                            .foregroundStyle(ZenPalette.textPrimary)
                            .lineLimit(1)
                        Text(email)
                            .zenTypography(10)
                            .foregroundStyle(ZenPalette.textMuted)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.system(size: ZenMetrics.navigationIconSize))
                        .foregroundStyle(ZenPalette.textMuted)
                        .rotationEffect(.degrees(ui.showAccountMenu ? 180 : 0))
                        .animation(motionAllowed ? ZenAnim.settle : nil, value: ui.showAccountMenu)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (ui.showAccountMenu || isHovered) ? ZenPalette.bgHover : .clear,
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account menu")
            .accessibilityValue("\(email), \(ui.showAccountMenu ? "Expanded" : "Collapsed")")
            .accessibilityAddTraits(ui.showAccountMenu ? .isSelected : [])
            .onHover { isHovered = $0 }
            .padding(8)
        }
    }
}
