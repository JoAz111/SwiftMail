// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// Shared visual language for sign-in, first-run setup and tutorial coaching.
enum OnboardingVisualStyle {
    static let ink = Color(nsColor: NSColor(
        calibratedRed: 0.075,
        green: 0.075,
        blue: 0.082,
        alpha: 1
    ))
    static let inkRaised = Color(nsColor: NSColor(
        calibratedRed: 0.115,
        green: 0.115,
        blue: 0.125,
        alpha: 1
    ))
    static let inkText = Color.white.opacity(0.96)
    static let inkSecondary = Color.white.opacity(0.66)
    // This token carries small captions on the dark onboarding canvas; 0.58
    // preserves the quiet hierarchy while clearing normal-text contrast.
    static let inkMuted = Color.white.opacity(0.58)
    static let inkHairline = Color.white.opacity(0.11)

    static let panelRadius: CGFloat = 20
    static let controlRadius: CGFloat = 12
}

/// Calm full-window canvas shared by every pre-inbox surface.
///
/// The broad lighting and inset border keep large windows from reading as an
/// unfinished white sheet while remaining effectively monochrome.
struct OnboardingBackdrop: View {
    var body: some View {
        ZStack {
            AppPalette.bgSecondary

            LinearGradient(
                colors: [
                    AppPalette.bgPrimary.opacity(0.96),
                    AppPalette.bgSecondary.opacity(0.84),
                    AppPalette.bgPrimary.opacity(0.72),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [AppPalette.bgPrimary.opacity(0.82), .clear],
                center: UnitPoint(x: 0.7, y: 0.32),
                startRadius: 20,
                endRadius: 620
            )

            RoundedRectangle(cornerRadius: 72)
                .stroke(AppPalette.border.opacity(0.55), lineWidth: 1)
                .frame(width: 900, height: 900)
                .rotationEffect(.degrees(18))
                .offset(x: 560, y: -520)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Real product mark used consistently instead of mixing the app icon with
/// unrelated SF Symbols across onboarding surfaces.
struct SwiftMailBrand: View {
    enum Tone {
        case standard
        case onInk
    }

    let tone: Tone
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 9 : 11) {
            Image(nsImage: Self.logo)
                .resizable()
                .interpolation(.high)
                .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 7 : 9))
                .overlay {
                    RoundedRectangle(cornerRadius: compact ? 7 : 9)
                        .stroke(borderColor, lineWidth: 1)
                }

            Text("SWIFTMAIL")
                .mailTypography(compact ? 11 : 12, .bold)
                .tracking(compact ? 1.45 : 1.75)
                .foregroundStyle(foregroundColor)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SwiftMail")
    }

    private var foregroundColor: Color {
        tone == .onInk ? OnboardingVisualStyle.inkText : AppPalette.textPrimary
    }

    private var borderColor: Color {
        tone == .onInk ? OnboardingVisualStyle.inkHairline : AppPalette.border
    }

    private static let logo: NSImage = {
        guard let url = Bundle.module.url(
            forResource: "swiftmail-app-icon",
            withExtension: "png"
        ), let image = NSImage(contentsOf: url) else {
            return NSImage()
        }
        return image
    }()
}

/// Primary action shared across setup and sign-in.
struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .mailTypography(13, .semibold)
            .foregroundStyle(Color.white.opacity(isEnabled ? 0.96 : 0.5))
            .padding(.horizontal, 20)
            .frame(minHeight: 42)
            .background(
                OnboardingVisualStyle.ink.opacity(
                    isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.38
                ),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            }
            .scaleEffect(motionAllowed && configuration.isPressed ? 0.975 : 1)
            .animation(motionAllowed ? (configuration.isPressed ? AppAnimation.press : AppAnimation.release) : nil,
                       value: configuration.isPressed)
    }
}

/// Quiet secondary action used where native bordered buttons would compete
/// with the single primary path.
struct OnboardingSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .mailTypography(13, .medium)
            .foregroundStyle(AppPalette.textPrimary)
            .padding(.horizontal, 18)
            .frame(minHeight: 42)
            .background(
                configuration.isPressed ? AppPalette.bgActive : AppPalette.bgHover,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .stroke(AppPalette.border, lineWidth: 1)
            }
    }
}

/// Physical-but-restrained keyboard cue shared by setup and tutorial coaching.
struct OnboardingKeycap: View {
    let text: String
    var compact = false
    var emphasized = false

    var body: some View {
        Text(text)
            .font(AppTypography.mono(compact ? 11 : 15, .bold))
            .foregroundStyle(OnboardingVisualStyle.ink)
            .frame(minWidth: compact ? 28 : 42, minHeight: compact ? 27 : 39)
            .padding(.horizontal, compact ? 4 : 8)
            .background(
                LinearGradient(
                    colors: [Color.white, Color(white: 0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: compact ? 7 : 10)
            )
            .overlay {
                RoundedRectangle(cornerRadius: compact ? 7 : 10)
                    .stroke(Color.black.opacity(0.18), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.25), radius: 5, y: 3)
            .scaleEffect(emphasized ? 1.08 : 1)
    }
}
