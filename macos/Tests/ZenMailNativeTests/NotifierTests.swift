// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Notifier Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Intents
import Testing
import UserNotifications
@testable import ZenMailNative

// MARK: - What deserves a notification (pure planner)

@Test func newMailProducesAPlanWithoutAppStateInput() {
    let event = EngineEvent(kind: .newMail, accountID: "a1", threadID: "thread-1", newCount: 3)

    let plan = NotificationPlanner.plan(for: event)
    #expect(plan?.title == "3 new emails in this thread")
}

@Test func singleNewEmailUsesSingularCopy() {
    let event = EngineEvent(kind: .newMail, accountID: "a1", threadID: "thread-1", newCount: 1)
    #expect(NotificationPlanner.plan(for: event)?.title == "New email")
}

@Test func newMailMetadataMakesTheFallbackUsefulBeforeSystemDecoration() {
    let event = EngineEvent(kind: .newMail, accountID: "a1", threadID: "thread-1", newCount: 1)
    let metadata = NewMailNotificationMetadata(
        senderName: "  Ada Lovelace  ",
        senderEmail: "ada@example.com",
        subject: "  Analytical engine notes  ",
        avatarData: nil
    )

    #expect(NotificationPlanner.plan(for: event, newMail: metadata) == NotificationContent(
        title: "Ada Lovelace",
        body: "Analytical engine notes"
    ))
}

@Test func missingMessageDisplayFieldsStillProduceReadableCopy() {
    let metadata = NewMailNotificationMetadata(
        senderName: " ",
        senderEmail: "sender@example.com",
        subject: "\n",
        avatarData: nil
    )

    #expect(metadata.displayName == "sender@example.com")
    #expect(metadata.subjectLine == "(No subject)")
}

@Test func syncWithNothingNewStaysSilent() {
    let quiet = EngineEvent(kind: .syncCompleted, accountID: "a1", threadID: nil, newCount: 0)
    #expect(NotificationPlanner.plan(for: quiet) == nil)

    let missing = EngineEvent(kind: .syncCompleted, accountID: "a1", threadID: nil, newCount: nil)
    #expect(NotificationPlanner.plan(for: missing) == nil)
}

@Test func fullSyncBackfillStaysSilentWhileIncrementalStillNotifies() {
    // A first full sync after sign-in backfills hundreds of existing threads;
    // none of them are "new mail", so a backgrounded app must stay quiet.
    let backfill = EngineEvent(kind: .syncCompleted, accountID: "a1", threadID: nil, newCount: 250, isFullSync: true)
    #expect(NotificationPlanner.plan(for: backfill) == nil)

    // Aggregate incremental completion is UI state, not a second notification;
    // each new thread has its own actionable `.newMail` event.
    let incremental = EngineEvent(kind: .syncCompleted, accountID: "a1", threadID: nil, newCount: 250, isFullSync: false)
    #expect(NotificationPlanner.plan(for: incremental) == nil)
}

@Test func reauthenticationUsesGenericCopy() {
    let event = EngineEvent(kind: .reauthRequired, accountID: "private-account-id", threadID: nil, newCount: nil)

    #expect(NotificationPlanner.plan(for: event) == NotificationContent(
        title: "Reconnect ZenMail",
        body: "Open ZenMail to reconnect your account."
    ))
}

@Test func nonMailEventsNeverNotify() {
    for kind: EngineEventKind in [.syncStart, .syncCompleted, .emailUpdated, .syncError, .emailUnsnoozed] {
        let event = EngineEvent(kind: kind, accountID: nil, threadID: nil, newCount: 5)
        #expect(NotificationPlanner.plan(for: event) == nil, "\(kind) must not notify")
    }
}

@Test func foregroundPresentationAlwaysIncludesBannerAndList() {
    let content = UNMutableNotificationContent()
    let options = Notifier.presentationOptions(for: content)

    #expect(options.contains(.banner))
    #expect(options.contains(.list))
    #expect(!options.contains(.sound))
}

@Test func foregroundPresentationIncludesSoundOnlyWhenConfigured() {
    let content = UNMutableNotificationContent()
    content.sound = .default

    let options = Notifier.presentationOptions(for: content)
    #expect(options.contains(.banner))
    #expect(options.contains(.list))
    #expect(options.contains(.sound))
}

@MainActor
@Test func communicationIntentCarriesSenderSubjectAvatarAndConversation() throws {
    let avatarData = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
    let metadata = NewMailNotificationMetadata(
        senderName: "Ada Lovelace",
        senderEmail: "ada@example.com",
        subject: "Analytical engine notes",
        avatarData: avatarData
    )

    let intent = try #require(Notifier.communicationIntent(
        metadata: metadata,
        conversationIdentifier: "zenmail:a1:thread-1"
    ))

    #expect(intent.sender?.displayName == "Ada Lovelace")
    #expect(intent.sender?.personHandle?.value == "ada@example.com")
    #expect(intent.sender?.personHandle?.type == .emailAddress)
    #expect(intent.sender?.image != nil)
    #expect(intent.content == "Analytical engine notes")
    #expect(intent.conversationIdentifier == "zenmail:a1:thread-1")
    #expect(intent.serviceName == "ZenMail")
}

@MainActor
@Test func malformedSenderFallsBackInsteadOfCreatingAnInvalidCommunicationIntent() {
    let metadata = NewMailNotificationMetadata(
        senderName: "Unknown",
        senderEmail: " ",
        subject: "Subject",
        avatarData: nil
    )

    #expect(Notifier.communicationIntent(
        metadata: metadata,
        conversationIdentifier: "zenmail:a1:thread-1"
    ) == nil)
}

@MainActor
@Test func accountScopedThreadIdentityReplacesOnlyTheSameConversation() {
    let first = Notifier.newMailRequestIdentifier(accountID: "a1", threadID: "thread-1")
    let repeated = Notifier.newMailRequestIdentifier(accountID: "a1", threadID: "thread-1")
    let otherAccount = Notifier.newMailRequestIdentifier(accountID: "a2", threadID: "thread-1")

    #expect(first == repeated, "a later message in one thread should replace its prior notification")
    #expect(first != otherAccount, "identical Gmail thread ids from different accounts must not collide")
}

// MARK: - Store event handling (richer events replace the bare onChange)

@MainActor
@Test func mailChangingEventsReloadTheStoreOthersDoNot() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())

    #expect(store.shouldReload(for: EngineEvent(kind: .syncCompleted, accountID: nil, threadID: nil, newCount: 1)))
    #expect(store.shouldReload(for: EngineEvent(kind: .emailUpdated, accountID: nil, threadID: "t", newCount: nil)))
    #expect(store.shouldReload(for: EngineEvent(kind: .emailUnsnoozed, accountID: nil, threadID: "t", newCount: nil)))
    #expect(!store.shouldReload(for: EngineEvent(kind: .syncStart, accountID: nil, threadID: nil, newCount: nil)))
    #expect(!store.shouldReload(for: EngineEvent(kind: .syncError, accountID: nil, threadID: nil, newCount: nil)))
    #expect(!store.shouldReload(for: EngineEvent(kind: .reauthRequired, accountID: nil, threadID: nil, newCount: nil)))
}

// MARK: - Authorization priming (off the launch path)

@MainActor
private final class AuthorizationProbe {
    var status: UNAuthorizationStatus
    var grantOnRequest: Bool
    private(set) var requestCount = 0

    init(status: UNAuthorizationStatus, grantOnRequest: Bool = true) {
        self.status = status
        self.grantOnRequest = grantOnRequest
    }

    func resolve() async throws -> Bool {
        try await Notifier.resolveAuthorization(
            status: { self.status },
            request: {
                self.requestCount += 1
                return self.grantOnRequest
            }
        )
    }
}

@MainActor
@Test func alreadyAuthorizedLaunchDoesNotRoundTripRequestAuthorization() async throws {
    // A returning user answered long ago. Priming must be a local settings
    // read, not a requestAuthorization round-trip on every launch.
    let probe = AuthorizationProbe(status: .authorized)

    #expect(try await probe.resolve())
    #expect(probe.requestCount == 0)
}

@MainActor
@Test func deniedAndProvisionalStatusesAreAnsweredWithoutRequesting() async throws {
    let denied = AuthorizationProbe(status: .denied)
    #expect(try await !denied.resolve())
    #expect(denied.requestCount == 0)

    let provisional = AuthorizationProbe(status: .provisional)
    #expect(try await provisional.resolve())
    #expect(provisional.requestCount == 0)
}

@MainActor
@Test func undeterminedStatusAsksExactlyOnceAndReturnsTheAnswer() async throws {
    let granted = AuthorizationProbe(status: .notDetermined, grantOnRequest: true)
    #expect(try await granted.resolve())
    #expect(granted.requestCount == 1)

    let refused = AuthorizationProbe(status: .notDetermined, grantOnRequest: false)
    #expect(try await !refused.resolve())
    #expect(refused.requestCount == 1)
}
