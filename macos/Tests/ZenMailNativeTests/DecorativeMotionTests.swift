// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the app-wide decorative-motion gate.
// The working orb, onboarding studies, and confetti each read
// Reduce Motion, Low Power Mode, and thermal state on their own — mostly only
// when SwiftUI happened to re-render — so they kept animating after the Mac
// entered Low Power Mode, heated up, or was hidden. One reactive environment
// value now decides for all of them.

import AppKit
import SwiftUI
import Testing
@testable import ZenMailNative

@Suite("Decorative motion gate")
struct DecorativeMotionPolicyTests {
    private static let thermalStates: [ProcessInfo.ThermalState] = [.nominal, .fair, .serious, .critical]
    private static let phases: [ScenePhase] = [.active, .inactive, .background]

    @Test func motionRunsOnlyWhenEveryConditionAllowsIt() {
        for reduceMotion in [false, true] {
            for phase in Self.phases {
                for lowPower in [false, true] {
                    for thermal in Self.thermalStates {
                        for visible in [false, true] {
                            let conditions = DecorativeMotionConditions(
                                isLowPowerModeEnabled: lowPower,
                                thermalState: thermal,
                                isApplicationVisible: visible
                            )
                            // Accessibility first, then energy: serious/critical heat,
                            // Low Power Mode, or a hidden app all stop decoration.
                            let expected = !reduceMotion
                                && phase == .active
                                && visible
                                && !lowPower
                                && (thermal == .nominal || thermal == .fair)
                            #expect(
                                DecorativeMotion.isAllowed(
                                    reduceMotion: reduceMotion,
                                    scenePhase: phase,
                                    conditions: conditions
                                ) == expected,
                                "reduceMotion=\(reduceMotion) phase=\(phase) lowPower=\(lowPower) thermal=\(thermal.rawValue) visible=\(visible)"
                            )
                        }
                    }
                }
            }
        }
    }

    @Test func uninjectedEnvironmentNeverAnimates() {
        // A window that forgot `.decorativeMotionGate()` must stay still rather
        // than ignore Reduce Motion.
        #expect(EnvironmentValues().decorativeMotionAllowed == false)
    }

    @Test func onboardingStudiesRedrawAtThirtyFramesPerSecond() {
        // The whole Figma scene is re-evaluated per tick; 60 fps doubled that
        // cost for a decorative loop.
        #expect(OnboardingFigmaMotionView.frameInterval == 1.0 / 30.0)
    }
}

@MainActor
@Suite("Decorative motion monitor")
struct DecorativeMotionMonitorTests {
    private final class FakeSystem {
        var conditions = DecorativeMotionConditions(
            isLowPowerModeEnabled: false,
            thermalState: .nominal,
            isApplicationVisible: true
        )
    }

    @Test func eachSystemNotificationFlipsTheGateWithoutARerender() {
        let changes: [(Notification.Name, (inout DecorativeMotionConditions) -> Void)] = [
            (.NSProcessInfoPowerStateDidChange, { $0.isLowPowerModeEnabled = true }),
            (ProcessInfo.thermalStateDidChangeNotification, { $0.thermalState = .serious }),
            (NSApplication.didChangeOcclusionStateNotification, { $0.isApplicationVisible = false }),
        ]
        for (name, change) in changes {
            let center = NotificationCenter()
            let system = FakeSystem()
            let monitor = DecorativeMotionMonitor(center: center) { system.conditions }
            monitor.start()
            #expect(monitor.allowsMotion(reduceMotion: false, scenePhase: .active))

            change(&system.conditions)
            // Unrelated notifications must not refresh.
            center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            #expect(monitor.allowsMotion(reduceMotion: false, scenePhase: .active))

            center.post(name: name, object: nil)
            #expect(!monitor.allowsMotion(reduceMotion: false, scenePhase: .active), "\(name.rawValue)")

            // And the recovery notification turns it back on.
            system.conditions = FakeSystem().conditions
            center.post(name: name, object: nil)
            #expect(monitor.allowsMotion(reduceMotion: false, scenePhase: .active), "\(name.rawValue)")
            monitor.stop()
        }
    }

    @Test func startReadsCurrentStateAndStopDetaches() {
        let center = NotificationCenter()
        let system = FakeSystem()
        system.conditions.thermalState = .serious
        let monitor = DecorativeMotionMonitor(center: center) { system.conditions }

        monitor.start()
        #expect(monitor.conditions.thermalState == .serious)
        #expect(!monitor.allowsMotion(reduceMotion: false, scenePhase: .active))

        monitor.stop()
        system.conditions.thermalState = .nominal
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        #expect(monitor.conditions.thermalState == .serious)
    }

    @Test func startTwiceRegistersOnce() {
        let center = NotificationCenter()
        let system = FakeSystem()
        var reads = 0
        let monitor = DecorativeMotionMonitor(center: center) {
            reads += 1
            return system.conditions
        }
        monitor.start()
        monitor.start()
        let baseline = reads
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        #expect(reads == baseline + 1)
        monitor.stop()
    }
}
