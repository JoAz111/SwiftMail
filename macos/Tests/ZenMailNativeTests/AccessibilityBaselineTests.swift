// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Accessibility Baseline Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Launch accessibility baseline")
struct AccessibilityBaselineTests {
    @Test func compositeMailRowsExposeIdentityStateAndTriageActions() throws {
        let source = try viewSource("ThreadListView.swift")

        for contract in [
            ".accessibilityElement(children: .ignore)",
            ".accessibilityLabel(",
            ".accessibilityValue(presentation.accessibilityValue)",
            ".accessibilityIdentifier(\"thread-row.\\(thread.id)\")",
            ".accessibilityAddTraits(\n                isBulkSelected || (!input.hasBulkSelection && input.isSelected) ? .isSelected : []\n            )",
            ".accessibilityHint(input.hasBulkSelection ? \"Toggles selection\" : \"Opens conversation\")",
            ".accessibilityFocused(accessibilityFocus, equals: thread.id)",
            "accessibilityFocus: $accessibilityFocusedThreadID",
            "Button(\"Open\", action: onOpen)",
            "Button(\"Archive\")",
            "Button(thread.isUnread ? \"Mark Read\" : \"Mark Unread\")",
        ] {
            #expect(source.contains(contract))
        }
    }

    @Test func readingAndComposerControlsHaveStableSemantics() throws {
        let reading = try viewSource("ReadingPaneView.swift")
        let compose = try viewSource("Overlays.swift") + viewSource("ComposeChrome.swift")

        #expect(reading.contains(".accessibilityLabel(help)"))
        #expect(reading.contains(".accessibilityIdentifier(\"reading-action.\\(systemImage)\")"))
        #expect(compose.contains(".accessibilityIdentifier(\"compose.\\(placeholder.lowercased())\")"))
        #expect(compose.contains(".accessibilityIdentifier(\"compose.subject\")"))
    }

    @Test func readingToolbarShortcutHintsDisappearAtomicallyWhenWidthIsConstrained() throws {
        let reading = try viewSource("ReadingPaneView.swift")
        let bodyStart = try #require(reading.range(of: "var body: some View"))
        let toolbarStart = try #require(reading.range(of: "private struct ToolbarIcon: View"))
        let starStart = try #require(
            reading.range(
                of: "private struct StarToolbarIcon: View",
                range: toolbarStart.upperBound..<reading.endIndex
            )
        )
        let summaryStart = try #require(
            reading.range(
                of: "private struct ToolbarSummaryControl: View",
                range: starStart.upperBound..<reading.endIndex
            )
        )
        let readingPane = reading[bodyStart.lowerBound..<toolbarStart.lowerBound]
        let toolbar = reading[toolbarStart.lowerBound..<starStart.lowerBound]
        let star = reading[starStart.lowerBound..<summaryStart.lowerBound]

        // The whole action strip chooses between two complete layouts. No
        // individual control may hide its hint independently and leave a
        // mixed, partially hinted toolbar.
        #expect(readingPane.contains("ViewThatFits(in: .horizontal)"))
        #expect(readingPane.contains(
            "toolbarActions(for: thread, showsShortcutHints: true)"
        ))
        #expect(readingPane.contains(
            "toolbarActions(for: thread, showsShortcutHints: false)"
        ))
        #expect(toolbar.contains("if showsShortcutHint, !key.isEmpty"))
        #expect(!toolbar.contains("ViewThatFits"))
        #expect(star.contains("if showsShortcutHint"))
        #expect(!star.contains("ViewThatFits"))
    }

    @Test func reduceMotionDisablesConfettiAndOdometerMovement() throws {
        #expect(MotionPolicy.allowsDecorativeMotion(reduceMotion: false))
        #expect(!MotionPolicy.allowsDecorativeMotion(reduceMotion: true))

        let inboxZero = try viewSource("InboxZeroView.swift")
        let overlays = try viewSource("Overlays.swift")
        #expect(inboxZero.contains("celebrate && decorativeMotionAllowed"))
        #expect(!DecorativeMotion.isAllowed(
            reduceMotion: true,
            scenePhase: .active,
            conditions: DecorativeMotionConditions(
                isLowPowerModeEnabled: false,
                thermalState: .nominal,
                isApplicationVisible: true
            )
        ))
        #expect(overlays.contains("MotionPolicy.allowsDecorativeMotion(reduceMotion: reduceMotion)"))
    }

    @Test func replyMotionHonorsReduceMotion() throws {
        let reading = try viewSource("ReadingPaneView.swift")

        #expect(reading.contains(#"@Environment(\.accessibilityReduceMotion) private var reduceMotion"#))
        #expect(reading.contains(".opacity(isVisible ? 1 : 0)"))
        #expect(reading.contains(".allowsHitTesting(isVisible)"))
        #expect(reading.contains(".animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isVisible)"))
        #expect(!reading.contains(".offset(y: isVisible ? 0 : 520)"))
        #expect(!reading.contains(".shadow(color: .black.opacity(0.28), radius: 30, y: 14)"))
    }

    @Test func systemAccessibilityPreferencesControlEveryPersistentEffect() throws {
        let content = try viewSource("ContentView.swift")
        let tutorial = try viewSource("TutorialOverlayView.swift")
        let sidebarGlass = try viewSource("SidebarGlassView.swift")

        // Vestibular and transparency settings are user intent. Decorative
        // movement and behind-window material must never override that intent.
        #expect(content.contains(#"@Environment(\.accessibilityReduceMotion)"#))
        #expect(content.contains("reduceMotion ? nil : .easeInOut"))
        #expect(tutorial.contains(#"@Environment(\.accessibilityReduceMotion)"#))
        #expect(tutorial.contains("reduceMotion ? .identity"))
        #expect(sidebarGlass.contains(#"@Environment(\.accessibilityReduceTransparency)"#))
        #expect(sidebarGlass.contains("if reduceTransparency"))
    }

    @Test func customControlsExposeNamesRolesAndSelectionState() throws {
        let settings = try viewSource("SettingsView.swift")
        let compose = try viewSource("ComposeChrome.swift") + viewSource("Overlays.swift")
        let sidebar = try viewSource("SidebarView.swift")
        let labels = try viewSource("LabelPickerView.swift")
        let snooze = try viewSource("SnoozePickerView.swift")

        // These controls were visually understandable but mouse- or
        // icon-dependent. VoiceOver and Full Keyboard Access need the same
        // name, role, and current state that sighted pointer users receive.
        #expect(settings.contains("Button { ui.appearance = scheme }"))
        #expect(settings.contains(".accessibilityAddTraits(isSelected ? .isSelected : [])"))
        #expect(compose.contains(".accessibilityLabel(\"Message body\")"))
        #expect(compose.contains(".accessibilityLabel(\"Link URL\")"))
        #expect(compose.contains(".accessibilityValue(selectedLabel)"))
        #expect(compose.contains("fmtButton(\"bold\", label: \"Bold\""))
        #expect(compose.contains("iconButton(\"trash\", label: \"Discard draft\""))
        #expect(compose.contains(".accessibilityAddTraits(index == selectedSuggestionIndex ? .isSelected : [])"))
        #expect(sidebar.contains(".accessibilityAddTraits(.isHeader)"))
        #expect(sidebar.contains(".accessibilityValue(unreadAccessibilityValue)"))
        #expect(sidebar.contains(".accessibilityAddTraits(isActive ? .isSelected : [])"))
        #expect(sidebar.contains(".accessibilityLabel(\"Account menu\")"))
        #expect(labels.contains(".accessibilityValue(applied ? \"Applied\" : \"Not applied\")"))
        #expect(snooze.contains(".accessibilityAddTraits(isSelected ? .isSelected : [])"))
    }

    @Test func modalSurfacesConstrainNavigationAndSupportEscapeWhenDismissible() throws {
        let overlays = try viewSource("Overlays.swift")
        let labels = try viewSource("LabelPickerView.swift")
        let snooze = try viewSource("SnoozePickerView.swift")
        let settings = try viewSource("SettingsView.swift")

        #expect(overlays.contains(".accessibilityAddTraits(.isModal)"))
        #expect(overlays.contains(".accessibilityAction(.escape, onClose)"))
        #expect(labels.contains(".accessibilityAddTraits(.isModal)"))
        #expect(labels.contains(".accessibilityAction(.escape, onClose)"))
        #expect(snooze.contains(".accessibilityAddTraits(.isModal)"))
        #expect(snooze.contains(".accessibilityAction(.escape, onClose)"))
        #expect(settings.contains(".accessibilityAddTraits(.isModal)"))
        #expect(settings.contains(".accessibilityAction(.escape) { ui.showSettings = false }"))
    }

    @Test func transientStatusAndErrorsUseNativeAssistiveAnnouncements() throws {
        let support = try supportSource("AccessibilitySupport.swift")
        let content = try viewSource("ContentView.swift")
        let signIn = try viewSource("SignInView.swift")
        let settings = try viewSource("SettingsView.swift")

        #expect(support.contains("AccessibilityNotification.Announcement"))
        #expect(support.contains("func accessibilityAnnouncement"))
        #expect(content.contains(
            "\"Message queued. Your message will send shortly. Undo available.\""
        ))
        #expect(signIn.contains(".accessibilityAnnouncement(auth.lastError)"))
        #expect(settings.contains(".accessibilityAnnouncement(message)"))
    }

    @Test func appOffersAZeroDiagnosticsAccessibilityContactPath() throws {
        let settings = try viewSource("SettingsView.swift")

        // A disabled user must be able to request an alternative or report a
        // barrier without generating diagnostics or disclosing a disability.
        #expect(settings.contains("Accessibility support"))
        #expect(settings.contains("subject=Accessibility%20request"))
    }

    @Test func emailBodiesAllowNativeMagnification() throws {
        let warmer = try supportSource("WebKitWarmer.swift")
        #expect(warmer.contains("webView.allowsMagnification = true"))
    }

    @Test func tutorialInputStepsExposeOnlyTheActiveEditorOrPicker() throws {
        let content = try viewSource("ContentView.swift")
        let reading = try viewSource("ReadingPaneView.swift")
        let compose = try viewSource("Overlays.swift")
        let tutorial = try viewSource("TutorialOverlayView.swift")

        #expect(content.contains(".disabled(!composeInteractionAllowed)"))
        #expect(content.contains(".allowsHitTesting(composeInteractionAllowed)"))
        #expect(content.contains("mailChromeDisabled: store.isTutorialMode"))
        #expect(content.contains("allowsUnderlyingPointerInput: tutorialAllowsUnderlyingPointerInput"))
        #expect(reading.contains(".accessibilityHidden(mailChromeDisabled)"))
        #expect(reading.contains(".disabled(!replyEditorEnabled || !inlineReplyOverlayVisible)"))
        #expect(reading.contains(".accessibilityHidden(!replyEditorEnabled || !inlineReplyOverlayVisible)"))
        #expect(reading.contains("renderedDocumentKey.threadID == documentRenderKey.threadID"))
        #expect(reading.contains("private func closeReplyCardForDiscard()"))
        #expect(compose.contains("if store.isTutorialMode"))
        #expect(compose.contains("store.tutorialCancelEditor()"))
        #expect(tutorial.contains("private var compactBand: some View"))
        #expect(tutorial.contains(".padding(.top, ZenMetrics.titlebarHeight + 10)"))
    }

    @Test func uiHarnessCoversKeyboardTriageAndReadingActionIdentifiers() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("UITests/ZenMailNativeUITests.swift"),
            encoding: .utf8
        )
        for contract in [
            "app.typeKey(\"j\"",
            "app.typeKey(\"k\"",
            "app.typeKey(\"e\"",
            "threadRow(\"html-quote-chain\")",
            "app.buttons[\"reading-action.arrowshape.turn.up.left\"]",
        ] {
            #expect(source.contains(contract))
        }
    }

    @Test func manualReleaseGateCoversEveryPrimarySurfaceAndSystemPreference() throws {
        let document = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("docs/release/voiceover-baseline.md"),
            encoding: .utf8
        )

        for contract in [
            "Sign-in and onboarding",
            "Mailbox, reading, and Zen Mode",
            "Compose, reply, labels, and snooze",
            "Settings",
            "Reduce Transparency",
            "Full Keyboard Access",
            "magnification",
            "Do not ship",
        ] {
            #expect(document.contains(contract))
        }
    }

    private func viewSource(_ filename: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views")
        return try String(contentsOf: root.appendingPathComponent(filename), encoding: .utf8)
    }

    private func supportSource(_ filename: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Support")
        return try String(contentsOf: root.appendingPathComponent(filename), encoding: .utf8)
    }
}
