// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Onboarding Presentation Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Onboarding presentation contract")
struct OnboardingPresentationTests {
    @Test("The stock Mac window scales the full onboarding composition")
    func stockWindowPreservesTheExpandedDesignWithoutCompression() {
        // The normal 1080×712 window is tall enough for the preferred
        // two-column design, but not its 800-point authored canvas. Scale the
        // complete composition instead of collapsing its spacing or switching
        // to the visually different compact treatment.
        let stock = OnboardingLayout(size: CGSize(width: 1_080, height: 712))
        #expect(!stock.compactHeight)
        #expect(stock.showsVisual)
        #expect(abs(stock.presentationScale - 0.89) < 0.0001)
        #expect(abs(stock.canvasSize.height - 800) < 0.0001)

        let compact = OnboardingLayout(size: CGSize(width: 900, height: 680))
        #expect(compact.compactHeight)
        #expect(compact.presentationScale == 1)

        let roomy = OnboardingLayout(size: CGSize(width: 1_440, height: 870))
        #expect(!roomy.compactHeight)
        #expect(roomy.presentationScale == 1)
    }

    @Test("Every pre-inbox chapter belongs to one restrained visual system")
    func preInboxSurfacesShareTheComposedShell() throws {
        let signIn = try source("Views/SignInView.swift")
        let onboarding = try source("Views/OnboardingView.swift")
        let motion = try source("Views/OnboardingMotionView.swift")
        let figmaMotion = try source("Views/OnboardingFigmaMotionView.swift")
        let shared = try source("Views/OnboardingVisuals.swift")
        let app = try source("App/ZenMailNativeApp.swift")

        // The user should never fall back into a bare white utility screen as
        // authentication and setup hand off to one another.
        for surface in [signIn, onboarding] {
            #expect(surface.contains("OnboardingBackdrop()"))
        }
        #expect(signIn.contains("productStory"))
        #expect(signIn.contains("signInPanel"))
        #expect(signIn.contains("WindowDragGesture()"))
        #expect(onboarding.contains("visualPanel"))
        #expect(onboarding.contains("OnboardingMotionView("))
        #expect(onboarding.contains("bottomProgress"))
        #expect(onboarding.contains("windowDragRegion"))
        #expect(onboarding.contains("WindowDragGesture()"))
        #expect(!onboarding.contains("shellHeader"))
        // The bottom line is the only progress treatment. Reintroducing the
        // old rail would spend scarce width repeating the same information.
        #expect(!onboarding.contains("progressRail"))
        #expect(!onboarding.contains("OnboardingProgressRow"))
        #expect(!onboarding.contains("YOUR SETUP"))
        // Narrow or short first-run windows must recompose instead of keeping
        // the full desktop canvas offscreen and clipping essential controls.
        #expect(onboarding.contains("OnboardingLayout(size: geometry.size)"))
        #expect(onboarding.contains("ViewThatFits(in: .vertical)"))
        #expect(onboarding.contains("ScrollView"))
        #expect(onboarding.contains("showsVisual = size.width >= 1_020"))
        // Tall resizable windows must stretch both columns rather than
        // vertically centering each column at its ideal content height.
        #expect(onboarding.contains("HStack(alignment: .top, spacing: 0)"))
        #expect(onboarding.components(
            separatedBy: ".frame(maxHeight: .infinity, alignment: .topLeading)"
        ).count >= 3)
        #expect(app.contains("usesFirstRunWindowMinimum ? 900 : 1_080"))
        // A clean install should begin with the full authored onboarding
        // composition whenever the display can fit it. Use the display's
        // usable frame so the menu bar and Dock remain native, and leave the
        // window resizable after launch.
        #expect(app.contains(".defaultWindowPlacement { _, context in"))
        #expect(app.contains("context.defaultDisplay.visibleRect"))
        #expect(app.contains("visibleFrame.origin"))
        #expect(app.contains("size: visibleFrame.size"))
        // Internal performance budgets belong in engineering telemetry, not
        // in first-run product copy.
        #expect(!onboarding.contains("sub-100ms"))
        // First-run chrome floats over pane backgrounds. It must never return
        // as a blank titlebar row that pushes the composed surface downward.
        for surface in [signIn, onboarding] {
            #expect(surface.contains(".overlay(alignment: .top)"))
        }
        #expect(onboarding.contains(".overlay(alignment: .bottom)"))
        #expect(onboarding.contains("Color.white.opacity(0.18)"))
        #expect(onboarding.contains(".blendMode(.difference)"))

        // These chapters are the app at this point in the journey, not cards
        // floating inside it. Keep them attached to the complete window so a
        // large Mac display does not expose a decorative moat around the UI.
        for surface in [signIn, onboarding] {
            #expect(surface.contains(".frame(maxWidth: .infinity, maxHeight: .infinity)"))
        }
        #expect(!signIn.contains("maxWidth: 1_010"))
        #expect(!onboarding.contains("maxWidth: 1_220"))

        // Contrast is the accent. A future polish pass must not replace the
        // neutral system with an unrelated bright onboarding palette.
        #expect(shared.contains("hierarchy comes from"))
        #expect(shared.contains("static let ink"))
        #expect(!shared.contains("ZenPalette.accent"))

        // Each chapter gets its own native transcription of the authored
        // Figma loop rather than a generic placeholder or JSON runtime. All
        // five pause under accessibility or system energy pressure.
        #expect(motion.contains("OnboardingFigmaMotionView("))
        // Reduce Motion, scene phase, occlusion, Low Power Mode, and thermal
        // state are combined once by DecorativeMotionTests' gate.
        #expect(motion.contains("decorativeMotionAllowed"))
        #expect(!motion.contains("phaseAnimator"))
        #expect(!motion.contains("repeatForever"))
        #expect(OnboardingFigmaMotionView.frameInterval == 1.0 / 30.0)
        #expect(figmaMotion.contains("TimelineView(.animation("))
        #expect(figmaMotion.contains("FigmaWelcomeMotionScene"))
        #expect(figmaMotion.contains("FigmaGoalMotionScene"))
        #expect(figmaMotion.contains("FigmaWorkflowMotionScene"))
        #expect(figmaMotion.contains("FigmaAIMotionScene"))
        #expect(figmaMotion.contains("FigmaReadyMotionScene"))
        #expect(figmaMotion.contains("case .welcome, .goal:"))
        #expect(figmaMotion.contains("case .workflow, .ai, .ready:"))
        #expect(figmaMotion.contains("subdirectory: \"OnboardingMotion\""))
        #expect(!figmaMotion.contains("Try the flow. Keep Gmail untouched."))
        #expect(!figmaMotion.contains("Turn inbox noise into one chosen outcome."))
        #expect(!motion.contains("Lottie"))
        #expect(!onboarding.contains("MockAppPanel"))
        #expect(!shared.contains("OnboardingPreviewWindow"))
    }

    @Test("Tutorial coaching floats above mail and keeps feedback neutral")
    func tutorialUsesTheSharedCoachLanguage() throws {
        let tutorial = try source("Views/TutorialOverlayView.swift")
        let zenMode = try source("Views/Overlays.swift")

        // A bounded coach preserves the app as the thing being learned; the
        // old full-width strip visually replaced too much of the interface.
        #expect(tutorial.contains(".frame(maxWidth: 780)"))
        #expect(tutorial.contains("OnboardingKeycap("))
        #expect(tutorial.contains("tutorial-coach"))
        #expect(tutorial.contains("tutorial-compact-coach"))
        #expect(!tutorial.contains("flashGreen"))

        #expect(zenMode.contains("You know the flow."))
        #expect(!zenMode.contains("ZenMailBrand(tone: .onInk"))
    }

    @Test("The redesign preserves stable automation landmarks")
    func primarySurfacesKeepAccessibilityIdentity() throws {
        let signIn = try source("Views/SignInView.swift")
        let onboarding = try source("Views/OnboardingView.swift")

        #expect(signIn.contains("onboarding-google-sign-in"))
        #expect(onboarding.contains("onboarding-questionnaire"))
    }

    private func source(_ relativePath: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceRoot = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative")
        return try String(
            contentsOf: sourceRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
