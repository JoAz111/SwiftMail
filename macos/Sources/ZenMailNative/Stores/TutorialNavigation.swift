// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    var currentTutorialStep: TutorialStep {
        tutorialSteps[min(tutorialStepIndex, tutorialSteps.count - 1)]
    }

    @MainActor
    func startTutorial() {
        draftOpenToken &+= 1
        cancelTutorialPendingTransitions()
        tutorialFlash = false
        tutorialStepIndex = 0
        tutorialCompleted = false
        isTutorialMode = true
        mailbox = .inbox
        uiResetForTutorial()
        tutorialInbox = Self.initialTutorialThreads
        tutorialSnoozed = []
        tutorialSent = []
        tutorialMessages = Self.initialTutorialMessages
        completedTutorialSendSteps = []
        syncTutorialThreads()
        selectedThreadID = tutorialInbox.first?.id
    }

    @MainActor
    func finishTutorial(reloadMailbox: Bool = true) {
        draftOpenToken &+= 1
        cancelTutorialPendingTransitions()
        tutorialFlash = false
        tutorialCompleted = true
        isTutorialMode = false
        tutorialInbox = []
        tutorialSnoozed = []
        tutorialSent = []
        tutorialMessages = [:]
        completedTutorialSendSteps = []
        closeThread()
        // Snap back to the real inbox synchronously — using whatever is
        // already warm in threadCache — so the UI never shows tut-* threads
        // against the live backend while the forced reload below is in
        // flight (pressing E in that window would archive a "tut-..." id
        // for real). Also un-strands the user if they were left viewing
        // Snoozed/Sent inside the tutorial.
        mailbox = .inbox
        applyThreads(threadCache[mailbox.id] ?? [])
        if reloadMailbox {
            Task { @MainActor in await self.load(force: true) }
        }
    }

    private func uiResetForTutorial() {
        closeThread()
        hideReplyCard()
        justHitInboxZero = false
        zenMessages = []
        zenTotal = 0
        zenActioned = 0
    }

    /// Stop delayed tutorial work as soon as completion begins. Persistence
    /// may take longer than the reply-all/arrival delays; no stale task may
    /// mutate the walkthrough while the completion surface remains mounted.
    func cancelTutorialPendingTransitions() {
        tutorialAdvanceTask?.cancel()
        tutorialAdvanceTask = nil
        tutorialReplyAllTask?.cancel()
        tutorialReplyAllTask = nil
        tutorialFlash = false
    }

    func advanceTutorialStep(animated: Bool = true) {
        guard isTutorialMode, tutorialStepIndex < tutorialSteps.count - 1 else { return }
        tutorialAdvanceTask?.cancel()
        tutorialAdvanceTask = nil
        tutorialReplyAllTask?.cancel()
        tutorialReplyAllTask = nil
        if !animated {
            tutorialStepIndex += 1
            return
        }
        tutorialFlash = true
        tutorialAdvanceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            tutorialFlash = false
            tutorialStepIndex += 1
            tutorialAdvanceTask = nil
        }
    }

    /// Opens Sarah's reply editor and hands keyboard ownership to it in the
    /// same main-actor turn. Delaying the step change would swallow fast
    /// typing or Cmd+Enter while the overlay still described the R step.
    @MainActor
    func tutorialOpenReply() {
        guard isTutorialMode, currentTutorialStep.id == .reply else { return }
        mailbox = .inbox
        syncTutorialThreads()
        guard threads.contains(where: { $0.id == "tut-sarah" }) else { return }
        selectedThreadID = "tut-sarah"
        openSelectedThread()
        showReplyCard(mode: .reply)
        guard isReplyCardVisible else { return }
        advanceTutorialStep(animated: false)
    }

    /// Compose presentation is view-owned, but its input step must become
    /// current synchronously for the newly focused WebKit editor.
    func tutorialDidOpenCompose() {
        guard isTutorialMode, currentTutorialStep.id == .compose else { return }
        advanceTutorialStep(animated: false)
    }

    /// Escape is recoverable on both tutorial editors. Rewind to the opening
    /// instruction so R/C can reopen it instead of stranding the walkthrough
    /// on a send step with no editor.
    func tutorialCancelEditor() {
        guard isTutorialMode else {
            hideReplyCard()
            return
        }
        cancelTutorialPendingTransitions()
        switch currentTutorialStep.id {
        case .sendReply:
            hideReplyCard()
            tutorialStepIndex = max(0, tutorialStepIndex - 1)
        case .sendCompose:
            tutorialStepIndex = max(0, tutorialStepIndex - 1)
        default:
            hideReplyCard()
        }
    }

    func tutorialCloseReply() {
        hideReplyCard()
        if currentTutorialStep.id == .closeReply {
            tutorialSimulateSarahReply()
            advanceTutorialStep()
        } else if currentTutorialStep.id == .closeReplyAll {
            // Move to the arrival beat synchronously, then let one owned task
            // deliver Bill's message and advance to Snooze. The previous two
            // independent timers could resume out of order after a stalled
            // main actor and leave the walkthrough stranded on `.newEmail`.
            advanceTutorialStep(animated: false)
            tutorialAdvanceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled,
                      isTutorialMode,
                      currentTutorialStep.id == .newEmail
                else { return }
                tutorialAddIncomingEmail()
                tutorialStepIndex += 1
                tutorialAdvanceTask = nil
            }
        }
    }

    /// Enter pressed on the reply-all step. Mirrors the Svelte flow: surface
    /// Sarah's reply first, then open the reply-all card 500 ms later so the
    /// incoming message is visible before the editor covers it.
    func tutorialReplyAllRequested() {
        guard isTutorialMode,
              currentTutorialStep.id == .replyAll,
              tutorialReplyAllTask == nil
        else { return }
        tutorialSimulateSarahReply()
        tutorialReplyAllTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled,
                  isTutorialMode,
                  currentTutorialStep.id == .replyAll
            else {
                tutorialReplyAllTask = nil
                return
            }
            openSelectedThread()
            showReplyCard(mode: .replyAll)
            // The reply-all editor is now on screen; make Escape own the
            // close-reply-all step immediately instead of briefly treating it
            // as a cancellation of the preceding Enter instruction.
            tutorialReplyAllTask = nil
            advanceTutorialStep(animated: false)
        }
    }

    /// The final tutorial step shows a full-screen celebration inside Zen Mode
    /// (parity with the Svelte tutorial's zen-celebration handoff).
    var isTutorialCelebrating: Bool {
        isTutorialMode && currentTutorialStep.id == .done
    }

    func tutorialAddIncomingEmail() {
        guard !tutorialInbox.contains(where: { $0.id == Self.billThread.id }) else { return }
        tutorialInbox.insert(Self.billThread, at: 0)
        tutorialMessages[Self.billThread.id] = Self.initialTutorialMessages[Self.billThread.id]
        syncTutorialThreads()
        selectedThreadID = Self.billThread.id
    }

    func tutorialSimulateSarahReply() {
        guard var msgs = tutorialMessages["tut-sarah"],
              !msgs.contains(where: { $0.id == "msg-sarah-2" })
        else { return }
        msgs.append(Self.sarahReply)
        tutorialMessages["tut-sarah"] = msgs
        if openedThreadID == "tut-sarah" { openedMessages = msgs }
    }

    func syncTutorialThreads() {
        switch mailbox {
        case .snoozed:
            threads = tutorialSnoozed
        case .sent:
            threads = tutorialSent
        default:
            threads = tutorialInbox
        }
        if let selectedThreadID, threads.contains(where: { $0.id == selectedThreadID }) {
            return
        }
        selectedThreadID = threads.first?.id
    }

    func tutorialRemoveSelected(moveToSnoozed: Bool) {
        guard let selectedThreadID,
              let index = tutorialInbox.firstIndex(where: { $0.id == selectedThreadID })
        else { return }
        let removed = tutorialInbox.remove(at: index)
        if moveToSnoozed {
            tutorialSnoozed = [removed] + tutorialSnoozed
        }
        syncTutorialThreads()
        let nextIndex = min(index, threads.count - 1)
        self.selectedThreadID = threads[safe: nextIndex]?.id
        if openedThreadID == removed.id {
            openedThreadID = self.selectedThreadID
            openedMessages = self.selectedThreadID.flatMap { tutorialMessages[$0] } ?? []
        }
        hideReplyCard()
    }
}
