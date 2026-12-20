// SPDX-License-Identifier: MIT
//
// This file provides shared Background Maintenance Scheduler helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import AppKit
import Foundation

final class ApplicationActivityState: @unchecked Sendable {
    static let shared = ApplicationActivityState()
    private let lock = NSLock()
    private var focused = true
    private var visible = true

    var isFocused: Bool { lock.withLock { focused } }
    var isVisible: Bool { lock.withLock { visible } }

    @MainActor
    func update(from application: NSApplication) {
        lock.withLock {
            focused = application.isActive
            visible = application.occlusionState.contains(.visible)
        }
    }
}

enum MemoryPressureLevel: Equatable, Sendable {
    case warning
    case critical
}

/// Process-lifetime bridge for Darwin's native memory-pressure notifications.
/// Dispatch sources begin inactive; the event handler is installed during init
/// and `start()` activates it exactly once.
final class MemoryPressureMonitor: @unchecked Sendable {
    private let source: DispatchSourceMemoryPressure
    private let handler: @Sendable (MemoryPressureLevel) -> Void
    private let lock = NSLock()
    private var started = false

    init(handler: @escaping @Sendable (MemoryPressureLevel) -> Void) {
        self.handler = handler
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            self?.forwardPendingPressure()
        }
    }

    func start() {
        guard lock.withLock({
            guard !started else { return false }
            started = true
            return true
        }) else { return }
        source.activate()
    }

    func handleForTesting(_ level: MemoryPressureLevel) {
        handler(level)
    }

    private func forwardPendingPressure() {
        let data = source.data
        if data.contains(.critical) {
            handler(.critical)
        } else if data.contains(.warning) {
            handler(.warning)
        }
    }

    deinit {
        let wasStarted = lock.withLock { started }
        source.cancel()
        if !wasStarted {
            source.activate()
        }
    }
}

enum BackgroundMaintenancePolicy {
    static let interval: TimeInterval = 24 * 60 * 60
    static let tolerance: TimeInterval = 4 * 60 * 60
    static let qualityOfService: QualityOfService = .utility
}

enum DraftLifecycleBoundary: Sendable {
    case active
    case inactive
    case background
}

/// Dispatches lifecycle work without making scene transitions wait on either
/// Core Data or Gmail. The engine closures retain the bounded work policy.
final class DraftLifecycleScheduler: @unchecked Sendable {
    private let flushLocal: @Sendable () async -> Void
    private let recoverAfterWake: @Sendable () async -> Void

    init(
        flushLocal: @escaping @Sendable () async -> Void,
        recoverAfterWake: @escaping @Sendable () async -> Void
    ) {
        self.flushLocal = flushLocal
        self.recoverAfterWake = recoverAfterWake
    }

    func handle(_ boundary: DraftLifecycleBoundary) {
        let work = boundary == .active ? recoverAfterWake : flushLocal
        Task.detached(priority: .utility) {
            await work()
        }
    }
}

/// Process-lifetime wrapper around Apple's energy-aware maintenance scheduler.
/// The explicit running bit also protects test/manual invocations from
/// overlapping an activity whose async work outlives the scheduling callback.
final class BackgroundMaintenanceScheduler: @unchecked Sendable {
    private let scheduler: NSBackgroundActivityScheduler
    private let work: @Sendable () async -> Void
    private let lock = NSLock()
    private var started = false
    private var running = false
    private var currentTask: Task<Void, Never>?

    init(
        identifier: String = "app.zenmail.native.maintenance",
        work: @escaping @Sendable () async -> Void
    ) {
        scheduler = NSBackgroundActivityScheduler(identifier: identifier)
        self.work = work
    }

    func start() {
        guard lock.withLock({
            guard !started else { return false }
            started = true
            return true
        }) else { return }
        scheduler.interval = BackgroundMaintenancePolicy.interval
        scheduler.tolerance = BackgroundMaintenancePolicy.tolerance
        scheduler.repeats = true
        scheduler.qualityOfService = BackgroundMaintenancePolicy.qualityOfService
        scheduler.schedule { [weak self] completion in
            guard let self else { completion(.finished); return }
            guard begin(allowsSystemDeferral: true, completion: completion) else {
                completion(.deferred)
                return
            }
        }
    }

    func invalidate() {
        scheduler.invalidate()
        lock.withLock { started = false }
    }

    @discardableResult
    func beginForTesting() -> Bool {
        begin(allowsSystemDeferral: false) { _ in }
    }

    func waitForTestingWork() async {
        let task = lock.withLock { currentTask }
        await task?.value
    }

    @discardableResult
    private func begin(
        allowsSystemDeferral: Bool,
        completion: @escaping @Sendable (NSBackgroundActivityScheduler.Result) -> Void
    ) -> Bool {
        let admitted = lock.withLock { () -> Bool in
            guard !running else { return false }
            running = true
            return true
        }
        guard admitted else { return false }
        let work = work
        let scheduler = scheduler
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { completion(.finished); return }
            if allowsSystemDeferral, scheduler.shouldDefer {
                finish(completion: completion, result: .deferred)
                return
            }
            await work()
            let result: NSBackgroundActivityScheduler.Result = allowsSystemDeferral && scheduler.shouldDefer
                ? .deferred
                : .finished
            finish(completion: completion, result: result)
        }
        lock.withLock { currentTask = task }
        return true
    }

    private func finish(
        completion: @escaping @Sendable (NSBackgroundActivityScheduler.Result) -> Void,
        result: NSBackgroundActivityScheduler.Result
    ) {
        lock.withLock { running = false }
        completion(result)
    }
}
