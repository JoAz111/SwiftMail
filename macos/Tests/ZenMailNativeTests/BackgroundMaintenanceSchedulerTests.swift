// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Background Maintenance Scheduler Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Background maintenance scheduler")
struct BackgroundMaintenanceSchedulerTests {
    @Test func maintenanceUsesUtilityQoSAndWideSystemFlexibility() {
        #expect(BackgroundMaintenancePolicy.interval == 24 * 60 * 60)
        #expect(BackgroundMaintenancePolicy.tolerance == 4 * 60 * 60)
        #expect(BackgroundMaintenancePolicy.qualityOfService == .utility)
    }

    @Test func overlappingInvocationDefersWithoutStartingDuplicateWork() async {
        let gate = MaintenanceGate()
        let calls = MaintenanceCounter()
        let scheduler = BackgroundMaintenanceScheduler(work: {
            await calls.increment()
            await gate.wait()
        })

        #expect(scheduler.beginForTesting())
        #expect(!scheduler.beginForTesting())
        await calls.waitForCount(1)
        await gate.open()
        await scheduler.waitForTestingWork()
        #expect(scheduler.beginForTesting())
        await scheduler.waitForTestingWork()
        #expect(await calls.count == 2)
    }

    @Test func lifecycleBoundariesDispatchWithoutWaitingForWork() async {
        let flushGate = MaintenanceGate()
        let flushCalls = MaintenanceCounter()
        let recoveryCalls = MaintenanceCounter()
        let scheduler = DraftLifecycleScheduler(
            flushLocal: {
                await flushCalls.increment()
                await flushGate.wait()
            },
            recoverAfterWake: {
                await recoveryCalls.increment()
            }
        )

        scheduler.handle(.inactive)
        scheduler.handle(.background)
        await flushCalls.waitForCount(2)
        #expect(await recoveryCalls.count == 0)

        scheduler.handle(.active)
        await recoveryCalls.waitForCount(1)
        #expect(await recoveryCalls.count == 1)

        await flushGate.open()
    }

    @Test func memoryPressureMonitorForwardsWarningAndCriticalLevelsExactlyOnce() {
        let recorder = MemoryPressureRecorder()
        let monitor = MemoryPressureMonitor { recorder.record($0) }

        monitor.handleForTesting(.warning)
        monitor.handleForTesting(.critical)

        #expect(recorder.levels == [.warning, .critical])
    }
}

private final class MemoryPressureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedLevels: [MemoryPressureLevel] = []
    var levels: [MemoryPressureLevel] { lock.withLock { storedLevels } }
    func record(_ level: MemoryPressureLevel) { lock.withLock { storedLevels.append(level) } }
}

private actor MaintenanceGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuations.append($0) }
    }
    func open() { isOpen = true; continuations.forEach { $0.resume() }; continuations.removeAll() }
}

private actor MaintenanceCounter {
    private(set) var count = 0
    func increment() { count += 1 }
    func waitForCount(_ expected: Int) async { while count < expected { await Task.yield() } }
}
