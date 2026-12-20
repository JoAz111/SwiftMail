// SPDX-License-Identifier: MIT

// Boots the native macOS application, constructs its single shared engine graph, and aligns the
// window controls with the mailbox toolbar. Engine construction failure is a
// visible terminal state; this file never substitutes preview data for a broken live engine.

#if !arch(arm64)
#error("SwiftMail requires an Apple silicon Mac.")
#endif

import AppKit
import Darwin
import SwiftUI

#if !ZENMAIL_GOLDENS
@main
#endif
struct ZenMailNativeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var runtimeResult: Result<ZenMailRuntime, Error>?
    @State private var startup: Task<(ZenMailRuntime, LaunchSnapshot?), Error>?

    /// Stores are only constructed when the runtime is available. On failure
    /// these stay nil and no engine or executor API is called.
    @State private var store: MailStore?
    @State private var auth: AuthState?
    @State private var settings: SettingsStore?
    @State private var intelligence: IntelligenceStore?
    @State private var schedule: ScheduleStore?
    /// Hoisted here (not ContentView) so menu-bar commands can drive overlays.
    @State private var ui = AppUI()
    @State private var notifier: Notifier?
    @State private var dockBadge = DockBadgeController(badge: AppDockBadge())
    @State private var avatars: AvatarStore?
    @State private var maintenanceScheduler: BackgroundMaintenanceScheduler?
    @State private var memoryPressureMonitor: MemoryPressureMonitor?
    @State private var draftLifecycleScheduler: DraftLifecycleScheduler?
    init() {
        // Release packaging executes the signed binary directly to force AMFI
        // to validate restricted entitlements and the embedded provisioning
        // profile. Exit before constructing the mail engine or touching user
        // state; reaching this line is the launch contract being tested.
        if CommandLine.arguments.contains("--verify-release-launch") {
            exit(EXIT_SUCCESS)
        }
        ZenSignposts.launchStarted()
        // Open SQLite and read the first page while AppKit constructs the window.
        _startup = State(initialValue: Task.detached(priority: .userInitiated) {
            let runtime = try EngineSelection.makeRuntime()
            return (runtime, await LaunchSnapshot.read(from: runtime.engine))
        })
    }

    @MainActor
    private func finishStartup() async {
        guard let startup else { return }
        let runtime: ZenMailRuntime
        let snapshot: LaunchSnapshot?
        do { (runtime, snapshot) = try await startup.value }
        catch {
            runtimeResult = .failure(error)
            self.startup = nil
            return
        }
        guard self.startup != nil else { return }
        self.startup = nil
        let engine = runtime.engine
        appDelegate.engine = engine
        WebKitWarmer.shared.setInlineImageResourceLoader { resource in
            try await engine.attachmentData(
                messageID: resource.messageID,
                attachmentID: resource.attachmentID,
                accountID: resource.accountID
            )
        }
        let mailStore = MailStore(
            engine: engine,
            operations: runtime.uiOperations
        )
        let auth = AuthState(engine: engine, startsEngineAutomatically: false)
        let settings = Self.makeSettingsStore(engine: engine, diagnostics: DiagnosticsEnvironment.shared)
        snapshot?.apply(auth: auth, settings: settings, store: mailStore)
        self.store = mailStore
        self.auth = auth
        self.settings = settings
        notifier = Notifier(executor: runtime.uiOperations)
        intelligence = IntelligenceStore(engine: engine)
        schedule = ScheduleStore(provider: engine)
        let avatarStore = AvatarStore(engine: engine)
        avatars = avatarStore
        memoryPressureMonitor = MemoryPressureMonitor { [weak mailStore, weak avatarStore] level in
            Task { @MainActor in
                mailStore?.handleMemoryPressure(level)
                avatarStore?.handleMemoryPressure(level)
                WebKitWarmer.shared.handleMemoryPressure()
                await EmailDocumentRenderCache.shared.handleMemoryPressure(level)
            }
        }
        maintenanceScheduler = BackgroundMaintenanceScheduler {
            await engine.performBackgroundMaintenance()
            if case .success(let diagnostics) = DiagnosticsEnvironment.shared {
                try? await diagnostics.repository.performMaintenance()
            }
        }
        draftLifecycleScheduler = DraftLifecycleScheduler(
            flushLocal: { await engine.requestDraftLifecycleFlush() },
            recoverAfterWake: { await engine.requestDraftWakeRecovery() }
        )
        runtimeResult = .success(runtime)
    }

    @MainActor
    @ViewBuilder
    private func makeContentView(
        store: MailStore,
        auth: AuthState,
        settings: SettingsStore,
        intelligence: IntelligenceStore,
        schedule: ScheduleStore,
        notifier: Notifier
    ) -> some View {
        ContentView(
            store: store,
            auth: auth,
            settings: settings,
            intelligence: intelligence,
            schedule: schedule,
            ui: ui,
            notifier: notifier
        )
    }

    /// Diagnostics availability is deliberately independent of mail-engine
    /// construction: a failure here disables only local export.
    @MainActor
    static func makeSettingsStore(
        engine: ZenMailEngine,
        diagnostics: Result<DiagnosticsEnvironment, DiagnosticsEnvironmentError>
    ) -> SettingsStore {
        switch diagnostics {
        case .success(let environment):
            SettingsStore(
                engine: engine,
                diagnosticsExporter: environment.exporter
            )
        case .failure:
            SettingsStore(engine: engine)
        }
    }

    private var usesFirstRunWindowMinimum: Bool {
        guard let auth, let settings else { return true }
        return !auth.isSignedIn
            || !settings.onboardingLoaded
            || !settings.onboardingCompleted
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch runtimeResult {
                case nil:
                    Color.clear.task { await finishStartup() }
                case .success(let runtime):
                    let engine = runtime.engine
                    if let store, let auth, let settings, let intelligence,
                       let schedule, let avatars, let notifier {
                        makeContentView(
                            store: store,
                            auth: auth,
                            settings: settings,
                            intelligence: intelligence,
                            schedule: schedule,
                            notifier: notifier
                        )
                            .environment(avatars)
                            .task {
                                memoryPressureMonitor?.start()
                                notifier.configureResponses(
                                    knownAccountIDs: { Set(auth.accounts.map(\.id)) },
                                    preference: { settings.notificationPreference(accountID: $0) },
                                    newMailMetadata: { accountID, threadID in
                                        guard let thread = try? await engine.thread(
                                            id: threadID,
                                            accountID: accountID
                                        ) else {
                                            return nil
                                        }
                                        let avatarURI = try? await engine.domainAvatar(
                                            email: thread.senderEmail,
                                            senderName: thread.sender
                                        )
                                        return NewMailNotificationMetadata(
                                            senderName: thread.sender,
                                            senderEmail: thread.senderEmail,
                                            subject: thread.subject,
                                            avatarData: avatarURI.flatMap(DataURI.decode)
                                        )
                                    },
                                    openThread: { accountID, threadID in
                                        guard await Self.openNotificationThread(
                                            accountID: accountID,
                                            threadID: threadID,
                                            auth: auth,
                                            store: store
                                        ) else { return }
                                        ui.showsCalendar = false
                                        ui.closeOverlay()
                                        NSApp.activate(ignoringOtherApps: true)
                                    }
                                )
                                notifier.start()
                                store.onUnreadInboxCountChanged = { unreadCount in
                                    dockBadge.update(unreadCount: unreadCount)
                                }
                                // Single backend-event subscription, fanned out: the store
                                // reloads mail, auth retains recovery state, and the notifier
                                // applies notification policy and foreground presentation.
                                let handleEngineEvent: @MainActor @Sendable (EngineEvent) async -> Void = { event in
                                    store.handleEngineEvent(event)
                                    auth.handleEngineEvent(event)
                                    if await notifier.handle(event), event.noticeVersion != nil {
                                        await engine.acknowledgeNotice(event)
                                    }
                                }
                                engine.observeEvents { event in
                                    Task { @MainActor in
                                        await handleEngineEvent(event)
                                    }
                                }
                                Task { await store.refreshUnreadInboxCount() }
                                await auth.refresh()
                                settings.handleActiveAccountChange(id: auth.activeAccountID)
                                await settings.loadOnboarding()
                            }
                            .task {
                                ApplicationActivityState.shared.update(from: NSApp)
                                var isVisible = ApplicationActivityState.shared.isVisible
                                store.handleApplicationVisibility(isVisible)
                                avatars.handleApplicationVisibility(isVisible)
                                for await _ in NotificationCenter.default.notifications(
                                    named: NSApplication.didChangeOcclusionStateNotification
                                ) {
                                    ApplicationActivityState.shared.update(from: NSApp)
                                    isVisible = ApplicationActivityState.shared.isVisible
                                    store.handleApplicationVisibility(isVisible)
                                    avatars.handleApplicationVisibility(isVisible)
                                }
                            }
                            .onChange(of: scenePhase) { _, newPhase in
                                switch newPhase {
                                case .active:
                                    draftLifecycleScheduler?.handle(.active)
                                case .inactive:
                                    draftLifecycleScheduler?.handle(.inactive)
                                case .background:
                                    draftLifecycleScheduler?.handle(.background)
                                @unknown default:
                                    break
                                }
                            }
                        .onAppear { maintenanceScheduler?.start() }
                    }
                case .failure(let error):
                    EngineFailureView(error: error)
                }
            }
            .frame(
                minWidth: usesFirstRunWindowMinimum ? 900 : 1_080,
                minHeight: usesFirstRunWindowMinimum ? 600 : 680
            )
            .decorativeMotionGate()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultWindowPlacement { _, context in
            let visibleFrame = context.defaultDisplay.visibleRect
            return WindowPlacement(
                visibleFrame.origin,
                size: visibleFrame.size
            )
        }
        .commands {
            ZenMailAboutCommands()

            let canNavigate = auth?.isSignedIn == true && settings?.onboardingCompleted == true
                && store?.isTutorialMode == false && ui.overlay == .none && !ui.showSettings
                && !ui.showAccountMenu && !ui.showLabelPicker && !ui.showFollowUpPicker
                && !ui.showSnoozePicker && (!ui.showsCalendar || schedule?.presenting == false)
            CommandMenu("Navigate") {
                Button("Mail") { ui.showsCalendar = false }
                    .keyboardShortcut("1").disabled(!canNavigate)
                Button("Calendar") { ui.showsCalendar = true }
                    .keyboardShortcut("2").disabled(!canNavigate)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Event") {
                    ui.showsCalendar = true
                    schedule?.create()
                }
                .keyboardShortcut("n")
                .disabled(!canNavigate || schedule?.presenting == true || schedule?.writable.isEmpty != false)
                Button("Compose") {
                    ui.toggle(.compose)
                }
                .keyboardShortcut("c")
                .disabled(ui.showsCalendar || auth?.isSignedIn != true || settings?.onboardingCompleted != true)
            }

            CommandMenu("Message") {
                Button("Create Event from Message…") {
                    guard let id = auth?.activeAccountID, let subject = store?.openedThread?.subject else { return }
                    schedule?.prepareFromMail(subject: subject, accountID: id)
                    ui.showsCalendar = true
                }
                .disabled(!canNavigate || ui.showsCalendar || schedule?.presenting == true
                    || store?.openedThreadID == nil || schedule?.sources.contains(where: {
                        $0.accountID == auth?.activeAccountID && $0.primary && $0.writable
                    }) != true)
                Button("Outbox…") { ui.showOutbox = true }
                    .disabled(ui.showsCalendar || auth?.isSignedIn != true || ui.overlay != .none || ui.showSettings || store?.isReplyCardVisible == true)
                Divider()
                Button("Archive") {
                    guard let store else { return }
                    store.archiveSelected()
                }
                .keyboardShortcut("e")
                .disabled(ui.showsCalendar || !(store?.allowsInboxTriage ?? false))

                Button("Reply") {
                    guard let store else { return }
                    if store.openedThread == nil { store.openSelectedThread() }
                    store.showReplyCard(mode: .reply)
                }
                .keyboardShortcut("r")
                .disabled(ui.showsCalendar || (store?.selectedThreadID == nil && store?.openedThreadID == nil))
            }
        }

        Window("About SwiftMail", id: ZenMailAboutView.windowID) {
            ZenMailAboutView()
        }
        .defaultSize(width: 360, height: 300)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            ZenMailAboutCommands()
        }
    }

    @MainActor
    static func openNotificationThread(
        accountID: Account.ID,
        threadID: MailThread.ID,
        auth: AuthState,
        store: MailStore
    ) async -> Bool {
        guard let account = auth.accounts.first(where: { $0.id == accountID }) else {
            return false
        }
        if auth.activeAccountID != accountID {
            await auth.switchAccount(to: account)
            guard auth.activeAccountID == accountID else { return false }
        }
        store.handleActiveAccountChange(id: account.id, email: account.email)
        return await store.openNotificationThread(accountID: accountID, threadID: threadID)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    fileprivate var engine: (any ZenMailEngine)?
    private let diagnostics = DiagnosticsEnvironment.shared
    private let trafficLights = TrafficLightAligner(downOffset: 6)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(powerChanged(_:)), name: name, object: nil)
        }
        #if !ZENMAIL_WINDOW_SAMPLE
        if !AppLaunchEnvironment.isUITesting() {
            switch diagnostics {
            case .success(let environment):
                Task {
                    await environment.collector.start()
                }
            case .failure:
                ZenLog.sync.error("diagnostics unavailable; collection disabled")
            }
        }
        #endif
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApp.windows.forEach { window in
                window.titlebarAppearsTransparent = true
                self.trafficLights.attach(to: window)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func powerChanged(_ notification: Notification) {
        guard let engine else { return }
        let sleeping = notification.name == NSWorkspace.willSleepNotification
        Task { await engine.updateMailConnectivity(online: nil, sleeping: sleeping) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        guard case .success(let environment) = diagnostics else { return }
        environment.collector.stop()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        ApplicationActivityState.shared.update(from: NSApp)
    }

    func applicationDidResignActive(_ notification: Notification) {
        ApplicationActivityState.shared.update(from: NSApp)
    }
}

/// Nudges each window's standard buttons down to ZenMail's taller titlebar
/// and re-applies the nudge whenever AppKit lays the titlebar out again.
///
/// Realignment is event-driven: each button's own frame-change
/// notification catches every AppKit relayout (key state, appearance,
/// toolbar changes), and window resize/full-screen/key events cover
/// transitions that swap or move the titlebar. Nothing observes
/// `NSWindow.didUpdateNotification`, which fires on every event-loop pass.
@MainActor
final class TrafficLightAligner {
    /// Window events after which AppKit may have reset the button frames.
    static let windowNotifications: [NSNotification.Name] = [
        NSWindow.didResizeNotification,
        NSWindow.didEnterFullScreenNotification,
        NSWindow.didExitFullScreenNotification,
        NSWindow.didBecomeKeyNotification,
    ]

    private let downOffset: CGFloat
    private var baselines: [ObjectIdentifier: [NSWindow.ButtonType: NSRect]] = [:]
    private var appliedFrames: [ObjectIdentifier: [NSWindow.ButtonType: NSRect]] = [:]
    private var observers: [ObjectIdentifier: [NSObjectProtocol]] = [:]
    /// Per window, one frame-change observer per current button instance.
    private var buttonObservers: [ObjectIdentifier: [ObjectIdentifier: NSObjectProtocol]] = [:]
    private(set) var alignmentCount = 0

    init(downOffset: CGFloat) {
        self.downOffset = downOffset
    }

    /// Observes `window` for the rest of its life and aligns it now.
    func attach(to window: NSWindow) {
        let windowID = ObjectIdentifier(window)
        guard observers[windowID] == nil else { return }
        var windowObservers: [NSObjectProtocol] = []
        for name in Self.windowNotifications {
            windowObservers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                self?.scheduleAlignment(in: window)
            })
        }
        windowObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                self.detach(from: window)
            }
        })
        observers[windowID] = windowObservers
        align(in: window)
    }

    private func detach(from window: NSWindow) {
        let windowID = ObjectIdentifier(window)
        baselines[windowID] = nil
        appliedFrames[windowID] = nil
        for observer in buttonObservers.removeValue(forKey: windowID)?.values.map({ $0 }) ?? [] {
            NotificationCenter.default.removeObserver(observer)
        }
        guard let windowObservers = observers.removeValue(forKey: windowID) else { return }
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Defers to the next main-queue turn so AppKit finishes its own layout
    /// pass before the nudge is measured and applied.
    private nonisolated func scheduleAlignment(in window: NSWindow?) {
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.align(in: window)
        }
    }

    private func observeFrames(of buttons: [NSButton], in windowID: ObjectIdentifier, window: NSWindow) {
        var current = buttonObservers[windowID, default: [:]]
        let buttonIDs = Set(buttons.map(ObjectIdentifier.init))
        // Full-screen transitions can replace the button instances.
        for (buttonID, observer) in current where !buttonIDs.contains(buttonID) {
            NotificationCenter.default.removeObserver(observer)
            current[buttonID] = nil
        }
        for button in buttons where current[ObjectIdentifier(button)] == nil {
            button.postsFrameChangedNotifications = true
            current[ObjectIdentifier(button)] = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: button,
                queue: .main
            ) { [weak self, weak window] _ in
                self?.scheduleAlignment(in: window)
            }
        }
        buttonObservers[windowID] = current
    }

    func align(in window: NSWindow) {
        alignmentCount += 1
        let windowID = ObjectIdentifier(window)
        var windowBaselines = baselines[windowID, default: [:]]
        var windowAppliedFrames = appliedFrames[windowID, default: [:]]
        var buttons: [NSButton] = []

        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            buttons.append(button)

            let currentFrame = button.frame
            let baseline = isSameFrame(currentFrame, windowAppliedFrames[type])
                ? (windowBaselines[type] ?? currentFrame)
                : currentFrame
            windowBaselines[type] = baseline

            var frame = baseline
            let direction: CGFloat = button.superview?.isFlipped == true ? 1 : -1
            frame.origin.y += downOffset * direction
            if !isSameFrame(currentFrame, frame) {
                button.setFrameOrigin(frame.origin)
            }
            windowAppliedFrames[type] = frame
        }

        baselines[windowID] = windowBaselines
        appliedFrames[windowID] = windowAppliedFrames
        // Our own `setFrameOrigin` also posts a frame change; the follow-up
        // pass finds the applied frame in place and changes nothing.
        observeFrames(of: buttons, in: windowID, window: window)
    }

    private func isSameFrame(_ lhs: NSRect, _ rhs: NSRect?) -> Bool {
        guard let rhs else { return false }
        return abs(lhs.origin.x - rhs.origin.x) < 0.5
            && abs(lhs.origin.y - rhs.origin.y) < 0.5
            && abs(lhs.size.width - rhs.size.width) < 0.5
            && abs(lhs.size.height - rhs.size.height) < 0.5
    }
}
