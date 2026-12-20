// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

struct DraftEditorRevisionState: Sendable {
    private enum Restoration: Sendable {
        case pending
        case resolved
        case failed
        case superseded
    }

    private(set) var revision: UInt64 = 0
    var latestSnapshot: DraftAutosaveSnapshot?
    var isClosed = false
    var baseline: DraftSaveRequest?
    private var restoration: Restoration = .pending

    init(
        baseline: DraftSaveRequest? = nil,
        restorationPending: Bool = true
    ) {
        self.baseline = baseline
        restoration = restorationPending ? .pending : .resolved
    }

    var canAcceptRestoration: Bool {
        !isClosed && revision == 0 && restoration == .pending
    }

    mutating func reset(
        baseline: DraftSaveRequest,
        restorationPending: Bool
    ) {
        self = DraftEditorRevisionState(
            baseline: baseline,
            restorationPending: restorationPending
        )
    }

    @discardableResult
    mutating func establishProgrammaticBaseline(_ request: DraftSaveRequest) -> Bool {
        guard !isClosed, revision == 0 else { return false }
        baseline = request
        return true
    }

    @discardableResult
    mutating func acceptRestoration(_ request: DraftSaveRequest) -> Bool {
        guard canAcceptRestoration else { return false }
        baseline = request
        restoration = .resolved
        return true
    }

    mutating func failRestoration() {
        guard restoration == .pending else { return }
        restoration = .failed
    }

    mutating func supersede() {
        isClosed = true
        if restoration == .pending || restoration == .failed {
            restoration = .superseded
        }
    }

    @discardableResult
    mutating func recordUserMutation(
        _ request: DraftSaveRequest
    ) -> DraftAutosaveSnapshot? {
        guard !isClosed, request != baseline else { return nil }
        baseline = request
        revision &+= 1
        if restoration == .pending || restoration == .failed {
            restoration = .superseded
        }
        let snapshot = DraftAutosaveSnapshot(request: request, revision: revision)
        latestSnapshot = snapshot
        return snapshot
    }

    mutating func close(
        isEmpty: Bool,
        forceDelete: Bool = false
    ) -> DraftEditorClosePlan {
        isClosed = true
        let closeSnapshot: DraftAutosaveSnapshot?
        if forceDelete {
            closeSnapshot = nil
        } else if let latestSnapshot {
            closeSnapshot = latestSnapshot
        } else if !isEmpty, let baseline {
            closeSnapshot = DraftAutosaveSnapshot(request: baseline, revision: 0)
        } else {
            closeSnapshot = nil
        }
        return DraftEditorClosePlan(
            latestSnapshot: closeSnapshot,
            deleteDurableDraft: forceDelete
                || (isEmpty && revision == 0 && restoration == .resolved)
        )
    }
}
