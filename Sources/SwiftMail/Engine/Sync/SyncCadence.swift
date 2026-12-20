// SPDX-License-Identifier: MIT

import Foundation

protocol NativeSyncTimer: Sendable {
    func sleep(for interval: TimeInterval) async throws
    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws
}

extension NativeSyncTimer {
    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws {
        try await sleep(for: interval)
    }
}

struct TaskNativeSyncTimer: NativeSyncTimer {
    func sleep(for interval: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, interval) * 1_000_000_000))
    }

    func sleep(for interval: TimeInterval, tolerance: TimeInterval) async throws {
        try await Task.sleep(
            for: .seconds(max(0, interval)),
            tolerance: .seconds(max(0, tolerance)),
            clock: .continuous
        )
    }
}

struct SyncCadence: Equatable, Sendable {
    let interval: TimeInterval
    let tolerance: TimeInterval

    static func resolve(
        isFocused: Bool,
        isVisible: Bool,
        isEnergyConstrained: Bool = false,
        focusedInterval: TimeInterval = 15,
        backgroundInterval: TimeInterval = 120,
        constrainedFocusedInterval: TimeInterval = 60,
        constrainedBackgroundInterval: TimeInterval = 300,
        focusedTolerance: TimeInterval = 3,
        backgroundTolerance: TimeInterval = 45,
        constrainedFocusedTolerance: TimeInterval = 15,
        constrainedBackgroundTolerance: TimeInterval = 120
    ) -> SyncCadence {
        if isFocused && isVisible {
            return isEnergyConstrained
                ? SyncCadence(interval: constrainedFocusedInterval, tolerance: constrainedFocusedTolerance)
                : SyncCadence(interval: focusedInterval, tolerance: focusedTolerance)
        }
        return isEnergyConstrained
            ? SyncCadence(interval: constrainedBackgroundInterval, tolerance: constrainedBackgroundTolerance)
            : SyncCadence(interval: backgroundInterval, tolerance: backgroundTolerance)
    }
}
