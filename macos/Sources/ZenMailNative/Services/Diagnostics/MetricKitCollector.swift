// SPDX-License-Identifier: MIT
//
// This file defines the Metric Kit Collector service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation
import MetricKit

protocol MetricKitPayloadSourcing: Sendable {
    /// Registers once and returns the serialized payloads already available at
    /// registration time. Later deliveries are sent to `receive`.
    func start(receive: @escaping @Sendable ([Data]) async -> Void) -> [Data]
    func stop()
}

/// Owns the process-lifetime MetricKit subscription and forwards JSON bytes to
/// durable actor-isolated storage. Its lifecycle is intentionally one-shot:
/// once stopped, this instance cannot register again.
final class MetricKitCollector: @unchecked Sendable {
    private enum State {
        case notStarted
        case running
        case stopped
    }

    private let source: any MetricKitPayloadSourcing
    private let repository: DiagnosticPayloadRepository
    private let now: @Sendable () -> Date
    private let persistenceFailureReporter: @Sendable () -> Void
    private let lifecycleLock = NSLock()
    private var state = State.notStarted

    init(
        source: any MetricKitPayloadSourcing,
        repository: DiagnosticPayloadRepository,
        now: @escaping @Sendable () -> Date = { Date() },
        persistenceFailureReporter: @escaping @Sendable () -> Void = {
            ZenLog.sync.error("diagnostic payload persistence failed")
        }
    ) {
        self.source = source
        self.repository = repository
        self.now = now
        self.persistenceFailureReporter = persistenceFailureReporter
    }

    func start() async {
        guard let pastPayloads = beginCollection() else { return }
        await persist(pastPayloads)
    }

    private func beginCollection() -> [Data]? {
        lifecycleLock.lock()
        guard state == .notStarted else {
            lifecycleLock.unlock()
            return nil
        }
        state = .running
        let pastPayloads = source.start { [weak self] payloads in
            await self?.persist(payloads)
        }
        lifecycleLock.unlock()
        return pastPayloads
    }

    func stop() {
        lifecycleLock.lock()
        switch state {
        case .notStarted:
            state = .stopped
            lifecycleLock.unlock()
        case .running:
            state = .stopped
            source.stop()
            lifecycleLock.unlock()
        case .stopped:
            lifecycleLock.unlock()
        }
    }

    private func persist(_ payloads: [Data]) async {
        for payload in payloads {
            do {
                try await repository.persist(payload, kind: .diagnostic, receivedAt: now())
            } catch {
                persistenceFailureReporter()
            }
        }
    }
}

/// macOS 26-compatible adapter for Apple's MetricKit subscriber API.
/// MetricKit calls the subscriber on a background queue, so the adapter emits
/// serialized, Sendable `Data` and never exposes framework objects downstream.
final class MetricKitPayloadSource: NSObject, MXMetricManagerSubscriber, MetricKitPayloadSourcing, @unchecked Sendable {
    private let stateLock = NSLock()
    private var hasStarted = false
    private var isRegistered = false
    private var hasDrainedPastDiagnostics = false
    private var receiver: (@Sendable ([Data]) async -> Void)?

    func start(receive: @escaping @Sendable ([Data]) async -> Void) -> [Data] {
        stateLock.lock()
        guard !hasStarted else {
            stateLock.unlock()
            return []
        }
        hasStarted = true
        receiver = receive
        stateLock.unlock()

        MXMetricManager.shared.add(self)

        stateLock.lock()
        isRegistered = true
        stateLock.unlock()

        // Apple exposes past diagnostics only after this subscriber receives
        // its first callback for the current manager lifetime.
        return []
    }

    func stop() {
        stateLock.lock()
        guard isRegistered else {
            stateLock.unlock()
            return
        }
        isRegistered = false
        receiver = nil
        stateLock.unlock()

        MXMetricManager.shared.remove(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        emit(
            drainPastDiagnosticsIfNeeded()
                + payloads.map { $0.jsonRepresentation() }
        )
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        _ = payloads
        emit(drainPastDiagnosticsIfNeeded())
    }

    private func drainPastDiagnosticsIfNeeded() -> [Data] {
        stateLock.lock()
        guard receiver != nil, !hasDrainedPastDiagnostics else {
            stateLock.unlock()
            return []
        }
        hasDrainedPastDiagnostics = true
        stateLock.unlock()
        return MXMetricManager.shared.pastDiagnosticPayloads.map { $0.jsonRepresentation() }
    }

    private func emit(_ serializedPayloads: [Data]) {
        guard !serializedPayloads.isEmpty else { return }
        stateLock.lock()
        let receiver = receiver
        stateLock.unlock()

        guard let receiver else { return }
        Task {
            await receiver(serializedPayloads)
        }
    }
}
