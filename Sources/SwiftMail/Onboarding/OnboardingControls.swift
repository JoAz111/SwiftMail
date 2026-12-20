// SPDX-License-Identifier: MIT

import SwiftUI

struct OnboardingLayout {
    let compactHeight: Bool
    let showsVisual: Bool
    let contentWidth: CGFloat
    let contentHorizontalPadding: CGFloat
    let motionHeight: CGFloat
    let visualPadding: CGFloat
    let presentationScale: CGFloat
    let canvasSize: CGSize

    init(size: CGSize) {
        let usableHeight = max(size.height, 0)
        let usesCompactHeight = usableHeight < 706
        let scale = usesCompactHeight ? 1 : min(1, usableHeight / 800)

        compactHeight = usesCompactHeight
        showsVisual = size.width >= 1_020
        contentWidth = size.width < 1_380 ? 455 : 510
        contentHorizontalPadding = size.width < 1_020 ? 30 : 42
        visualPadding = compactHeight ? 24 : 38
        presentationScale = scale
        canvasSize = CGSize(
            width: max(size.width, 0) / scale,
            height: usableHeight / scale
        )
        motionHeight = compactHeight
            ? max(200, min(300, usableHeight * 0.5))
            : 440
    }
}

// MARK: - Question controls

struct SetupConfirmation: View {
    let email: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(AppPalette.bgPrimary)
                .frame(width: 28, height: 28)
                .background(AppPalette.textPrimary, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text("Gmail connected")
                    .mailTypography(12, .semibold)
                    .foregroundStyle(AppPalette.textPrimary)
                Text(email ?? "Ready for setup")
                    .mailTypography(11)
                    .foregroundStyle(AppPalette.textMuted)
                    .lineLimit(1)
            }

            Spacer()

            Text("READY")
                .mailTypography(8.5, .bold)
                .tracking(1)
                .foregroundStyle(AppPalette.textMuted)
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background(AppPalette.bgSecondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(AppPalette.border, lineWidth: 1)
        }
    }
}

struct OptionRow: View {
    let index: Int
    let option: OnboardingOption
    let isSelected: Bool
    let compact: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("\(index)")
                .font(AppTypography.mono(9.5, .bold))
                .foregroundStyle(indexForeground)
                .frame(width: 24, height: 24)
                .background(indexBackground, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(indexBorder, lineWidth: 1)
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(option.title)
                    .mailTypography(compact ? 12 : 12.5, .semibold)
                    .foregroundStyle(primaryForeground)
                    .lineLimit(1)
                Text(option.detail)
                    .mailTypography(compact ? 10 : 10.5)
                    .foregroundStyle(secondaryForeground)
                    .lineLimit(compact ? 1 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : AppPalette.textMuted)
        }
        .padding(.horizontal, 13)
        .frame(minHeight: compact ? 50 : 59)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(rowBorder, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    private var rowBackground: Color {
        isSelected ? OnboardingVisualStyle.ink : AppPalette.bgSecondary.opacity(0.72)
    }

    private var rowBorder: Color {
        isSelected ? Color.white.opacity(0.08) : AppPalette.border
    }

    private var primaryForeground: Color {
        isSelected ? OnboardingVisualStyle.inkText : AppPalette.textPrimary
    }

    private var secondaryForeground: Color {
        isSelected ? OnboardingVisualStyle.inkSecondary : AppPalette.textMuted
    }

    private var indexForeground: Color {
        isSelected ? OnboardingVisualStyle.inkText : AppPalette.textMuted
    }

    private var indexBackground: Color {
        isSelected ? Color.white.opacity(0.1) : AppPalette.bgHover
    }

    private var indexBorder: Color {
        isSelected ? Color.white.opacity(0.12) : AppPalette.border
    }
}
