// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ContentView {
    var documentPrefetchKey: String {
        return [
            auth.activeAccountID ?? "none",
            store.mailbox.id,
            ui.appearance.rawValue,
            ui.useDarkMessageBackgrounds ? "dark-messages" : "light-messages",
            ui.loadRemoteImages ? "remote" : "blocked",
            colorScheme == .dark ? "dark" : "light",
            store.threadListProjection.leadingPrefetchIdentity,
        ].joined(separator: ":")
    }

    @ViewBuilder
    var pickerOverlays: some View {
        if ui.showSnoozePicker
            && (!store.isTutorialMode || store.currentTutorialStep.id == .snooze),
           let threadID = store.openedThreadID ?? store.selectedThreadID {
            SnoozePickerView(
                store: store,
                onPick: { timestamp in
                    AppSignposts.actionOptimisticBegan()
                    defer { Task { @MainActor in AppSignposts.actionOptimisticCommitted() } }
                    ui.showSnoozePicker = false
                    if ui.overlay == .zen {
                        store.zenSnooze(until: timestamp)
                    } else {
                        store.snoozeThread(id: threadID, until: timestamp)
                    }
                },
                onClose: { ui.showSnoozePicker = false }
            )
        }

        if ui.showFollowUpPicker && !store.isTutorialMode,
           let threadID = store.openedThreadID ?? store.selectedThreadID {
            SnoozePickerView(
                store: store,
                onPick: { timestamp in
                    ui.showFollowUpPicker = false
                    _ = store.setFollowUpReminder(threadID: threadID, dueAt: timestamp)
                },
                onClose: { ui.showFollowUpPicker = false },
                prompt: "Follow up if no reply by…"
            )
        }

        if ui.showLabelPicker && !store.isTutorialMode,
           let threadID = store.openedThreadID ?? store.selectedThreadID {
            LabelPickerView(
                store: store,
                threadID: threadID,
                onClose: { ui.showLabelPicker = false }
            )
        }
    }

    func handleOverlayChange(_ overlay: AppUI.Overlay) {
        pendingMailboxShortcutUntil = nil
        // Drop focus from the now-hidden compose editor so stray keys aren't
        // typed into it while it's mounted but invisible.
        guard overlay != .compose else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    func handleOnboardingExit(_ exit: OnboardingExit, choices: [String: String]) {
        pendingOnboardingChoices = choices
        #if SWIFTMAIL_ONBOARDING_HARNESS
        if isOnboardingHarness {
            hasCompletedHarnessOnboarding = true
        }
        #endif
        switch exit {
        case .startTutorial:
            ui.overlay = .none
            ui.showAccountMenu = false
            ui.showSnoozePicker = false
            ui.showFollowUpPicker = false
            ui.showLabelPicker = false
            ui.activeCategory = CategoryMapper.priorityCategory
            store.startTutorial()
        case .skipTutorial:
            resolveTutorialCompletion()
        }
    }

    // Keep the tutorial mounted until its local choices are durable.
    func resolveTutorialCompletion() {
        guard !completingTutorial else { return }
        tutorialCompletionError = nil
        store.cancelTutorialPendingTransitions()
        #if SWIFTMAIL_ONBOARDING_HARNESS
        if isOnboardingHarness {
            pendingOnboardingChoices = [:]
            ui.closeOverlay()
            ui.showSnoozePicker = false
            store.finishTutorial(reloadMailbox: false)
            Task { @MainActor in
                await store.load(force: true)
                await store.prefetchMessages(for: store.threads)
            }
            return
        }
        #endif
        completingTutorial = true
        Task { @MainActor in
            defer { completingTutorial = false }
            let choices = pendingOnboardingChoices
            do {
                try await settings.finishOnboarding(choices: choices)
            } catch {
                tutorialCompletionError = "Couldn’t save your preferences. Please try again."
                return
            }
            pendingOnboardingChoices = [:]
            ui.closeOverlay()
            ui.showSnoozePicker = false
            store.finishTutorial(reloadMailbox: false)
        }
    }

    func applyAppearance() {
        NSApp.appearance = ui.appearance.nsAppearance
    }

    func refreshWindowFullScreenState(from notification: Notification? = nil) {
        let window = notification?.object as? NSWindow ?? NSApp.mainWindow ?? NSApp.keyWindow
        guard let window else { return }
        isWindowFullScreen = window.styleMask.contains(.fullScreen)
    }
}
