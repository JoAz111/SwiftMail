// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var engine: (any SwiftMailEngine)?
    let diagnostics = DiagnosticsEnvironment.shared
    private let trafficLights = TrafficLightAligner(downOffset: 6)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(powerChanged(_:)), name: name, object: nil)
        }
        #if !SWIFTMAIL_WINDOW_SAMPLE
        if !AppLaunchEnvironment.isUITesting() {
            switch diagnostics {
            case .success(let environment):
                Task {
                    await environment.collector.start()
                }
            case .failure:
                AppLog.sync.error("diagnostics unavailable; collection disabled")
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

/// Nudges each window's standard buttons down to SwiftMail's taller titlebar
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
