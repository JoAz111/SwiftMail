// SPDX-License-Identifier: MIT
//
// The app-wide gate for decorative motion (working orb,
// onboarding studies and control feedback). One environment value combines
// Reduce Motion, scene phase, app occlusion, Low Power Mode, and thermal state
// so each animation pauses the moment any of them changes.

import AppKit
import SwiftUI

/// Process-wide conditions that gate decorative motion.
struct DecorativeMotionConditions: Equatable, Sendable {
    var isLowPowerModeEnabled: Bool
    var thermalState: ProcessInfo.ThermalState
    var isApplicationVisible: Bool

    @MainActor
    static func current() -> DecorativeMotionConditions {
        let processInfo = ProcessInfo.processInfo
        return DecorativeMotionConditions(
            isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled,
            thermalState: processInfo.thermalState,
            isApplicationVisible: NSApp?.occlusionState.contains(.visible) ?? true
        )
    }
}

enum DecorativeMotion {
    static func isAllowed(
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        conditions: DecorativeMotionConditions
    ) -> Bool {
        guard MotionPolicy.allowsDecorativeMotion(reduceMotion: reduceMotion),
              scenePhase == .active,
              conditions.isApplicationVisible,
              !conditions.isLowPowerModeEnabled
        else { return false }
        switch conditions.thermalState {
        case .nominal, .fair:
            return true
        case .serious, .critical:
            return false
        @unknown default:
            return false
        }
    }
}

/// Re-reads `DecorativeMotionConditions` when the system posts a power,
/// thermal, or occlusion change, so motion pauses without waiting for an
/// unrelated SwiftUI re-render. Observers attach in `start()` (on appear), so
/// throwaway `@State` initial values never register.
@MainActor
@Observable
final class DecorativeMotionMonitor {
    private(set) var conditions: DecorativeMotionConditions
    @ObservationIgnored private let center: NotificationCenter
    @ObservationIgnored private let read: @MainActor () -> DecorativeMotionConditions
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(
        center: NotificationCenter = .default,
        read: @escaping @MainActor () -> DecorativeMotionConditions = { .current() }
    ) {
        self.center = center
        self.read = read
        conditions = read()
    }

    func allowsMotion(reduceMotion: Bool, scenePhase: ScenePhase) -> Bool {
        DecorativeMotion.isAllowed(reduceMotion: reduceMotion, scenePhase: scenePhase, conditions: conditions)
    }

    func start() {
        guard observers.isEmpty else { return }
        // Thermal notifications require reading `thermalState` before registering.
        conditions = read()
        let names: [Notification.Name] = [
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            NSApplication.didChangeOcclusionStateNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let latest = self.read()
                    if latest != self.conditions { self.conditions = latest }
                }
            }
        }
    }

    func stop() {
        observers.forEach(center.removeObserver)
        observers = []
    }
}

extension EnvironmentValues {
    /// True only while decorative animation is appropriate. Defaults to false
    /// so a view hierarchy without `.decorativeMotionGate()` stays still.
    @Entry var decorativeMotionAllowed = false
}

private struct DecorativeMotionGate: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var monitor = DecorativeMotionMonitor()

    func body(content: Content) -> some View {
        content
            .environment(
                \.decorativeMotionAllowed,
                monitor.allowsMotion(reduceMotion: reduceMotion, scenePhase: scenePhase)
            )
            .onAppear { monitor.start() }
            .onDisappear { monitor.stop() }
    }
}

extension View {
    /// Publishes `decorativeMotionAllowed` to this hierarchy. Apply once per scene.
    func decorativeMotionGate() -> some View {
        modifier(DecorativeMotionGate())
    }
}
