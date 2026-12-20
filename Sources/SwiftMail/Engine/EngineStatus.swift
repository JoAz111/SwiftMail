// SPDX-License-Identifier: MIT

// Defines the finite lifecycle states shared by the sync engine, action queue,
// persistence layer, and UI. This file carries state contracts only; it does not
// decide transitions or perform engine work.

import Foundation

/// Engine-level sync lifecycle, replacing the boolean "is syncing" signal.
enum SyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case processingAction
    case sending
    case offline
    case loginFailed
    case syncError(String)
    case clockMismatch
}

/// Lifecycle of one queued user action (archive, snooze, …).
enum ActionStatus: String, Equatable, Sendable {
    case pending
    case running
    case retrying
    case completed
    case failedPermanent
    case cancelled
}
