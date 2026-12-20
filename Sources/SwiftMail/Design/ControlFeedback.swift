// SPDX-License-Identifier: MIT

import SwiftUI

/// Keep the original hit area. Wide rows change tone without moving the text.
struct MailButtonStyle: ButtonStyle {
    enum Kind { case icon, action, row }
    let kind: Kind
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    init(_ kind: Kind) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let highlighted = enabled && hovered
        let scale: CGFloat = switch kind {
        case .icon: 0.92
        case .action: 0.975
        case .row: 1
        }
        let animation = motionAllowed ? (pressed ? AppAnimation.press : AppAnimation.release) : nil
        configuration.label
            .animation(animation) { label in
                label
                    .scaleEffect(motionAllowed && pressed ? scale : 1)
                    .opacity(pressed ? 0.72 : (kind == .action && highlighted ? 0.88 : 1))
            }
            .background {
                if kind != .action {
                    RoundedRectangle(cornerRadius: kind == .icon ? 6 : LayoutMetrics.navigationRadius)
                        .fill(AppPalette.bgHover)
                        .opacity(highlighted || pressed ? 1 : 0)
                        .animation(motionAllowed ? AppAnimation.release : nil, value: highlighted)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// Keep the same spacing and focus behavior in both workspace selectors.
struct MailSegments<Choice: Hashable, Label: View>: View {
    let choices: [Choice]
    @Binding var selection: Choice
    @ViewBuilder let label: (Choice) -> Label
    @Environment(\.decorativeMotionAllowed) private var motion
    @Environment(\.colorScheme) private var scheme
    @Namespace private var track

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { value in
                let active = selection == value
                Button { selection = value } label: {
                    label(value)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.88)
                        .foregroundStyle(active ? AppPalette.textPrimary : AppPalette.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(scheme == .dark ? Color.white.opacity(0.14) : .white)
                                    .shadow(color: .black.opacity(0.09), radius: 1.4, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: track)
                            }
                        }
                }
                .buttonStyle(MailButtonStyle(.row))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .background(AppPalette.bgActive, in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius))
        .animation(motion ? AppAnimation.settle : nil, value: selection)
        .accessibilityElement(children: .contain)
    }
}

/// Only transient cards move. Their scrim, focus and keyboard routing are live immediately.
private struct PanelEntrance: ViewModifier {
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @State private var appeared = false

    func body(content: Content) -> some View {
        let entering = motionAllowed && !appeared
        content
            .animation(motionAllowed ? AppAnimation.settle : nil) { card in
                card.offset(y: entering ? 4 : 0)
            }
            .onAppear { appeared = true }
    }
}

extension View {
    func mailPanelEntrance() -> some View { modifier(PanelEntrance()) }
}
