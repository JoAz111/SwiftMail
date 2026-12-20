// SPDX-License-Identifier: MIT

// Presents the first-run questionnaire and its non-interactive product preview.
// `OnboardingModel` owns progression and choices, while the parent persists results and
// decides whether to enter the tutorial; this file is limited to presentation and input.

import SwiftUI

/// How the user left the final onboarding step.
enum OnboardingExit: Equatable { case startTutorial, skipTutorial }

/// First-run setup presented as one composed desktop surface. The question and
/// changing motion vignette stay in fixed positions while a quiet bottom rule
/// is the single source of progress feedback.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    let account: Account?
    let onFinish: (OnboardingExit) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let layout = OnboardingLayout(size: geometry.size)

            ZStack {
                OnboardingBackdrop()

                setupColumns(layout: layout)
                    .frame(
                        width: layout.canvasSize.width,
                        height: layout.canvasSize.height
                    )
                    .background(AppPalette.bgPrimary)
                    .scaleEffect(layout.presentationScale)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        windowDragRegion
                    }
                    .overlay(alignment: .bottom) {
                        bottomProgress
                    }
            }
        }
        .accessibilityIdentifier("onboarding-questionnaire")
    }

    // MARK: - Shell

    private var windowDragRegion: some View {
        Color.clear
            .frame(height: LayoutMetrics.titlebarHeight)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
            .accessibilityHidden(true)
    }

    private var bottomProgress: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.white.opacity(0.18)
                    .blendMode(.difference)

                Color.white
                    .blendMode(.difference)
                    .frame(width: geometry.size.width * setupProgress)
            }
        }
        .frame(height: 2)
        .animation(
            reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.28),
            value: model.stepIndex
        )
        .accessibilityHidden(true)
    }

    private var setupProgress: CGFloat {
        CGFloat(model.stepIndex + 1) / CGFloat(max(model.steps.count, 1))
    }

    private func setupColumns(layout: OnboardingLayout) -> some View {
        HStack(alignment: .top, spacing: 0) {
            contentColumn(layout: layout)
                .frame(width: layout.showsVisual ? layout.contentWidth : nil)
                .frame(maxWidth: layout.showsVisual ? nil : .infinity)
                .frame(maxHeight: .infinity, alignment: .topLeading)

            if layout.showsVisual {
                visualPanel(layout: layout)
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Question

    private func contentColumn(layout: OnboardingLayout) -> some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 28)

                stepContent(compact: false)

                Spacer(minLength: 24)

                keyboardHint
            }
            .padding(.horizontal, layout.contentHorizontalPadding)
            .padding(.vertical, 30)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    stepContent(compact: true)
                    keyboardHint
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, layout.contentHorizontalPadding)
                .padding(.top, LayoutMetrics.titlebarHeight + 18)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func stepContent(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.currentStep.kicker.uppercased())
                .mailTypography(9.5, .bold)
                .tracking(1.35)
                .foregroundStyle(AppPalette.textMuted)

            Text(model.currentStep.title)
                .mailTypography(compact ? 27 : 31, .semibold)
                .tracking(-0.7)
                .foregroundStyle(AppPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, compact ? 8 : 12)
                .accessibilityAddTraits(.isHeader)

            Text(model.currentStep.subtitle)
                .mailTypography(13.5)
                .foregroundStyle(AppPalette.textSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, compact ? 8 : 12)

            Group {
                switch model.currentStep.id {
                case "welcome":
                    SetupConfirmation(email: account?.email)
                case "ready":
                    shortcutPreview
                default:
                    optionList(compact: compact)
                }
            }
            .padding(.top, compact ? 18 : 26)

            buttons
                .padding(.top, compact ? 18 : 26)
        }
        .id(model.currentStep.id)
        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(x: 14)))
        .animation(
            reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.28),
            value: model.stepIndex
        )
    }

    private func optionList(compact: Bool) -> some View {
        VStack(spacing: compact ? 7 : 9) {
            ForEach(Array(model.currentStep.options.enumerated()), id: \.element.id) { index, option in
                let isSelected = model.selectedOptionID(for: model.currentStep) == option.id
                Button {
                    model.select(optionID: option.id)
                } label: {
                    OptionRow(
                        index: index + 1,
                        option: option,
                        isSelected: isSelected,
                        compact: compact
                    )
                }
                .buttonStyle(MailButtonStyle(.action))
                .accessibilityLabel(option.title)
                .accessibilityHint(option.detail)
                .accessibilityValue(isSelected ? "Selected" : "")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var shortcutPreview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                ForEach(["J", "K", "E", "H", "R", "C", "Z"], id: \.self) { key in
                    OnboardingKeycap(text: key, compact: true)
                }
            }

            Label("Fake mail only — your real inbox stays untouched", systemImage: "checkmark.shield")
                .mailTypography(10.5, .medium)
                .foregroundStyle(AppPalette.textMuted)
        }
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if !model.isFirstStep {
                    Button("Back") { model.goBack() }
                        .buttonStyle(OnboardingSecondaryButtonStyle())
                }

                Button(model.currentStep.primaryAction) { primaryAction() }
                    .buttonStyle(OnboardingPrimaryButtonStyle())

                Spacer()
            }

            if model.isLastStep {
                Button("Skip tutorial") { onFinish(.skipTutorial) }
                    .buttonStyle(MailButtonStyle(.action))
                    .mailTypography(11, .medium)
                    .foregroundStyle(AppPalette.textMuted)
            }
        }
    }

    private var keyboardHint: some View {
        HStack(spacing: 7) {
            Text("↑↓")
                .font(AppTypography.mono(9.5, .semibold))
            Text("choose")
            Text("·")
            Text("↵")
                .font(AppTypography.mono(9.5, .semibold))
            Text("continue")
        }
        .mailTypography(9.5, .medium)
        .foregroundStyle(AppPalette.textMuted)
    }

    /// Enter / primary click. Exposed so ContentView's key monitor can
    /// trigger the same path.
    func primaryAction() {
        if !model.advance() {
            onFinish(.startTutorial)
        }
    }

    // MARK: - Product stage

    private func visualPanel(layout: OnboardingLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: layout.compactHeight ? 7 : 10) {
                Text(stageEyebrow)
                    .mailTypography(9, .bold)
                    .tracking(1.35)
                    .foregroundStyle(OnboardingVisualStyle.inkMuted)

                Text(stageTitle)
                    .mailTypography(layout.compactHeight ? 21 : 25, .semibold)
                    .tracking(-0.45)
                    .foregroundStyle(OnboardingVisualStyle.inkText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(stageDetail)
                    .mailTypography(layout.compactHeight ? 11 : 12)
                    .foregroundStyle(OnboardingVisualStyle.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: layout.compactHeight ? 14 : 26)

            OnboardingMotionView(
                stepID: model.currentStep.id,
                compact: layout.compactHeight
            )
            .frame(maxWidth: .infinity)
            .frame(height: layout.motionHeight)
            .id(model.currentStep.id)
            .transition(
                reduceMotion
                    ? .identity
                    : .opacity.combined(with: .scale(scale: 0.97))
            )
        }
        .padding(.horizontal, layout.visualPadding)
        .padding(.top, max(layout.visualPadding, LayoutMetrics.titlebarHeight + 18))
        .padding(.bottom, layout.visualPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(OnboardingVisualStyle.ink)
    }

    private var stageEyebrow: String {
        switch model.currentStep.id {
        case "welcome": "PRIVATE FIRST"
        case "goal": "ONE WORKFLOW"
        case "workflow": "STAY IN MOTION"
        case "ai": "ON-DEVICE AI"
        case "ready": "LEARN BY DOING"
        default: "SWIFTMAIL"
        }
    }

    private var stageTitle: String {
        switch model.currentStep.id {
        case "welcome": "Explore SwiftMail before opening your inbox."
        case "goal": "SwiftMail adapts around the outcome you want first."
        case "workflow": "Every common action is one key away."
        case "ai": "Smarter organization, only if you want it."
        case "ready": "A safe practice inbox makes the shortcuts stick."
        default: "Email, finally under control."
        }
    }

    private var stageDetail: String {
        switch model.currentStep.id {
        case "welcome": "Gmail is connected. You’ll start with sample mail, so setup won’t change anything in your inbox."
        case "goal": "Start with a sensible default, then shape every detail later in Settings."
        case "workflow": "Keyboard and pointer controls coexist, so speed never costs discoverability."
        case "ai": "SwiftMail can categorize incoming mail and create thread summaries on this Mac. Turn either feature off anytime."
        case "ready": "Two minutes, a handful of fake messages, and no risk to your actual email."
        default: ""
        }
    }
}
