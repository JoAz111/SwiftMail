// SPDX-License-Identifier: MIT

// Composes ZenMail's signed-out, onboarding, mailbox, reading, settings, and overlay
// surfaces and routes application-wide keyboard events among them. Feature state and
// backend work remain in the injected stores; this file owns top-level presentation and
// the single local AppKit key monitor.

import SwiftUI
import AppKit

struct ContentView: View {
    @Bindable var store: MailStore
    @Bindable var auth: AuthState
    @Bindable var settings: SettingsStore
    @Bindable var intelligence: IntelligenceStore
    let schedule: ScheduleStore
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var ui: AppUI
    let notifier: Notifier
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    @Environment(AvatarStore.self) private var avatars
    @State private var monitor: Any?
    @State private var pendingMailboxShortcutUntil: Date?
    @State private var onboarding = OnboardingModel()
    #if ZENMAIL_ONBOARDING_HARNESS
    @State private var hasCompletedHarnessOnboarding = false
    #endif
    @State private var pendingOnboardingChoices: [String: String] = [:]
    @State private var completingTutorial = false
    @State private var tutorialCompletionError: String?
    @State private var isWindowFullScreen = false
    @State private var dismissedPendingSendReceiptIDs = Set<UUID>()

    private var inboxCategoryTabs: [String] {
        store.threadListProjection.tabs
    }

    #if ZENMAIL_ONBOARDING_HARNESS
    private var isOnboardingHarness: Bool {
        AppLaunchEnvironment.usesOnboardingHarness()
    }
    #endif

    private var navigableThreads: [MailThread] {
        store.threadListProjection.rows(
            mailbox: store.mailbox,
            activeCategory: ui.activeCategory
        ).threads
    }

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
    private var pendingSendReceiptOverlay: some View {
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

    private var isFloatingPickerPresented: Bool {
        ui.showSnoozePicker || ui.showFollowUpPicker || ui.showLabelPicker
    }

    private var obscuresMailSurface: Bool {
        ui.showSettings || (ui.showsCalendar && schedule.presenting)
            || ui.showAccountMenu
            || isFloatingPickerPresented
            || ui.overlay == .compose
            || ui.overlay == .commandPalette
            || ui.overlay == .zen
    }

    private var obscuresPrimaryOverlay: Bool {
        ui.showSettings
            || ui.showAccountMenu
            || isFloatingPickerPresented
    }

    private var tutorialAllowsUnderlyingPointerInput: Bool {
        guard store.isTutorialMode else { return true }
        return TutorialInteractionPolicy.allowsUnderlyingPointerInput(
            step: store.currentTutorialStep.id,
            replyEditorVisible: store.isReplyCardVisible,
            composeEditorVisible: ui.overlay == .compose,
            snoozePickerVisible: ui.showSnoozePicker
        )
    }

    private var composeInteractionAllowed: Bool {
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

    private var sidebarToggleLeadingInset: CGFloat {
        ZenTitlebarLayout.sidebarToggleLeading(
            sidebarVisible: ui.sidebarVisible,
            isFullScreen: isWindowFullScreen
        )
    }

    @ViewBuilder
    private var sidebar: some View {
        SidebarView(
            store: store,
            ui: ui,
            account: auth.activeAccount,
            schedule: schedule,
            auth: auth
        )
    }

    private var workspace: some View {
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

    private var launchStage: LaunchFlowStage {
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
    private var engineStartupKey: String {
        [
            auth.engineAccountID ?? "none",
            settings.shouldShowOnboarding ? "onboarding" : "onboarded",
        ].joined(separator: ":")
    }

    var body: some View {
        ZStack {
            if launchStage == .resolvingOnboarding {
                ZStack {
                    OnboardingBackdrop()
                    ZenMailBrand(tone: .standard)
                        .opacity(0.72)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if launchStage == .onboarding {
                OnboardingView(model: onboarding, account: auth.activeAccount) { exit in
                    handleOnboardingExit(exit, choices: onboarding.choicePayload)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if launchStage == .gmailConnection {
                SignInView(auth: auth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if !auth.reauthAccounts.isEmpty {
                        ReauthBanner(accounts: auth.reauthAccounts, message: auth.reauthError) { account in
                            Task { await auth.reconnect(account: account) }
                        }
                        .padding(.top, ZenMetrics.titlebarHeight)
                        .background(ZenPalette.bgSurface)
                        .disabled(store.isTutorialMode)
                        .accessibilityHidden(store.isTutorialMode)
                    }

                    MailWindowSplit(showsSidebar: $ui.sidebarVisible) {
                        sidebar
                            .environment(avatars)
                            .environment(\.colorScheme, colorScheme)
                            .environment(\.decorativeMotionAllowed, motionAllowed)
                            .disabled(store.isTutorialMode || obscuresMailSurface)
                            .allowsHitTesting(!store.isTutorialMode)
                            .accessibilityHidden(store.isTutorialMode)
                    } detail: {
                        workspace
                            .environment(avatars)
                            .environment(\.colorScheme, colorScheme)
                            .environment(\.decorativeMotionAllowed, motionAllowed)
                            .disabled(obscuresMailSurface)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .overlay(alignment: .topLeading) {
                    SidebarToggleButton(isSidebarVisible: Binding(
                        get: { ui.sidebarVisible },
                        set: { ui.sidebarVisible = $0 }
                    ))
                        .padding(.leading, sidebarToggleLeadingInset)
                        .padding(.top, ZenMetrics.titlebarTopInset)
                        .disabled(store.isTutorialMode)
                        .allowsHitTesting(!store.isTutorialMode)
                        .accessibilityHidden(store.isTutorialMode)
                }
                .disabled(obscuresMailSurface)
                .allowsHitTesting(!obscuresMailSurface)
                .accessibilityHidden(obscuresMailSurface)

                // Command palette / Zen are cheap native views — created on demand.
                if ui.overlay == .commandPalette {
                    CommandPaletteView(store: store, ui: ui, auth: auth)
                        .disabled(obscuresPrimaryOverlay)
                        .accessibilityHidden(obscuresPrimaryOverlay)
                } else if ui.overlay == .zen {
                    ZenModeView(store: store, ui: ui)
                        .disabled(obscuresPrimaryOverlay)
                        .accessibilityHidden(obscuresPrimaryOverlay)
                }

                // Compose stays mounted so its rich-text WKWebView stays warm —
                // shown/hidden instead of created/destroyed (instant reopen).
                ComposeView(store: store, ui: ui, settings: settings)
                    .opacity(ui.overlay == .compose ? 1 : 0)
                    // The editor stays mounted to keep WebKit warm, but a
                    // hidden Send button must not retain Cmd-Return and race
                    // the visible reply editor.
                    .disabled(!composeInteractionAllowed)
                    .allowsHitTesting(composeInteractionAllowed)
                    .accessibilityHidden(!composeInteractionAllowed)

                pickerOverlays

                if ui.showsCalendar && schedule.presenting {
                    ScheduleEventPanel(schedule: schedule, accounts: auth.accounts)
                }

                if ui.showAccountMenu && !store.isTutorialMode {
                    ZStack(alignment: .bottomLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .ignoresSafeArea()
                            .onTapGesture { ui.showAccountMenu = false }
                        AccountDropdown(auth: auth, ui: ui)
                            .padding(.leading, 8)
                            .padding(.bottom, 56)
                    }
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { ui.showAccountMenu = false }
                }

                if ui.showSettings {
                    SettingsView(
                        ui: ui,
                        settings: settings,
                        auth: auth,
                        initialSection: SettingsSection(rawValue: ui.settingsInitialSectionID) ?? .general
                    )
                    .id("\(auth.activeAccountID ?? "none"):\(ui.settingsInitialSectionID)")
                }

                if store.isTutorialMode {
                    TutorialOverlayView(
                        store: store,
                        allowsUnderlyingPointerInput: tutorialAllowsUnderlyingPointerInput,
                        completionError: tutorialCompletionError
                    ) {
                        resolveTutorialCompletion()
                    }
                }

                pendingSendReceiptOverlay
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background {
            ForEach(store.pendingSends) { pending in
                Color.clear
                    .task(id: pending.executeAfter) {
                        guard pending.phase == .scheduling || pending.phase == .undoable
                        else { return }
                        let delay = max(0, pending.executeAfter.timeIntervalSinceNow)
                        if delay > 0 {
                            try? await Task.sleep(
                                nanoseconds: UInt64(delay * 1_000_000_000)
                            )
                        }
                        guard !Task.isCancelled else { return }
                        store.dismissPendingSend(presentationID: pending.id)
                    }
            }
        }
        .onAppear {
            applyAppearance()
            installMonitor()
            refreshWindowFullScreenState()
            Task { @MainActor in
                await Task.yield()
                WebKitWarmer.shared.prewarm()
            }
        }
        .alert("Couldn’t save your preferences", isPresented: Binding(
            get: { tutorialCompletionError != nil && !store.isTutorialMode },
            set: { if !$0 { tutorialCompletionError = nil } }
        )) {
            Button("Try Again") { resolveTutorialCompletion() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $ui.showOutbox) {
            if let account = auth.activeAccount {
                OutboxView(account: account, store: store, ui: ui).id(account.id)
            }
        }
        .onDisappear {
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            pendingMailboxShortcutUntil = nil
        }
        .task {
            for await notification in NotificationCenter.default.notifications(
                named: NSWindow.didEnterFullScreenNotification
            ) {
                refreshWindowFullScreenState(from: notification)
            }
        }
        .task {
            for await notification in NotificationCenter.default.notifications(
                named: NSWindow.didExitFullScreenNotification
            ) {
                refreshWindowFullScreenState(from: notification)
            }
        }
        .task(id: engineStartupKey) {
            guard auth.isSignedIn else { return }
            await settings.loadOnboarding()
            await settings.loadNotificationPreferences(accountIDs: auth.accounts.map(\.id))
            await settings.activateNotificationAccount(auth.activeAccountID)
            #if ZENMAIL_ONBOARDING_HARNESS
            guard !isOnboardingHarness else { return }
            #endif
            guard !settings.shouldShowOnboarding else { return }
            // Publish the durable local projection before any network work.
            // A warm launch must not wait for Gmail history before showing the
            // inbox; the engine sync below reconciles it in the background.
            await store.load(localOnly: true)
            Task { @MainActor in
                await auth.startEngineIfSignedIn()
                await store.prefetchMessages(for: store.threads)
                await store.prefetchMailboxes()
            }
            ZenSignposts.launchInteractive()
            #if !ZENMAIL_WINDOW_SAMPLE
            if !AppLaunchEnvironment.isUITesting() {
                // Never gate the inbox on the notification-center daemon or,
                // on first run, on the user answering its prompt.
                Task { @MainActor in
                    _ = await notifier.primeAuthorization()
                }
            }
            #endif
            #if DEBUG || ZENMAIL_BENCH
            if let plan = ZenBenchPlan.parse() {
                Task { @MainActor in
                    await ZenBenchRunner(plan: plan, store: store, threads: { navigableThreads }).run()
                }
            }
            #endif
            Task { @MainActor in
                await settings.loadIdentities()
                await settings.loadGeneral()
                await settings.loadAI()
            }
        }
        .task(id: documentPrefetchKey) {
            guard auth.isSignedIn,
                  !store.threads.isEmpty
            else { return }
            let candidates = Array(store.threads.prefix(24))
            await store.prefetchMessages(for: candidates)
            guard !Task.isCancelled else { return }
            await store.prefetchRenderedDocuments(
                for: candidates,
                darkMode: ui.rendersEmailDark(systemColorScheme: colorScheme),
                remoteImages: ui.loadRemoteImages
            )
        }
        .onChange(of: ui.showsCalendar) { _, _ in
            pendingMailboxShortcutUntil = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: auth.grantRevision) { schedule.reset() }
        .onChange(of: auth.accounts.map(\.id)) {
            schedule.reset()
            if !auth.isSignedIn { ui.showsCalendar = false }
        }
        .onChange(of: auth.accounts, initial: true) { _, accounts in
            schedule.preferredAccountID = auth.activeAccountID
            store.reconcileKnownAccounts(Set(accounts.map(\.id)))
            // Reply-all needs "me" to filter self out of recipients.
            store.handleActiveAccountChange(
                id: auth.activeAccountID,
                email: auth.activeAccount?.email,
                engineReady: auth.engineAccountID == auth.activeAccountID
            )
            settings.synchronizeAccounts(auth.accounts)
        }
        .onChange(of: auth.activeAccountID) { oldID, newID in
            guard oldID != newID else { return }
            schedule.preferredAccountID = newID
            // Account removal/switching must never leave the prior account's
            // cached rows visible; a warm target account repaints from cache
            // while the engine switch finishes.
            store.handleActiveAccountChange(
                id: newID,
                email: auth.activeAccount?.email,
                engineReady: auth.engineAccountID == newID
            )
            ui.showLabelPicker = false
            ui.showSnoozePicker = false
            settings.handleActiveAccountChange(id: newID)
            Task { await settings.loadIdentities() }
        }
        .onChange(of: auth.engineAccountID) { _, engineAccountID in
            store.engineAccountDidActivate(engineAccountID)
        }
        .onChange(of: ui.overlay) { _, newValue in
            handleOverlayChange(newValue)
        }
        .onChange(of: ui.showSettings) { _, isPresented in
            pendingMailboxShortcutUntil = nil
            if isPresented {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
        .onChange(of: ui.showAccountMenu) { _, _ in
            pendingMailboxShortcutUntil = nil
        }
        .onChange(of: isFloatingPickerPresented) { _, _ in
            pendingMailboxShortcutUntil = nil
        }
        .onChange(of: store.isReplyCardVisible) { _, _ in
            pendingMailboxShortcutUntil = nil
        }
        .onChange(of: settings.splitInbox, initial: true) { oldValue, newValue in
            store.setSplitInboxSettings(newValue)
            let tabs = store.threadListProjection.tabs
            if oldValue.mode != newValue.mode {
                ui.activeCategory = tabs.contains(CategoryMapper.priorityCategory)
                    ? CategoryMapper.priorityCategory
                    : tabs.first ?? CategoryMapper.priorityCategory
            } else {
                ui.reconcileCategory(among: tabs)
            }
            reconcileCategoryNavigation()
        }
        .onChange(of: ui.activeCategory, initial: true) { _, category in
            store.listCategory = category
        }
        .onChange(of: ui.appearance) { _, _ in applyAppearance() }
        .onOpenURL { url in
            guard auth.isSignedIn, let prefill = MailtoURLParser.parse(url) else { return }
            store.composePrefill = prefill
            ui.overlay = .compose
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var documentPrefetchKey: String {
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
    private var pickerOverlays: some View {
        if ui.showSnoozePicker
            && (!store.isTutorialMode || store.currentTutorialStep.id == .snooze),
           let threadID = store.openedThreadID ?? store.selectedThreadID {
            SnoozePickerView(
                store: store,
                onPick: { timestamp in
                    ZenSignposts.actionOptimisticBegan()
                    defer { Task { @MainActor in ZenSignposts.actionOptimisticCommitted() } }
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

    private func handleOverlayChange(_ overlay: AppUI.Overlay) {
        pendingMailboxShortcutUntil = nil
        // Drop focus from the now-hidden compose editor so stray keys aren't
        // typed into it while it's mounted but invisible.
        guard overlay != .compose else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func handleOnboardingExit(_ exit: OnboardingExit, choices: [String: String]) {
        pendingOnboardingChoices = choices
        #if ZENMAIL_ONBOARDING_HARNESS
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
    private func resolveTutorialCompletion() {
        guard !completingTutorial else { return }
        tutorialCompletionError = nil
        store.cancelTutorialPendingTransitions()
        #if ZENMAIL_ONBOARDING_HARNESS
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

    private func applyAppearance() {
        NSApp.appearance = ui.appearance.nsAppearance
    }

    private func refreshWindowFullScreenState(from notification: Notification? = nil) {
        let window = notification?.object as? NSWindow ?? NSApp.mainWindow ?? NSApp.keyWindow
        guard let window else { return }
        isWindowFullScreen = window.styleMask.contains(.fullScreen)
    }

    private func installMonitor() {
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
        case .selectNext:
            ZenSignposts.navSelectBegan()
            defer { Task { @MainActor in ZenSignposts.navSelectPublished() } }
            if inZen {
                store.zenSkipNext()
            } else if currentContext() == .reading {
                store.openNextThread(in: navigableThreads)
            } else {
                store.selectNext(in: navigableThreads)
            }
        case .selectPrevious:
            ZenSignposts.navSelectBegan()
            defer { Task { @MainActor in ZenSignposts.navSelectPublished() } }
            if inZen {
                store.zenGoBack()
            } else if currentContext() == .reading {
                store.openPreviousThread(in: navigableThreads)
            } else {
                store.selectPrevious(in: navigableThreads)
            }
        case .openSelected:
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
        case .back: store.closeThread()
        case .archive:
            guard store.allowsInboxTriage else { return }
            ZenSignposts.actionOptimisticBegan()
            if inZen {
                store.zenArchive()
            } else if currentContext() == .list, store.hasBulkSelection {
                store.archiveBulkSelection()
            } else if let threadID = store.openedThreadID {
                store.archiveThread(id: threadID)
            } else {
                store.archiveSelected()
            }
            Task { @MainActor in ZenSignposts.actionOptimisticCommitted() }
        case .snooze:
            if store.openedThread != nil || store.selectedThread != nil { ui.showSnoozePicker = true }
        case .markUnread:
            if inZen {
                store.zenMarkUnreadAndSkip()
            } else if let threadID = store.openedThreadID ?? store.selectedThreadID {
                _ = store.markThreadUnread(id: threadID)
            } else {
                return
            }
        case .toggleStarred:
            if let threadID = store.openedThreadID ?? store.selectedThreadID {
                ZenSignposts.actionOptimisticBegan()
                _ = store.toggleStarred(threadID: threadID)
                Task { @MainActor in ZenSignposts.actionOptimisticCommitted() }
            }
        case .labels:
            if store.openedThreadID ?? store.selectedThreadID != nil {
                ui.showLabelPicker = true
            }
        case .selectAccount(let index):
            guard auth.accounts.indices.contains(index) else { return }
            Task { await auth.switchAccount(to: auth.accounts[index]) }
        case .beginMailboxShortcut:
            pendingMailboxShortcutUntil = Date().addingTimeInterval(
                KeyRouter.mailboxShortcutInterval
            )
        case .selectMailbox(let mailbox):
            ui.closeOverlay()
            store.selectMailbox(mailbox)
        case .trash:
            _ = store.trashSelected()
        case .spam:
            _ = store.markSpamSelected()
        case .reply, .replyAll:
            // Reply from zen or the list first opens the thread the card
            // anchors to, matching the Svelte inline-reply behavior.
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
        case .closeOverlay:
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
        case .closeReplyCard: store.hideReplyCard()
        case .cycleCategory(let d):
            ui.cycleCategory(d, among: inboxCategoryTabs)
            reconcileCategoryNavigation()
        }
    }

    private func reconcileCategoryNavigation() {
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

    private func undoPendingSend(presentationID: UUID) {
        Task { @MainActor in
            if case .cancelled = await store.undoPendingSend(
                presentationID: presentationID
            ) {
                ui.overlay = .compose
            }
        }
    }
}

private struct UndoSendReceipt: View {
    @Environment(\.decorativeMotionAllowed) private var motionAllowed
    let pending: PendingSendPresentation
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Message queued")
                        .zenTypography(13, .medium)
                        .foregroundStyle(ZenPalette.textPrimary)

                    Text("Your message will send shortly.")
                        .zenTypography(12)
                        .foregroundStyle(ZenPalette.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ZenPalette.textMuted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ZenButtonStyle(.icon))
                .accessibilityLabel("Dismiss")
            }

            HStack(spacing: 12) {
                Button("Undo", action: onUndo)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .zenTypography(12, .medium)
                    .disabled(!pending.canUndo)
                    .accessibilityHint("Cancels the pending message and reopens it in compose")

                if pending.canUndo, motionAllowed, pending.createdAt < pending.executeAfter {
                    ProgressView(timerInterval: pending.createdAt...pending.executeAfter, countsDown: true)
                        .progressViewStyle(.linear)
                        .labelsHidden()
                        .controlSize(.mini)
                        .tint(ZenPalette.textSecondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(12)
        .frame(width: 360, alignment: .leading)
        .zenOverlayGlass(cornerRadius: ZenMetrics.radiusLg, interactive: false)
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .zenPanelEntrance()
        .accessibilityIdentifier("pending-send-capsule")
        .accessibilityAnnouncement(
            "Message queued. Your message will send shortly. Undo available."
        )
    }
}

private struct SidebarToggleButton: View {
    @Binding var isSidebarVisible: Bool

    var body: some View {
        Button {
            isSidebarVisible.toggle()
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: ZenMetrics.navigationIconSize))
                .foregroundStyle(ZenPalette.textMuted)
                .frame(width: 28, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: ZenMetrics.radiusSm))
        }
        .buttonStyle(ZenButtonStyle(.icon))
        .accessibilityLabel(isSidebarVisible ? "Hide sidebar" : "Show sidebar")
        .accessibilityIdentifier("sidebar.toggle")
    }
}

/// Open a conversation in place of the mailbox, keeping both surfaces warm.
struct CompactMailSurface: View {
    let store: MailStore
    let ui: AppUI
    let settings: SettingsStore
    let intelligence: IntelligenceStore
    let listInset: CGFloat
    let detailInset: CGFloat

    var body: some View {
        let open = store.openedThread != nil
        MailSurfaceStack(threadIsOpen: open, tutorialMode: store.isTutorialMode) {
            ReadingPaneView(store: store, ui: ui, settings: settings, intelligence: intelligence,
                            titlebarLeadingInset: detailInset, mailChromeDisabled: store.isTutorialMode,
                            replyEditorEnabled: !store.isTutorialMode || store.currentTutorialStep.id == .sendReply)
        } threadList: {
            ThreadListView(store: store, ui: ui, titlebarLeadingInset: listInset,
                           isPresented: !open && !ui.showsCalendar)
        }
    }
}

/// Layers the thread list over the reading pane. Both stay mounted;
/// `threadIsOpen` decides which one the user can see and reach.
struct MailSurfaceStack<ReadingPane: View, ThreadList: View>: View {
    let threadIsOpen: Bool
    let tutorialMode: Bool
    @ViewBuilder let readingPane: () -> ReadingPane
    @ViewBuilder let threadList: () -> ThreadList

    var body: some View {
        ZStack {
            // Keep the real inline reply editor mounted while the list is
            // visible so its WKWebView finishes loading before the first Reply.
            readingPane()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(threadIsOpen ? 1 : 0)
                .disabled(!threadIsOpen)
                .allowsHitTesting(threadIsOpen)
                .accessibilityHidden(!threadIsOpen)

            // Hidden, never removed: an `if` here would give the list a new
            // identity on every open, discarding its scroll position, rows,
            // and avatar state. Disabled while hidden so its shortcuts
            // (e.g. Escape to clear a bulk selection) cannot fire.
            threadList()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(threadIsOpen ? 0 : 1)
                .disabled(threadIsOpen || tutorialMode)
                .allowsHitTesting(!threadIsOpen && !tutorialMode)
                .accessibilityHidden(threadIsOpen || tutorialMode)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
