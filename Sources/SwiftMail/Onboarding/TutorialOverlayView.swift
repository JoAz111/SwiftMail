// SPDX-License-Identifier: MIT

// Renders the bottom instruction band for the keyboard tutorial. Tutorial progression
// and input routing remain in `MailStore` and `TutorialKeyRouter`; this file visualizes
// the current step and exposes only the user-requested skip action.

import SwiftUI

enum TutorialInteractionPolicy {
    static func allowsUnderlyingPointerInput(
        step: TutorialStepID,
        replyEditorVisible: Bool,
        composeEditorVisible: Bool,
        snoozePickerVisible: Bool
    ) -> Bool {
        switch step {
        case .sendReply:
            replyEditorVisible
        case .sendCompose:
            composeEditorVisible
        case .snooze:
            snoozePickerVisible
        default:
            false
        }
    }

    static func usesCompactTopBand(step: TutorialStepID) -> Bool {
        step == .sendReply || step == .sendCompose || step == .snooze
    }
}

/// Focused coach chrome for the interactive practice inbox. It floats above
/// the real app instead of turning the entire window edge into a heavy modal
/// strip; editor and picker steps retain the compact top placement required to
/// keep their controls clickable.
struct TutorialOverlayView: View {
    @Bindable var store: MailStore
    let allowsUnderlyingPointerInput: Bool
    let completionError: String?
    let onSkip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var progress: Double {
        let count = max(store.tutorialSteps.count - 1, 1)
        return min(Double(store.tutorialStepIndex) / Double(count), 1)
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {}
                .allowsHitTesting(!allowsUnderlyingPointerInput)
                .accessibilityHidden(true)

            if store.currentTutorialStep.id != .done {
                if TutorialInteractionPolicy.usesCompactTopBand(step: store.currentTutorialStep.id) {
                        VStack {
                            compactBand
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                        Spacer(minLength: 0)
                    }
                    .padding(.top, LayoutMetrics.titlebarHeight + 10)
                    .padding(.horizontal, 24)
                } else {
                    VStack {
                        Spacer(minLength: 0)
                        coachPanel
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }

            if let completionError {
                completionErrorCard(completionError)
                    .padding(28)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: .bottom)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: store.tutorialFlash)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: store.currentTutorialStep.id)
    }

    private var compactBand: some View {
        VStack(spacing: 11) {
            HStack(spacing: 14) {
                stepMarker

                if let display = store.currentTutorialStep.display {
                    OnboardingKeycap(
                        text: display,
                        compact: true,
                        emphasized: store.tutorialFlash
                    )
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(store.currentTutorialStep.label)
                        .mailTypography(12.5, .semibold)
                        .foregroundStyle(OnboardingVisualStyle.inkText)
                        .lineLimit(2)
                }

                Spacer(minLength: 12)

                Button("Skip") { onSkip() }
                    .buttonStyle(MailButtonStyle(.action))
                    .mailTypography(10.5, .medium)
                    .foregroundStyle(OnboardingVisualStyle.inkSecondary)
            }

            segmentedProgress
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: 700)
        .background(OnboardingVisualStyle.ink.opacity(0.97), in: RoundedRectangle(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17)
                .stroke(OnboardingVisualStyle.inkHairline, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.3), radius: 20, y: 9)
        .allowsHitTesting(true)
        .accessibilityIdentifier("tutorial-compact-coach")
    }

    private var coachPanel: some View {
        VStack(spacing: 15) {
            HStack(spacing: 17) {
                stepMarker

                if let display = store.currentTutorialStep.display {
                    OnboardingKeycap(
                        text: display,
                        emphasized: store.tutorialFlash
                    )
                    .shadow(
                        color: Color.white.opacity(store.tutorialFlash ? 0.32 : 0),
                        radius: 14
                    )
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(store.currentTutorialStep.label)
                        .mailTypography(15, .semibold)
                        .foregroundStyle(OnboardingVisualStyle.inkText)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 16)

                Button("Skip tutorial") { onSkip() }
                    .buttonStyle(MailButtonStyle(.action))
                    .mailTypography(10.5, .medium)
                    .foregroundStyle(OnboardingVisualStyle.inkSecondary)
            }

            segmentedProgress
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 17)
        .frame(maxWidth: 780)
        .background(OnboardingVisualStyle.ink.opacity(0.97), in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .stroke(OnboardingVisualStyle.inkHairline, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.32), radius: 24, y: 10)
        .allowsHitTesting(true)
        .accessibilityIdentifier("tutorial-coach")
    }

    private var stepMarker: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("PRACTICE")
                .mailTypography(8, .bold)
                .tracking(1.15)
                .foregroundStyle(OnboardingVisualStyle.inkMuted)
            Text("\(store.tutorialStepIndex + 1) / \(store.tutorialSteps.count)")
                .font(AppTypography.mono(10, .semibold))
                .foregroundStyle(OnboardingVisualStyle.inkSecondary)
        }
        .frame(width: 58, alignment: .leading)
    }

    private var segmentedProgress: some View {
        HStack(spacing: 4) {
            ForEach(Array(store.tutorialSteps.indices), id: \.self) { index in
                Capsule()
                    .fill(
                        index <= store.tutorialStepIndex
                            ? Color.white.opacity(0.72)
                            : Color.white.opacity(0.11)
                    )
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tutorial progress")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private func completionErrorCard(_ message: String) -> some View {
        VStack(spacing: 13) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(AppPalette.textSecondary)

            Text("Setup wasn’t saved")
                .mailTypography(15, .semibold)
                .foregroundStyle(AppPalette.textPrimary)

            Text(message)
                .mailTypography(12)
                .foregroundStyle(AppPalette.textMuted)
                .multilineTextAlignment(.center)

            Button("Try Again", action: onSkip)
                .buttonStyle(OnboardingPrimaryButtonStyle())
        }
        .padding(22)
        .frame(maxWidth: 360)
        .background(
            reduceTransparency
                ? AnyShapeStyle(AppPalette.bgSurface)
                : AnyShapeStyle(.regularMaterial),
            in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(AppPalette.border, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.24), radius: 20, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tutorial-completion-error")
        .accessibilityAnnouncement(message)
    }
}
