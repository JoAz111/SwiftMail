// SPDX-License-Identifier: MIT

// Composes SwiftMail's signed-out, onboarding, mailbox, reading, settings, and overlay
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
    @Environment(\.scenePhase) var scenePhase
    @Bindable var ui: AppUI
    let notifier: Notifier
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.decorativeMotionAllowed) var motionAllowed
    @Environment(AvatarStore.self) private var avatars
    @State var monitor: Any?
    @State var pendingMailboxShortcutUntil: Date?
    @State var onboarding = OnboardingModel()
    #if SWIFTMAIL_ONBOARDING_HARNESS
    @State var hasCompletedHarnessOnboarding = false
    #endif
    @State var pendingOnboardingChoices: [String: String] = [:]
    @State var completingTutorial = false
    @State var tutorialCompletionError: String?
    @State var isWindowFullScreen = false
    @State var dismissedPendingSendReceiptIDs = Set<UUID>()

    var inboxCategoryTabs: [String] {
        store.threadListProjection.tabs
    }

    #if SWIFTMAIL_ONBOARDING_HARNESS
    var isOnboardingHarness: Bool {
        AppLaunchEnvironment.usesOnboardingHarness()
    }
    #endif

    var navigableThreads: [MailThread] {
        store.threadListProjection.rows(
            mailbox: store.mailbox,
            activeCategory: ui.activeCategory
        ).threads
    }

    var body: some View {
        ZStack {
            if launchStage == .resolvingOnboarding {
                ZStack {
                    OnboardingBackdrop()
                    SwiftMailBrand(tone: .standard)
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
                        .padding(.top, LayoutMetrics.titlebarHeight)
                        .background(AppPalette.bgSurface)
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
                        .padding(.top, LayoutMetrics.titlebarTopInset)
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
            #if SWIFTMAIL_ONBOARDING_HARNESS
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
            AppSignposts.launchInteractive()
            #if !SWIFTMAIL_WINDOW_SAMPLE
            if !AppLaunchEnvironment.isUITesting() {
                // Never gate the inbox on the notification-center daemon or,
                // on first run, on the user answering its prompt.
                Task { @MainActor in
                    _ = await notifier.primeAuthorization()
                }
            }
            #endif
            #if DEBUG || SWIFTMAIL_BENCH
            if let plan = MailBenchPlan.parse() {
                Task { @MainActor in
                    await MailBenchRunner(plan: plan, store: store, threads: { navigableThreads }).run()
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
}
