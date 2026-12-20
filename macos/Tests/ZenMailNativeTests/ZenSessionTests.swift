// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Zen Session Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

private func thread(_ id: String) -> MailThread {
    MailThread(
        id: id, sender: "S", senderEmail: "s@x.com", subject: "sub", snippet: "",
        dateLabel: "Today", categories: [], avatarText: "S", isUnread: false,
        bodyPreview: "", bodyHTML: ""
    )
}

@MainActor
private func zenStore(_ ids: [String]) -> MailStore {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.mailbox = .inbox
    store.threads = ids.map(thread)
    store.selectedThreadID = ids.first
    store.startZenSession()
    return store
}

@MainActor
@Test func startZenSessionSnapshotsQueue() {
    let store = zenStore(["1", "2", "3"])
    #expect(store.zenTotal == 3)
    #expect(store.zenActioned == 0)
    #expect(!store.isZenEmpty)
    #expect(!store.isZenCelebrating)
}

@MainActor
@Test func zenModeCannotStartOrArchiveOutsideInbox() {
    for mailbox in Mailbox.allCases where mailbox != .inbox {
        let store = makeTestMailStore(engine: PreviewZenMailEngine())
        store.mailbox = mailbox
        store.threads = [thread("1")]
        store.selectedThreadID = "1"

        #expect(!store.startZenSession())
        store.zenArchive()

        #expect(store.zenTotal == 0, "Zen Mode belongs to Inbox, not \(mailbox.title)")
        #expect(store.zenActioned == 0, "An inaccessible Zen session cannot action mail")
        #expect(store.threads.map(\.id) == ["1"])
    }
}

@MainActor
@Test func zenIsEmptyOnlyWhenEnteredWithNothingToTriage() {
    let store = zenStore([])
    #expect(store.isZenEmpty)
    // Emptiness ≠ celebration: nothing was actioned.
    #expect(!store.isZenCelebrating)
}

@MainActor
@Test func zenArchiveCountsActionsAndCelebratesAtZero() {
    let store = zenStore(["1", "2"])
    store.zenArchive()
    #expect(store.zenActioned == 1)
    #expect(!store.isZenCelebrating)
    store.zenArchive()
    #expect(store.zenActioned == 2)
    // All threads actioned this session → celebration, not the empty state.
    #expect(store.isZenCelebrating)
    #expect(!store.isZenEmpty)
}

@MainActor
@Test func zenSkipWrapsAroundTheQueue() {
    let store = zenStore(["1", "2", "3"])
    store.selectedThreadID = "3"
    store.zenSkipNext()
    // List navigation stops at the end; zen triage cycles.
    #expect(store.selectedThreadID == "1")
    store.zenGoBack()
    #expect(store.selectedThreadID == "3")
}

@MainActor
@Test func zenMarkUnreadSkipsWithoutCountingAsActioned() {
    let store = zenStore(["1", "2"])
    store.zenMarkUnreadAndSkip()
    #expect(store.threads.first?.isUnread == true)
    #expect(store.selectedThreadID == "2")
    // The thread stays in the queue, so it must not count toward the
    // celebration — otherwise actioned could exceed the shrinking queue.
    #expect(store.zenActioned == 0)
}

@Test func zenKeysRouteSkipAndUnread() {
    #expect(KeyRouter.action(KeyPress(chars: " "), context: .zen) == .selectNext)
    #expect(KeyRouter.action(KeyPress(chars: "j"), context: .zen) == .selectNext)
    #expect(KeyRouter.action(KeyPress(chars: "k"), context: .zen) == .selectPrevious)
    #expect(KeyRouter.action(KeyPress(chars: "u"), context: .zen) == .markUnread)
    #expect(KeyRouter.action(KeyPress(chars: "e"), context: .zen) == .archive)
    #expect(KeyRouter.action(KeyPress(chars: "z"), context: .zen) == .closeOverlay)
}
