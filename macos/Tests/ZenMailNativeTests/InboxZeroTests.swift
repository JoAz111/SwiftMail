// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Inbox Zero Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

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
private func inboxStore(_ threads: [MailThread]) -> MailStore {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.mailbox = .inbox
    store.threads = threads
    store.selectedThreadID = threads.first?.id
    return store
}

@MainActor
@Test func archivingLastInboxThreadTriggersCelebration() {
    let store = inboxStore([thread("1")])
    store.archiveSelected()
    #expect(store.threads.isEmpty)
    #expect(store.justHitInboxZero)
}

@MainActor
@Test func archivingWithThreadsRemainingDoesNotCelebrate() {
    let store = inboxStore([thread("1"), thread("2")])
    store.archiveSelected()
    #expect(!store.justHitInboxZero)
}

@MainActor
@Test func archiveCannotClearOrCelebrateAnotherMailbox() {
    // Archive is Inbox triage. Reusing it in Spam must neither mutate the
    // projection nor accidentally trigger the Inbox Zero celebration.
    let store = inboxStore([thread("1")])
    store.mailbox = .spam
    store.archiveSelected()
    #expect(store.threads.map(\.id) == ["1"])
    #expect(!store.justHitInboxZero)
}

@MainActor
@Test func celebrationClearsWhenMailArrives() async {
    // PreviewZenMailEngine returns a non-empty inbox, simulating new mail
    // arriving after the celebration — the one-shot flag must reset so the
    // NEXT inbox-zero can celebrate again.
    let store = inboxStore([thread("1")])
    store.archiveSelected()
    #expect(store.justHitInboxZero)
    await store.load(force: true)
    #expect(!store.justHitInboxZero)
}

@MainActor
@Test func celebrationClearsWhenSwitchingMailbox() {
    let store = inboxStore([thread("1")])
    store.archiveSelected()
    #expect(store.justHitInboxZero)
    store.selectMailbox(.sent)
    #expect(!store.justHitInboxZero)
}
