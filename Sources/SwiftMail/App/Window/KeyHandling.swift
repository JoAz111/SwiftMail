// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

extension ContentView {
    func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            !ui.showOutbox && handle(event) ? nil : event
        }
    }

    /// True when the user is typing in a text field/editor (so we let keys pass through).
    private func isTextEditing() -> Bool {
        guard let r = NSApp.keyWindow?.firstResponder else { return false }
        return r is NSText || r is NSTextView
    }

    private func currentContext() -> KeyContext {
        if ui.showSettings { return .settings }
        if ui.showSnoozePicker || ui.showFollowUpPicker || ui.showLabelPicker || ui.showAccountMenu {
            return .textOverlay
        }
        switch ui.overlay {
        case .compose, .commandPalette: return .textOverlay
        case .zen: return .zen
        case .none:
            if store.isReplyCardVisible { return .replyCard }
            if store.openedThread != nil { return .reading }
            return .list
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let p = KeyPress(event: event)
        if launchStage == .onboarding {
            return handleOnboarding(p)
        }
        // A tutorial .passthrough (handleTutorial returns false) must
        // propagate straight to the focused control — it must NEVER fall
        // through into the main KeyRouter below, or e.g. Cmd+K would open
        // search mid-tutorial. Existing passthrough cases (typing, snooze
        // picker keys) are unaffected: they already propagated to the
        // focused control exactly as before.
        if store.isTutorialMode { return handleTutorial(p) }
        if ui.showAccountMenu {
            pendingMailboxShortcutUntil = nil
            if p.isEscape { ui.showAccountMenu = false }
            // Preserve system/application command keys, but keep unmodified
            // mailbox shortcuts from firing through the modal account menu.
            return !p.command
        }
        if ui.showsCalendar && !ui.showSettings {
            return handleCalendar(p, keyCode: event.keyCode)
        }
        let context = currentContext()
        if isTextEditing(), KeyRouter.defersToTextEditor(p, context: context) {
            pendingMailboxShortcutUntil = nil
            return false
        }
        if let deadline = pendingMailboxShortcutUntil {
            pendingMailboxShortcutUntil = nil
            if Date() <= deadline {
                guard KeyRouter.supportsMailboxShortcuts(in: context) else { return false }
                if p.isEscape { return true }
                if let action = KeyRouter.mailboxAction(afterPrefix: p) {
                    perform(action)
                    return true
                }
                if KeyRouter.consumesUnmappedMailboxKey(p) { return true }
            }
        }
        guard let action = KeyRouter.action(p, context: context) else { return false }
        if case .cycleCategory = action,
           (store.mailbox != .inbox || inboxCategoryTabs.count < 2) {
            return false
        }
        perform(action)
        return true
    }

    private func handleCalendar(_ p: KeyPress, keyCode: UInt16) -> Bool {
        if schedule.presenting {
            if p.isEscape { schedule.dismiss(); return true }
            return false
        }
        if p.isEscape && schedule.searching { schedule.searching = false; return true }
        switch KeyRouter.calendarAction(p, keyCode: keyCode, editing: isTextEditing() || schedule.searching) {
        case .settings: ui.presentSettings()
        case .sidebar: ui.sidebarVisible.toggle()
        case .refresh: schedule.refresh()
        case .search: schedule.searching = true
        case .today: schedule.today()
        case .mode(let mode): schedule.mode = mode
        case .create: schedule.create()
        case .step(let delta): schedule.step(delta)
        case nil: return false
        }
        return true
    }

    private func handleOnboarding(_ p: KeyPress) -> Bool {
        if p.command { return false }          // let ⌘Q / ⌘W etc. through
        if p.isReturn {
            if !onboarding.advance() {
                handleOnboardingExit(.startTutorial, choices: onboarding.choicePayload)
            }
            return true
        }
        if p.isEscape { onboarding.goBack(); return true }
        if p.isDown { onboarding.selectNextOption(); return true }
        if p.isUp { onboarding.selectPreviousOption(); return true }
        return true                             // swallow everything else
    }

    private func handleTutorial(_ p: KeyPress) -> Bool {
        let action = TutorialKeyRouter.action(
            for: p,
            step: store.currentTutorialStep.id,
            isTextEditing: isTextEditing(),
            isFlashing: store.tutorialFlash,
            snoozePickerOpen: ui.showSnoozePicker,
            editorOpen: store.replyMode != nil || ui.overlay == .compose
        )
        switch action {
        case .navigateDown:
            store.selectNext(); store.advanceTutorialStep()
        case .navigateUp:
            store.selectPrevious(); store.advanceTutorialStep()
        case .archive:
            store.archiveSelected()
        case .openReply:
            store.tutorialOpenReply()
        case .requestReplyAll:
            store.tutorialReplyAllRequested()
        case .openSnoozePicker:
            ui.showSnoozePicker = true
        case .openCompose:
            ui.overlay = .compose
            store.tutorialDidOpenCompose()
        case .enterZen:
            store.startZenSession()
            ui.overlay = .zen
            store.advanceTutorialStep(animated: false)
        case .closeSnoozePicker:
            ui.showSnoozePicker = false
        case .closeEditor:
            store.tutorialCancelEditor()
            if ui.overlay == .compose { ui.closeOverlay() }
        case .completeCloseReplyStep:
            if ui.overlay == .compose { ui.closeOverlay() }
            store.tutorialCloseReply()
        case .finishTutorial:
            resolveTutorialCompletion()
        case .swallow:
            break
        case .passthrough:
            return false
        }
        return true
    }

    private func perform(_ action: KeyAction) {
        let inZen = ui.overlay == .zen
        switch action {
        case .scrollReadingPane(let direction):
            ui.requestReadingScroll(direction)
        case .selectNext: moveSelection(forward: true)
        case .selectPrevious: moveSelection(forward: false)
        case .openSelected: openSelection()
        case .back: store.closeThread()
        case .archive: archiveSelection(inZen: inZen)
        case .snooze:
            if store.openedThread != nil || store.selectedThread != nil { ui.showSnoozePicker = true }
        case .markUnread: markUnread(inZen: inZen)
        case .toggleStarred: toggleStarred()
        case .labels:
            if store.openedThreadID ?? store.selectedThreadID != nil {
                ui.showLabelPicker = true
            }
        case .selectAccount(let index):
            guard auth.accounts.indices.contains(index) else { return }
            Task { await auth.switchAccount(to: auth.accounts[index]) }
        case .beginMailboxShortcut:
            pendingMailboxShortcutUntil = Date().addingTimeInterval(KeyRouter.mailboxShortcutInterval)
        case .selectMailbox(let mailbox):
            ui.closeOverlay()
            store.selectMailbox(mailbox)
        case .trash:
            _ = store.trashSelected()
        case .spam:
            _ = store.markSpamSelected()
        case .reply, .replyAll:
            // Open the thread before anchoring the reply editor.
            if inZen { ui.closeOverlay() }
            if store.openedThread == nil { store.openSelectedThread() }
            store.showReplyCard(mode: action == .reply ? .reply : .replyAll)
        case .forward:
            if store.beginForward() {
                if inZen { ui.closeOverlay() }
                ui.overlay = .compose
            }
        case .compose:
            ui.toggle(.compose)
        case .undoSend:
            if let pending = store.pendingSends.last(where: \.canUndo) {
                undoPendingSend(presentationID: pending.id)
            }
        case .commandPalette: ui.toggle(.commandPalette)
        case .zen:
            if inZen {
                ui.closeOverlay()
            } else if store.startZenSession() {
                ui.overlay = .zen
            }
        case .toggleSidebar: ui.sidebarVisible.toggle()
        case .toggleSettings:
            if ui.showSettings {
                ui.showSettings = false
            } else {
                ui.presentSettings()
            }
        case .closeOverlay: closeTopOverlay()
        case .closeReplyCard: store.hideReplyCard()
        case .cycleCategory(let d):
            ui.cycleCategory(d, among: inboxCategoryTabs)
            reconcileCategoryNavigation()
        }
    }

    func reconcileCategoryNavigation() {
        if let openedThreadID = store.openedThreadID {
            if navigableThreads.contains(where: { $0.id == openedThreadID }) {
                store.selectedThreadID = openedThreadID
            } else if let first = navigableThreads.first {
                store.open(first)
            } else {
                store.closeThread()
                store.reconcileSelection(among: [])
            }
        } else {
            store.reconcileSelection(among: navigableThreads)
        }
    }

    func undoPendingSend(presentationID: UUID) {
        Task { @MainActor in
            if case .cancelled = await store.undoPendingSend(
                presentationID: presentationID
            ) {
                ui.overlay = .compose
            }
        }
    }

    private func moveSelection(forward: Bool) {
        AppSignposts.navSelectBegan()
        defer { Task { @MainActor in AppSignposts.navSelectPublished() } }
        if ui.overlay == .zen {
            if forward { store.zenSkipNext() } else { store.zenGoBack() }
        } else if currentContext() == .reading {
            if forward { store.openNextThread(in: navigableThreads) }
            else { store.openPreviousThread(in: navigableThreads) }
        } else {
            if forward { store.selectNext(in: navigableThreads) }
            else { store.selectPrevious(in: navigableThreads) }
        }
    }

    private func openSelection() {
        if store.mailbox == .drafts,
           let threadID = store.selectedThreadID {
            Task {
                if await store.beginDraft(threadID: threadID) {
                    ui.overlay = .compose
                }
            }
        } else {
            store.openSelectedThread()
        }
    }

    private func archiveSelection(inZen: Bool) {
        guard store.allowsInboxTriage else { return }
        AppSignposts.actionOptimisticBegan()
        if inZen {
            store.zenArchive()
        } else if currentContext() == .list, store.hasBulkSelection {
            store.archiveBulkSelection()
        } else if let threadID = store.openedThreadID {
            store.archiveThread(id: threadID)
        } else {
            store.archiveSelected()
        }
        Task { @MainActor in AppSignposts.actionOptimisticCommitted() }
    }

    private func markUnread(inZen: Bool) {
        if inZen {
            store.zenMarkUnreadAndSkip()
        } else if let threadID = store.openedThreadID ?? store.selectedThreadID {
            _ = store.markThreadUnread(id: threadID)
        } else { return }
    }

    private func toggleStarred() {
        if let threadID = store.openedThreadID ?? store.selectedThreadID {
            AppSignposts.actionOptimisticBegan()
            _ = store.toggleStarred(threadID: threadID)
            Task { @MainActor in AppSignposts.actionOptimisticCommitted() }
        }
    }

    private func closeTopOverlay() {
        if ui.showSnoozePicker {
            ui.showSnoozePicker = false
        } else if ui.showFollowUpPicker {
            ui.showFollowUpPicker = false
        } else if ui.showLabelPicker {
            ui.showLabelPicker = false
        } else if ui.showAccountMenu {
            ui.showAccountMenu = false
        } else {
            ui.closeOverlay()
        }
    }
}
