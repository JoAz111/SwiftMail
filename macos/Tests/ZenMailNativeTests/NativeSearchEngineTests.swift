// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Search Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeSearchEngineTests {
    @Test func searchContactsReturnsDistinctCachedContactsAfterTwoCharacters() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(id: "acct-1", email: "owner@example.com", displayName: "Owner", avatarColor: "#505058"),
            makeActive: true
        )
        try persistence.upsertSyncedThread(makeNativeSearchSnapshot(
            threadID: "thread-1",
            messageID: "msg-1",
            senderName: "Alice",
            senderEmail: "ALICE@EXAMPLE.COM",
            recipients: [
                MessageRecipient(name: "Alan", email: "alan@example.com", kind: "to"),
                MessageRecipient(name: "Duplicate Alice", email: "alice@example.com", kind: "cc"),
            ]
        ))
        let engine = NativeZenMailEngine(persistence: persistence)

        #expect(try await engine.searchContacts(query: "a") == [])
        #expect(try await engine.searchContacts(query: "AL") == [
            Contact(email: "alan@example.com", name: "Alan"),
            Contact(email: "alice@example.com", name: "Alice"),
        ])
    }

    @Test func searchContactsUsesDeterministicFirstDisplayNameForDuplicateEmails() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(id: "acct-1", email: "owner@example.com", displayName: "Owner", avatarColor: "#505058"),
            makeActive: true
        )
        let calendar = Calendar.current
        let later = calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 12))!
        let earlier = calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 9))!
        try persistence.upsertSyncedThread(makeNativeSearchSnapshot(
            threadID: "thread-later",
            messageID: "msg-later",
            senderName: "Zelda",
            senderEmail: "duplicate@example.com",
            recipients: [],
            date: later
        ))
        try persistence.upsertSyncedThread(makeNativeSearchSnapshot(
            threadID: "thread-earlier",
            messageID: "msg-earlier",
            senderName: "Ada",
            senderEmail: "duplicate@example.com",
            recipients: [
                MessageRecipient(name: "Bravo", email: "bravo@example.com", kind: "to"),
            ],
            date: earlier
        ))
        let engine = NativeZenMailEngine(persistence: persistence)

        #expect(try await engine.searchContacts(query: "example.com") == [
            Contact(email: "duplicate@example.com", name: "Ada"),
            Contact(email: "bravo@example.com", name: "Bravo"),
        ])
    }

    @Test func parseSnoozeDateHandlesKnownPhrasesAndRejectsUnknownText() async throws {
        let engine = try NativeZenMailEngine(inMemory: true)
        let before = Date()

        let tomorrow = try #require(try await engine.parseSnoozeDate("tomorrow"))
        let nextWeek = try #require(try await engine.parseSnoozeDate("next week"))
        let inTwoHours = try #require(try await engine.parseSnoozeDate("in 2 hours"))

        #expect(tomorrow.timestamp > Int64(before.timeIntervalSince1970))
        #expect(nextWeek.timestamp > Int64(before.timeIntervalSince1970))
        #expect(inTwoHours.timestamp > Int64(before.timeIntervalSince1970))
        #expect(tomorrow.label.isEmpty == false)
        #expect(nextWeek.detail.isEmpty == false)
        #expect(inTwoHours.label.isEmpty == false)
        #expect(try await engine.parseSnoozeDate("someday maybe") == nil)
    }

    @Test func parseSnoozeDateRejectsLaterTodayWhenItWouldCrossMidnight() async throws {
        let calendar = Calendar.current
        let lateNight = calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 22, minute: 24))!
        let engine = NativeZenMailEngine(
            persistence: try MailPersistenceController(inMemory: true),
            now: { lateNight }
        )

        #expect(try await engine.parseSnoozeDate("later today") == nil)
    }

    @Test func parseSnoozeDateKeepsLaterTodayOnTheSameDayWhenPossible() async throws {
        let calendar = Calendar.current
        let morning = calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 10, minute: 24))!
        let engine = NativeZenMailEngine(
            persistence: try MailPersistenceController(inMemory: true),
            now: { morning }
        )

        let option = try #require(try await engine.parseSnoozeDate("later today"))
        let date = Date(timeIntervalSince1970: TimeInterval(option.timestamp))
        let parts = calendar.dateComponents([.day, .hour, .minute], from: date)
        #expect(parts.day == 1)
        #expect(parts.hour == 13)
        #expect(parts.minute == 0)
    }

    @Test func parseSnoozeDateSupportsSingularAndPluralRelativeUnits() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try #require(calendar.date(from: DateComponents(
            year: 2026, month: 7, day: 6, hour: 10, minute: 30
        )))
        let engine = NativeZenMailEngine(
            persistence: try MailPersistenceController(inMemory: true),
            now: { now }
        )

        let inOneHour = try #require(try await engine.parseSnoozeDate("in 1 hour"))
        let inTwoDays = try #require(try await engine.parseSnoozeDate("in 2 days"))

        #expect(inOneHour.label == "In 1 hour")
        #expect(inOneHour.timestamp == Int64(calendar.date(byAdding: .hour, value: 1, to: now)!.timeIntervalSince1970))
        #expect(inTwoDays.label == "In 2 days")
        #expect(inTwoDays.timestamp == Int64(calendar.date(byAdding: .day, value: 2, to: now)!.timeIntervalSince1970))
        #expect(try await engine.parseSnoozeDate("in 0 days") == nil)
        #expect(try await engine.parseSnoozeDate("in 2 weeks") == nil)
    }

    @Test func parseSnoozeDateUsesTheNextWeekdayAtEightInTheCurrentCalendar() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let monday = try #require(calendar.date(from: DateComponents(
            year: 2026, month: 7, day: 6, hour: 10, minute: 30
        )))
        let engine = NativeZenMailEngine(
            persistence: try MailPersistenceController(inMemory: true),
            now: { monday },
            calendar: calendar
        )

        let nextMonday = try #require(try await engine.parseSnoozeDate("Monday"))
        let date = Date(timeIntervalSince1970: TimeInterval(nextMonday.timestamp))
        let components = calendar.dateComponents([.year, .month, .day, .weekday, .hour], from: date)

        #expect(nextMonday.label == "Monday")
        #expect(components.weekday == 2)
        #expect(components.day == 13)
        #expect(components.hour == 8)
    }
}

private func makeNativeSearchSnapshot(
    threadID: String,
    messageID: String,
    senderName: String,
    senderEmail: String,
    recipients: [MessageRecipient],
    date: Date = Date(timeIntervalSince1970: 1_718_114_400)
) -> MailSyncThreadSnapshot {
    return MailSyncThreadSnapshot(
        accountID: "acct-1",
        threadID: threadID,
        historyID: "history-\(threadID)",
        subject: "Local contacts",
        snippet: "Local contacts",
        labels: ["INBOX"],
        categories: [],
        unread: false,
        starred: false,
        archived: false,
        lastMessageAt: date,
        messages: [
            MailSyncMessageSnapshot(
                gmailMessageID: messageID,
                threadID: threadID,
                rfcMessageID: "<\(messageID)@example.com>",
                inReplyTo: nil,
                references: [],
                senderName: senderName,
                senderEmail: senderEmail,
                recipients: recipients,
                date: date,
                subject: "Local contacts",
                bodyPreview: "Local contacts",
                bodyHTML: "<p>Local contacts</p>",
                bodyText: "Local contacts",
                sanitizedHTML: "<p>Local contacts</p>",
                labels: ["INBOX"]
            ),
        ],
        attachments: []
    )
}
