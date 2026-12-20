// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

enum ZenActionBarLayout {
    static let columnWidth: CGFloat = 760
    static let spacing: CGFloat = 3
    static let buttonHorizontalPadding: CGFloat = 9
    static let separatorWidth: CGFloat = 7
    static let primary: [(key: String, label: String)] = [
        ("E", "Archive"), ("H", "Snooze"), ("↵", "Reply All"),
        ("R", "Reply"), ("F", "Forward"), ("U", "Unread"),
    ]
    static let trailing: (key: String, label: String) = ("Space", "Skip")
}

/// Bottom action bar mirroring the Zen keyboard shortcuts as clickable buttons.
/// Each press flashes its button for 150 ms.
struct ZenActionBar: View {
    @Bindable var store: MailStore
    let onSnooze: () -> Void
    let onReply: (ReplyMode) -> Void
    let onForward: () -> Void
    @State private var flashKey: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false)
            controls(compact: true)
        }
        .padding(6)
        .background(AppPalette.bgSecondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(AppPalette.border, lineWidth: 0.75) }
        .padding(.top, 12)
    }

    func controls(compact: Bool) -> some View {
        HStack(spacing: ZenActionBarLayout.spacing) {
            ForEach(ZenActionBarLayout.primary, id: \.key) { item in
                action(item.key, item.label, compact: compact)
            }
            Divider().frame(width: ZenActionBarLayout.separatorWidth, height: 18)
            let skip = ZenActionBarLayout.trailing
            action(skip.key, skip.label, compact: compact)
        }
        .fixedSize()
    }

    func perform(_ key: String) {
        switch key {
        case "E": store.zenArchive()
        case "H": onSnooze()
        case "↵": onReply(.replyAll)
        case "R": onReply(.reply)
        case "F": onForward()
        case "U": store.zenMarkUnreadAndSkip()
        case "Space": store.zenSkipNext()
        default: break
        }
    }

    func action(_ key: String, _ label: String, compact: Bool) -> some View {
        ZenActionButton(key: key, label: label, compact: compact, isFlashing: flashKey == key) {
            flashKey = key
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if flashKey == key { flashKey = nil }
            }
            perform(key)
        }
    }
}

struct ZenActionButton: View {
    let key: String
    let label: String
    var compact = false
    let isFlashing: Bool
    let action: () -> Void
    @Environment(\.decorativeMotionAllowed) private var motionAllowed

    var body: some View {
        Button(action: action) {
            let primary = key == "E"
            HStack(spacing: 7) {
                if !compact || primary || key == "Space" {
                    Text(label).font(.system(size: 12.5, weight: .medium))
                }
                Text(key).font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
                    .background((primary ? AppPalette.bgPrimary : AppPalette.textPrimary).opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 5))
            }
            .fixedSize().padding(.horizontal, compact ? 6 : ZenActionBarLayout.buttonHorizontalPadding).frame(height: 33)
            .foregroundStyle(primary ? AppPalette.bgPrimary : AppPalette.textSecondary)
            .background(primary ? AppPalette.textPrimary : (isFlashing ? AppPalette.bgActive : .clear),
                        in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(MailButtonStyle(.row))
        .help("\(label) (\(key))").accessibilityLabel(label)
        .animation(motionAllowed && !isFlashing ? AppAnimation.release : nil, value: isFlashing)
    }
}
