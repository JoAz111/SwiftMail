// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ContentView {
    private var pendingSendReceipt: PendingSendPresentation? {
        for pending in store.pendingSendsOutsideOpenedThread.reversed() {
            let isPresentable = pending.phase == .scheduling || pending.phase == .undoable
            if isPresentable, !dismissedPendingSendReceiptIDs.contains(pending.id) {
                return pending
            }
        }
        return nil
    }

    @ViewBuilder
    var pendingSendReceiptOverlay: some View {
        if let pending = pendingSendReceipt {
            UndoSendReceipt(
                pending: pending,
                onUndo: { undoPendingSend(presentationID: pending.id) },
                onDismiss: {
                    dismissedPendingSendReceiptIDs.insert(pending.id)
                }
            )
            .id(pending.id)
            .padding(.trailing, 18)
            .padding(.bottom, 18)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .bottomTrailing
            )
        }
    }

    var isFloatingPickerPresented: Bool {
        ui.showSnoozePicker || ui.showFollowUpPicker || ui.showLabelPicker
    }

    var obscuresMailSurface: Bool {
        ui.showSettings || (ui.showsCalendar && schedule.presenting)
            || ui.showAccountMenu
            || isFloatingPickerPresented
            || ui.overlay == .compose
            || ui.overlay == .commandPalette
            || ui.overlay == .zen
    }

    var obscuresPrimaryOverlay: Bool {
        ui.showSettings
            || ui.showAccountMenu
            || isFloatingPickerPresented
    }

    var tutorialAllowsUnderlyingPointerInput: Bool {
        guard store.isTutorialMode else { return true }
        return TutorialInteractionPolicy.allowsUnderlyingPointerInput(
            step: store.currentTutorialStep.id,
            replyEditorVisible: store.isReplyCardVisible,
            composeEditorVisible: ui.overlay == .compose,
            snoozePickerVisible: ui.showSnoozePicker
        )
    }

    var composeInteractionAllowed: Bool {
        guard ui.overlay == .compose, !obscuresPrimaryOverlay else { return false }
        if store.isTutorialMode {
            return store.currentTutorialStep.id == .sendCompose
        }
        return auth.isSignedIn
    }

    private var listTitlebarLeadingInset: CGFloat {
        ZenTitlebarLayout.contentLeading(
            sidebarVisible: ui.sidebarVisible,
            isFullScreen: isWindowFullScreen,
            ordinaryInset: 16
        )
    }

    private var detailTitlebarLeadingInset: CGFloat {
        ZenTitlebarLayout.contentLeading(
            sidebarVisible: ui.sidebarVisible,
            isFullScreen: isWindowFullScreen,
            ordinaryInset: 24
        )
    }

    var sidebarToggleLeadingInset: CGFloat {
        ZenTitlebarLayout.sidebarToggleLeading(
            sidebarVisible: ui.sidebarVisible,
            isFullScreen: isWindowFullScreen
        )
    }

    @ViewBuilder
    var sidebar: some View {
        SidebarView(
            store: store,
            ui: ui,
            account: auth.activeAccount,
            schedule: schedule,
            auth: auth
        )
    }

    var workspace: some View {
        ZStack {
            mailSurface
                .opacity(ui.showsCalendar ? 0 : 1)
                .disabled(ui.showsCalendar)
                .allowsHitTesting(!ui.showsCalendar)
                .accessibilityHidden(ui.showsCalendar)
            if ui.showsCalendar {
                ScheduleView(schedule: schedule, auth: auth, leadingInset: listTitlebarLeadingInset)
                    .environment(\.scenePhase, scenePhase)
            }
        }
    }

    @ViewBuilder
    private var mailSurface: some View {
        CompactMailSurface(store: store, ui: ui, settings: settings, intelligence: intelligence,
                           listInset: listTitlebarLeadingInset, detailInset: detailTitlebarLeadingInset)
    }

    var launchStage: LaunchFlowStage {
        #if ZENMAIL_ONBOARDING_HARNESS
        let onboardingCompleted = isOnboardingHarness
            ? hasCompletedHarnessOnboarding
            : !settings.shouldShowOnboarding
        #else
        let onboardingCompleted = !settings.shouldShowOnboarding
        #endif
        return LaunchFlowStage.resolve(
            onboardingLoaded: settings.onboardingLoaded || AppLaunchEnvironment.isUITesting(),
            onboardingCompleted: onboardingCompleted,
            tutorialActive: store.isTutorialMode,
            signedIn: auth.isSignedIn
        )
    }

    /// Keyed on the engine-confirmed account: during a switch the startup
    /// reads (inbox, prefetch) must run against the account they display.
    var engineStartupKey: String {
        [
            auth.engineAccountID ?? "none",
            settings.shouldShowOnboarding ? "onboarding" : "onboarded",
        ].joined(separator: ":")
    }
}
