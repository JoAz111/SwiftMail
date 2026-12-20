// SPDX-License-Identifier: MIT
//
// This file exposes Network.framework reachability through a narrow, injectable boundary.
// It reports connectivity changes but does not decide retry or synchronization policy.

import Foundation
import Network

struct NetworkPathState: Equatable, Sendable {
    let isOnline: Bool
    let isExpensive: Bool
    let isConstrained: Bool

    static let unrestricted = NetworkPathState(
        isOnline: true,
        isExpensive: false,
        isConstrained: false
    )
}

protocol NetworkReachabilityMonitoring: Sendable {
    func start(_ onChange: @escaping @Sendable (NetworkPathState) -> Void)
    func cancel()
}

final class NetworkReachabilityMonitor: NetworkReachabilityMonitoring, @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "swiftmail.network-reachability")

    func start(_ onChange: @escaping @Sendable (NetworkPathState) -> Void) {
        monitor.pathUpdateHandler = { path in
            onChange(NetworkPathState(
                isOnline: path.status == .satisfied,
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            ))
        }
        monitor.start(queue: queue)
    }

    func cancel() {
        monitor.cancel()
    }
}

/// The latest network path, readable synchronously from any isolation domain. The action queue
/// reads it to tell "offline, keep waiting" apart from "online and Gmail keeps failing".
final class NetworkPathSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var state = NetworkPathState.unrestricted
    private let monitor: NetworkReachabilityMonitoring

    init(monitor: NetworkReachabilityMonitoring = NetworkReachabilityMonitor()) {
        self.monitor = monitor
        monitor.start { [weak self] state in
            guard let self else { return }
            self.lock.withLock { self.state = state }
        }
    }

    deinit {
        monitor.cancel()
    }

    var isOnline: Bool {
        lock.withLock { state.isOnline }
    }
}
