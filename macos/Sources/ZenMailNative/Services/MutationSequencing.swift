// SPDX-License-Identifier: MIT

import Foundation

/// Serializes optimistic persistence snapshots for one account/thread. Without
/// this gate, a rapid inverse action can snapshot the first optimistic value
/// before that action permanently fails, making the second rollback restore an
/// intermediate value instead of the pre-chain state.
actor NativeMailboxMutationSequencer {
    private struct Key: Hashable {
        let accountID: Account.ID
        let threadID: MailThread.ID
    }

    private var occupied: Set<Key> = []
    private var waiters: [Key: [CheckedContinuation<Void, Never>]] = [:]

    func run<Value: Sendable>(
        accountID: Account.ID,
        threadID: MailThread.ID,
        operation: @Sendable () async throws -> Value
    ) async rethrows -> Value {
        let key = Key(accountID: accountID, threadID: threadID)
        await acquire(key)
        defer { release(key) }
        return try await operation()
    }

    private func acquire(_ key: Key) async {
        guard occupied.contains(key) else {
            occupied.insert(key)
            return
        }
        await withCheckedContinuation { continuation in
            waiters[key, default: []].append(continuation)
        }
    }

    private func release(_ key: Key) {
        guard var queued = waiters[key], !queued.isEmpty else {
            occupied.remove(key)
            waiters[key] = nil
            return
        }
        let next = queued.removeFirst()
        waiters[key] = queued.isEmpty ? nil : queued
        next.resume()
    }
}

struct NativeGmailSmokeSnapshot: Equatable, Sendable {
    let accountEmail: String
    let profileEmail: String
    let labelIDs: [String]
}

enum DraftCreateDispatchError: Error {
    case invalidResponse
}

enum DraftCreateReconciliationError: Error {
    case incomplete
    case waitingForGrace
}

enum DraftCreateReconciliationResult {
    case recovered(DraftRecord)
    case createEligible
}
