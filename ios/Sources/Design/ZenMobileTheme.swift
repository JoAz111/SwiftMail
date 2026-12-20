import SwiftUI
import UIKit

private extension UIColor {
    convenience init(zenRGB: UInt, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((zenRGB >> 16) & 0xFF) / 255,
            green: CGFloat((zenRGB >> 8) & 0xFF) / 255,
            blue: CGFloat(zenRGB & 0xFF) / 255,
            alpha: alpha
        )
    }
}

private func zenDynamicColor(
    light: UInt,
    dark: UInt,
    lightAlpha: CGFloat = 1,
    darkAlpha: CGFloat = 1
) -> Color {
    Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                UIColor(zenRGB: dark, alpha: darkAlpha)
            } else {
                UIColor(zenRGB: light, alpha: lightAlpha)
            }
        }
    )
}

enum ZenMobilePalette {
    static let canvas = zenDynamicColor(light: 0xF5F5F7, dark: 0x1C1C1E)
    static let surface = zenDynamicColor(light: 0xFFFFFF, dark: 0x242426)
    static let surfaceSubtle = zenDynamicColor(light: 0xF5F5F7, dark: 0x2C2C2E)
    static let row = zenDynamicColor(light: 0xFFFFFF, dark: 0x242426)
    static let textPrimary = zenDynamicColor(light: 0x292929, dark: 0xF4F4F5)
    static let textSecondary = zenDynamicColor(light: 0x5D5D5D, dark: 0xD0D0D3)
    static let textMuted = zenDynamicColor(light: 0x65656A, dark: 0x9A9AA0)
    static let border = zenDynamicColor(light: 0xE3E3E6, dark: 0x3E3E42)
    static let graphite = zenDynamicColor(light: 0x505058, dark: 0x505058)
    static let interactiveInk = zenDynamicColor(
        light: 0x505058,
        dark: 0xE0E0E3
    )
    static let action = graphite
    static let success = zenDynamicColor(light: 0x356A46, dark: 0x6FA982)
    static let successSoft = zenDynamicColor(light: 0xEAF2EC, dark: 0x253229)
    static let danger = zenDynamicColor(light: 0x8A3030, dark: 0x8A3030)
    static let dangerInk = zenDynamicColor(
        light: 0x8A3030,
        dark: 0xF0A4A4
    )
    static let voice = graphite
    static let brief = zenDynamicColor(light: 0xEFF1F5, dark: 0x2A2B31)
}

enum ZenMobileMetrics {
    static let screenInset: CGFloat = 16
    static let cardRadius: CGFloat = 26
    static let controlRadius: CGFloat = 16
    static let minimumHitTarget: CGFloat = 44
}

enum ZenMobileType {
    static let screenTitle = Font.title2.weight(.semibold)
    static let readerSubject = Font.title2.weight(.semibold)
    static let body = Font.body
    static let rowSender = Font.subheadline.weight(.semibold)
    static let rowSubject = Font.subheadline
    static let rowPreview = Font.caption
    static let control = Font.subheadline.weight(.semibold)
    static let metadata = Font.caption
    static let micro = Font.caption2
}

enum ZenMobileMotion {
    static func quick(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.2)
    }

    static func settle(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.26)
    }
}

struct ZenQuietButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(
                reduceMotion
                    ? 1
                    : (configuration.isPressed ? 0.97 : 1)
            )
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.08),
                value: configuration.isPressed
            )
    }
}

struct ZenCardModifier: ViewModifier {
    var radius = ZenMobileMetrics.cardRadius
    var shadow = false

    func body(content: Content) -> some View {
        content
            .background(
                ZenMobilePalette.surface,
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(ZenMobilePalette.border, lineWidth: 1)
            }
            .shadow(
                color: shadow ? .black.opacity(0.08) : .clear,
                radius: shadow ? 9 : 0,
                x: 0,
                y: shadow ? 5 : 0
            )
    }
}

struct ZenGlassSurfaceModifier: ViewModifier {
    let radius: CGFloat
    let tint: Color?
    let isInteractive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    .regular
                        .tint(tint)
                        .interactive(isInteractive),
                    in: RoundedRectangle(
                        cornerRadius: radius,
                        style: .continuous
                    )
                )
        } else {
            content
                .background(
                    .ultraThinMaterial,
                    in: RoundedRectangle(
                        cornerRadius: radius,
                        style: .continuous
                    )
                )
                .overlay {
                    RoundedRectangle(
                        cornerRadius: radius,
                        style: .continuous
                    )
                    .stroke(ZenMobilePalette.border, lineWidth: 1)
                }
        }
    }
}

extension View {
    func zenCard(
        radius: CGFloat = ZenMobileMetrics.cardRadius,
        shadow: Bool = false
    ) -> some View {
        modifier(ZenCardModifier(radius: radius, shadow: shadow))
    }

    func zenGlassSurface(
        radius: CGFloat = ZenMobileMetrics.controlRadius,
        tint: Color? = nil,
        isInteractive: Bool = false
    ) -> some View {
        modifier(
            ZenGlassSurfaceModifier(
                radius: radius,
                tint: tint,
                isInteractive: isInteractive
            )
        )
    }
}

struct ZenInitialsAvatar: View {
    let initials: String
    var color = Color(red: 1, green: 0.88, blue: 0.63)
    var size: CGFloat = 30

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.37, weight: .semibold))
            .foregroundStyle(ZenMobilePalette.textPrimary)
            .frame(width: size, height: size)
            .background(color, in: Circle())
            .accessibilityLabel(initials)
    }
}

struct ZenSharpZ: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let inset = min(rect.width, rect.height) * 0.125

        path.move(to: CGPoint(x: inset, y: inset))
        path.addLine(to: CGPoint(x: rect.width - inset, y: inset))
        path.addLine(to: CGPoint(x: inset * 1.25, y: rect.height - inset))
        path.addLine(to: CGPoint(x: rect.width - inset, y: rect.height - inset))

        return path
    }
}
