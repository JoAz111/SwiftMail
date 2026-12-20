// SPDX-License-Identifier: MIT
//
// This file provides shared Zen Signposts helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation
import OSLog

/// Content-free points for Instruments. Never pass mail, account, query, or
/// recipient data through these static events.
enum ZenSignposts {
    private static let signposter = OSSignposter(
        subsystem: "app.zenmail.native",
        category: "interaction"
    )
    private static let openDocumentLock = NSLock()
    private static var openDocumentInterval: OSSignpostIntervalState?
    private static var openPersistenceInterval: OSSignpostIntervalState?
    private static var openRenderInterval: OSSignpostIntervalState?
    private static var openSchemeRegistrationInterval: OSSignpostIntervalState?
    private static var openWebNavigationInterval: OSSignpostIntervalState?
    /// Budget intervals keyed by their static name. Instruments budgets read
    /// durations, so each is one begin/end pair; a repeated begin replaces the
    /// open interval and a stray end is a no-op (`OSSignposter` asserts when
    /// one interval state is ended twice).
    private static var budgetIntervals: [String: OSSignpostIntervalState] = [:]

    /// Begins `launch.interactive` at process start (`App.init`).
    static func launchStarted() { beginBudget("launch.interactive") }

    /// Ends `launch.interactive` once the local inbox is published. Launch
    /// paths that skip `App.init`'s begin (UI-test hosts) still emit a point
    /// so launch stays visible in Instruments.
    static func launchInteractive() {
        if !endBudget("launch.interactive") {
            signposter.emitEvent("launch.interactive")
        }
    }

    /// Begins `compose.open` on the state edge into the compose overlay.
    static func composeOpenRequested() { beginBudget("compose.open") }
    /// Ends `compose.open` after the frame presenting compose commits (or
    /// when compose closes before presenting).
    static func composeOpenPresented() { endBudget("compose.open") }

    /// Begins `search.local` on the keystroke that changes the palette query.
    static func searchLocalBegan() { beginBudget("search.local") }
    /// Ends `search.local` once the local results for that query committed.
    static func searchLocalPublished() { endBudget("search.local") }

    /// Begins `action.optimistic` on an archive/snooze/star keypress.
    static func actionOptimisticBegan() { beginBudget("action.optimistic") }
    /// Ends `action.optimistic` once the optimistic row change is published.
    static func actionOptimisticCommitted() { endBudget("action.optimistic") }

    /// Begins `nav.select` on a j/k keypress.
    static func navSelectBegan() { beginBudget("nav.select") }
    /// Ends `nav.select` once the new selection is published.
    static func navSelectPublished() { endBudget("nav.select") }

    /// Test seam: whether the named budget interval is currently open.
    static func isIntervalOpen(_ name: String) -> Bool {
        openDocumentLock.lock()
        defer { openDocumentLock.unlock() }
        return budgetIntervals[name] != nil
    }

    static func openDocument() {
        openDocumentLock.lock()
        if let interval = openDocumentInterval {
            signposter.endInterval("open.document", interval)
        }
        openDocumentInterval = signposter.beginInterval("open.document")
        openDocumentLock.unlock()
        signposter.emitEvent("open.document.requested")
    }

    static func openDocumentPresented() {
        openDocumentLock.lock()
        guard let interval = openDocumentInterval else {
            openDocumentLock.unlock()
            return
        }
        openDocumentInterval = nil
        openDocumentLock.unlock()
        signposter.endInterval("open.document", interval)
        #if DEBUG || ZENMAIL_BENCH
        ZenBenchProbe.documentPresented()
        #endif
    }

    static func openPersistenceStarted() {
        replaceInterval(&openPersistenceInterval, name: "open.persistence")
    }

    static func openPersistenceCompleted() {
        endInterval(&openPersistenceInterval, name: "open.persistence")
    }

    static func openRenderStarted() {
        replaceInterval(&openRenderInterval, name: "open.render")
    }

    static func openRenderCompleted() {
        endInterval(&openRenderInterval, name: "open.render")
    }

    static func openSchemeRegistrationStarted() {
        replaceInterval(&openSchemeRegistrationInterval, name: "open.scheme-register")
    }

    static func openSchemeRegistrationCompleted() {
        endInterval(&openSchemeRegistrationInterval, name: "open.scheme-register")
    }

    static func openWebNavigationStarted() {
        replaceInterval(&openWebNavigationInterval, name: "open.web-navigation")
    }

    static func openWebNavigationCommitted() {
        endInterval(&openWebNavigationInterval, name: "open.web-navigation")
    }

    private static func replaceInterval(
        _ interval: inout OSSignpostIntervalState?,
        name: StaticString
    ) {
        openDocumentLock.lock()
        if let current = interval {
            signposter.endInterval(name, current)
        }
        interval = signposter.beginInterval(name)
        openDocumentLock.unlock()
    }

    private static func endInterval(
        _ interval: inout OSSignpostIntervalState?,
        name: StaticString
    ) {
        openDocumentLock.lock()
        guard let current = interval else {
            openDocumentLock.unlock()
            return
        }
        interval = nil
        openDocumentLock.unlock()
        signposter.endInterval(name, current)
    }

    /// Same locking pattern as `replaceInterval`, over the keyed budget table.
    private static func beginBudget(_ name: StaticString) {
        openDocumentLock.lock()
        if let current = budgetIntervals["\(name)"] {
            signposter.endInterval(name, current)
        }
        budgetIntervals["\(name)"] = signposter.beginInterval(name)
        openDocumentLock.unlock()
    }

    /// Same locking pattern as `endInterval`; returns whether one was open.
    @discardableResult
    private static func endBudget(_ name: StaticString) -> Bool {
        openDocumentLock.lock()
        guard let current = budgetIntervals.removeValue(forKey: "\(name)") else {
            openDocumentLock.unlock()
            return false
        }
        openDocumentLock.unlock()
        signposter.endInterval(name, current)
        return true
    }

    static func fullSyncStarted() { signposter.emitEvent("sync.full.start") }
    static func fullSyncCompleted() { signposter.emitEvent("sync.full.completed") }
    static func fullSyncFailed() { signposter.emitEvent("sync.full.failed") }
}
