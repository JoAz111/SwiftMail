// SPDX-License-Identifier: MIT
//
// This file defines the Account Lifecycle Barrier service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

enum AccountLifecycleBarrierError: Error, Equatable, Sendable {
    case accountUnavailable
}

/// Coordinates account-scoped work with irreversible account removal.
///
/// Removal first closes the stable account-ID gate and drains its work. The
/// caller then extends the removal to normalized email gates after determining
/// which credential identities are not owned by another stable account.
actor AccountLifecycleBarrier {
    struct Lease: Sendable {
        fileprivate let key: String
        fileprivate let generation: UInt64
    }

    struct Removal: Sendable {
        fileprivate let generations: [String: UInt64]
    }

    private struct State {
        var generation: UInt64 = 0
        var acceptingWork = true
        var activeWork = 0
    }

    private struct DrainWaiter {
        let keys: Set<String>
        let continuation: CheckedContinuation<Void, Never>
    }

    private var states: [String: State] = [:]
    private var drainWaiters: [DrainWaiter] = []

    func acquire(accountID: Account.ID) throws -> Lease {
        try acquire(key: Self.accountIDKey(accountID))
    }

    func acquire(email: String) throws -> Lease {
        try acquire(key: Self.emailKey(email))
    }

    func validate(_ lease: Lease) throws {
        guard let state = states[lease.key], state.acceptingWork,
              state.generation == lease.generation
        else { throw AccountLifecycleBarrierError.accountUnavailable }
    }

    func release(_ lease: Lease) {
        guard var state = states[lease.key], state.activeWork > 0 else { return }
        state.activeWork -= 1
        if state.activeWork == 0, state.acceptingWork, state.generation == 0 {
            states.removeValue(forKey: lease.key)
        } else {
            states[lease.key] = state
        }
        resumeDrainedWaiters()
    }

    func beginRemoval(accountID: Account.ID) async throws -> Removal {
        let keys = Set([Self.accountIDKey(accountID)])
        guard keys.allSatisfy({ states[$0]?.acceptingWork ?? true }) else {
            throw AccountLifecycleBarrierError.accountUnavailable
        }
        var generations: [String: UInt64] = [:]
        for key in keys {
            var state = states[key] ?? State()
            state.acceptingWork = false
            state.generation &+= 1
            states[key] = state
            generations[key] = state.generation
        }
        if keys.contains(where: { states[$0]?.activeWork ?? 0 > 0 }) {
            await withCheckedContinuation { continuation in
                drainWaiters.append(.init(keys: keys, continuation: continuation))
            }
        }
        return Removal(generations: generations)
    }

    func extendRemoval(_ removal: Removal, email: String) async throws -> Removal {
        let key = Self.emailKey(email)
        guard removal.generations[key] == nil else { return removal }
        var state = states[key] ?? State()
        guard state.acceptingWork else { throw AccountLifecycleBarrierError.accountUnavailable }
        state.acceptingWork = false
        state.generation &+= 1
        states[key] = state
        if state.activeWork > 0 {
            await withCheckedContinuation { continuation in
                drainWaiters.append(.init(keys: [key], continuation: continuation))
            }
        }
        var generations = removal.generations
        generations[key] = state.generation
        return Removal(generations: generations)
    }

    func finishRemoval(_ removal: Removal, removed: Bool) {
        guard !removed else { return }
        for (key, generation) in removal.generations {
            guard var state = states[key], state.generation == generation else { continue }
            state.acceptingWork = true
            states[key] = state
        }
    }

    func reactivate(accountID: Account.ID, email: String) {
        for key in [Self.accountIDKey(accountID), Self.emailKey(email)] {
            var state = states[key] ?? State()
            state.generation &+= 1
            state.acceptingWork = true
            states[key] = state
        }
    }

    private func acquire(key: String) throws -> Lease {
        var state = states[key] ?? State()
        guard state.acceptingWork else { throw AccountLifecycleBarrierError.accountUnavailable }
        state.activeWork += 1
        states[key] = state
        return Lease(key: key, generation: state.generation)
    }

    private func resumeDrainedWaiters() {
        var pending: [DrainWaiter] = []
        for waiter in drainWaiters {
            if waiter.keys.allSatisfy({ states[$0]?.activeWork ?? 0 == 0 }) {
                waiter.continuation.resume()
            } else {
                pending.append(waiter)
            }
        }
        drainWaiters = pending
    }

    private static func accountIDKey(_ value: String) -> String { "id:\(value)" }
    private static func emailKey(_ value: String) -> String {
        "email:\(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }
}
