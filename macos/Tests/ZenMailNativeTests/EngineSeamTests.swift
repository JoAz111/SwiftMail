// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Engine Seam Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

// Coverage for the seam vocabulary the Swift-native engine migration depends
// on: SentMessageResult's exact shape, the SyncStatus/ActionStatus enums, and
// the replyToRFCMessageID rename threading end-to-end. Later phases build a
// native engine against these exact types, so a shape drift here is a
// silent breaking change for that work — these tests pin the shape down.

// MARK: - SentMessageResult round-trip

@Test func sentMessageResultRoundTripsFromPreviewEngineSend() async throws {
    let engine = PreviewZenMailEngine()
    let email = OutgoingEmail(to: ["a@b.com"], subject: "Hi", bodyHTML: "<p>hi</p>")

    let result = try await engine.send(email)

    // The preview engine now models a complete local delivery so the native
    // test host can inspect the exact message that was sent.
    #expect(result.bodyHTML == email.bodyHTML)
    #expect(result.subject == email.subject)
    #expect(result.gmailMessageID == "preview-message-1")
    #expect(result.threadID == "preview-sent-1")
    #expect(result.senderEmail == "demo@swiftmail.example")
    #expect(result.rfcMessageID == "<preview-message-1@zenmail.preview>")
}

// MARK: - SyncStatus case coverage

@Test func syncStatusCoversEveryEngineLifecycleState() {
    // Exhaustive switch: if a case is ever added/removed without updating
    // this, the switch stops compiling — that's the point.
    func label(for status: SyncStatus) -> String {
        switch status {
        case .idle: "idle"
        case .syncing: "syncing"
        case .processingAction: "processingAction"
        case .sending: "sending"
        case .offline: "offline"
        case .loginFailed: "loginFailed"
        case .syncError(let message): "syncError(\(message))"
        case .clockMismatch: "clockMismatch"
        }
    }

    #expect(label(for: .idle) == "idle")
    #expect(label(for: .syncError("boom")) == "syncError(boom)")
    #expect(SyncStatus.idle == .idle)
    #expect(SyncStatus.syncError("a") != .syncError("b"))
}

// MARK: - ActionStatus case coverage

@Test func actionStatusRawValuesMatchPersistedStrings() {
    // These raw values are persisted to Core Data (see MailPersistenceController);
    // a rename here silently corrupts already-stored rows.
    #expect(ActionStatus.pending.rawValue == "pending")
    #expect(ActionStatus.running.rawValue == "running")
    #expect(ActionStatus.retrying.rawValue == "retrying")
    #expect(ActionStatus.completed.rawValue == "completed")
    #expect(ActionStatus.failedPermanent.rawValue == "failedPermanent")
    #expect(ActionStatus.cancelled.rawValue == "cancelled")
}

// MARK: - gmailMessageID independence from local id

@Test func gmailMessageIDIsIndependentlySettable() {
    // Phase 4 sync sets the server-confirmed Gmail id on messages whose
    // local id was generated before the send round-tripped — the two must
    // be able to differ.
    var message = MailMessage(id: "local-1", threadID: "t", senderName: "A", senderEmail: "a@x.com",
                              subject: "s", timestamp: 0, bodyHTML: "", bodyText: nil)
    #expect(message.gmailMessageID == nil)
    message.gmailMessageID = "server-42"
    #expect(message.gmailMessageID == "server-42")
    #expect(message.id == "local-1")
}

// MARK: - replyToRFCMessageID threading

@Test func outgoingEmailReplyToRFCMessageIDThreadsFromReplyContext() {
    let thread = MailThread(
        id: "t1", sender: "Ada", senderEmail: "ada@example.com",
        subject: "Numbers", snippet: "", dateLabel: "", categories: [],
        avatarText: "A", isUnread: false, bodyPreview: "", bodyHTML: ""
    )
    let message = MailMessage(
        id: "m9", threadID: "t1", senderName: "Ada", senderEmail: "ada@example.com",
        subject: "", timestamp: 0, bodyHTML: "<p>body</p>", bodyText: nil,
        rfcMessageID: "rfc-m9"
    )

    let ctx = ReplyBuilder.make(mode: .reply, thread: thread, messages: [message], ownEmail: "me@example.com")

    // The RFC id (not the internal message id) is what threads the reply,
    // and it must survive the ReplyContext -> OutgoingEmail handoff verbatim.
    #expect(ctx.replyToRFCMessageID == "rfc-m9")

    let outgoing = OutgoingEmail(
        to: ctx.to, subject: ctx.subject, bodyHTML: ctx.quotedHTML,
        replyToRFCMessageID: ctx.replyToRFCMessageID, threadID: ctx.threadID
    )
    #expect(outgoing.replyToRFCMessageID == "rfc-m9")
}
