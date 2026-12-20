// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Snooze Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

// MARK: - Preset math (mirrors the Svelte SnoozePicker semantics)

private let calendar = Calendar.current

/// Wednesday 2026-07-01 10:00 local time.
private var wednesdayMorning: Date {
    calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 10, minute: 24))!
}

@Test func laterTodayIsThreeHoursOnTheHour() {
    let date = SnoozePresets.laterToday(from: wednesdayMorning)
    let parts = calendar.dateComponents([.day, .hour, .minute], from: date)
    #expect(parts.day == 1)
    #expect(parts.hour == 13)
    #expect(parts.minute == 0)
}

@Test func tomorrowMorningIsNextDayAtEight() {
    let date = SnoozePresets.tomorrowMorning(from: wednesdayMorning)
    let parts = calendar.dateComponents([.day, .hour, .minute], from: date)
    #expect(parts.day == 2)
    #expect(parts.hour == 8)
    #expect(parts.minute == 0)
}

@Test func thisWeekendIsComingSaturdayAtEight() {
    let date = SnoozePresets.thisWeekend(from: wednesdayMorning)
    let parts = calendar.dateComponents([.day, .weekday, .hour], from: date)
    #expect(parts.weekday == 7) // Saturday
    #expect(parts.day == 4)     // Sat July 4
    #expect(parts.hour == 8)
}

@Test func thisWeekendOnASaturdayRollsToNextSaturday() {
    let saturday = calendar.date(from: DateComponents(year: 2026, month: 7, day: 4, hour: 9))!
    let date = SnoozePresets.thisWeekend(from: saturday)
    let parts = calendar.dateComponents([.day, .weekday], from: date)
    #expect(parts.weekday == 7)
    #expect(parts.day == 11) // a full week out, never "today"
}

@Test func nextWeekIsComingMondayAtEight() {
    let date = SnoozePresets.nextWeek(from: wednesdayMorning)
    let parts = calendar.dateComponents([.day, .weekday, .hour], from: date)
    #expect(parts.weekday == 2) // Monday
    #expect(parts.day == 6)     // Mon July 6
    #expect(parts.hour == 8)
}

@Test func nextWeekOnAMondayRollsToNextMonday() {
    let monday = calendar.date(from: DateComponents(year: 2026, month: 7, day: 6, hour: 9))!
    let date = SnoozePresets.nextWeek(from: monday)
    #expect(calendar.dateComponents([.day], from: date).day == 13)
}

@Test func quickOptionsIncludeLaterTodayOnlyBeforeFivePM() {
    let morning = SnoozePresets.quickOptions(now: wednesdayMorning)
    #expect(morning.first?.label == "Later today")
    #expect(morning.count == 4)

    let evening = calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, hour: 17, minute: 5))!
    let late = SnoozePresets.quickOptions(now: evening)
    #expect(late.first?.label == "Tomorrow morning")
    #expect(late.count == 3)
}

/// Every keystroke restarts the parse. The picker used to clear its rows
/// first, so the list blanked (and the panel jumped) on every character even
/// when the new text still parsed to the same time.
@Test func latestParseStaysOnScreenWhileTheNextKeystrokeParses() {
    let inTwoHours = SnoozeOption(
        timestamp: 1_780_000_000,
        label: "In 2 hours",
        detail: "Thu, 10:00 AM"
    )
    let landed = SnoozeQueryResolution(query: "in 2 hours", option: inTwoHours)

    #expect(SnoozeQueryResolution.rows(for: "in 2 hours", latest: landed, presets: []) == [inTwoHours])
    // "in 2 hours" -> "in 2 hours " / "in 2 hour": parse for the new text still in flight.
    #expect(SnoozeQueryResolution.rows(for: "in 2 hour", latest: landed, presets: []) == [inTwoHours])
    #expect(!SnoozeQueryResolution.showsNoMatch(for: "in 2 hour", latest: landed))
}

@Test func emptyQueryShowsPresetsAndNothingParsedYetShowsNoRows() {
    let preset = SnoozeOption(timestamp: 1, label: "Tomorrow morning", detail: "Thu, 8:00 AM")
    let landed = SnoozeQueryResolution(query: "tomorrow", option: preset)

    #expect(SnoozeQueryResolution.rows(for: "", latest: landed, presets: [preset]) == [preset])
    #expect(SnoozeQueryResolution.rows(for: "t", latest: nil, presets: [preset]).isEmpty)
    #expect(!SnoozeQueryResolution.showsNoMatch(for: "t", latest: nil))
}

@Test func noMatchIsShownOnlyAfterAParseLandedWithoutAnOption() {
    let noMatch = SnoozeQueryResolution(query: "not a date", option: nil)

    #expect(SnoozeQueryResolution.rows(for: "not a date", latest: noMatch, presets: []).isEmpty)
    #expect(SnoozeQueryResolution.showsNoMatch(for: "not a date", latest: noMatch))
    // Kept (not flickered off) while the next keystroke parses.
    #expect(SnoozeQueryResolution.showsNoMatch(for: "not a date x", latest: noMatch))
    #expect(!SnoozeQueryResolution.showsNoMatch(for: "", latest: noMatch))
}

// MARK: - Store behavior

/// Engine spy that records snooze calls; every other member uses the
/// protocol's benign defaults or preview data.
private final class SnoozeSpyEngine: ZenMailEngine, @unchecked Sendable {
    var snoozed: [(threadID: String, until: Int64)] = []

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { PreviewData.threads(for: mailbox) }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func snooze(threadID: String, until: Int64) async throws {
        snoozed.append((threadID, until))
    }
}

@Test func snoozeSelectedRemovesThreadAndCallsEngineWithTimestamp() async {
    let engine = SnoozeSpyEngine()
    let store = makeTestMailStore(engine: engine)
    await store.load()

    let target = store.selectedThreadID
    let before = store.threads.count
    _ = await store.snoozeSelected(until: 1_780_000_000).value

    // The symptom of the old bug: "snooze" archived instead of snoozing.
    // Prove the thread leaves the list AND the backend got a *snooze* with
    // the chosen wake-up time — not an archive.
    #expect(store.threads.count == before - 1)
    #expect(store.threads.allSatisfy { $0.id != target })
    #expect(engine.snoozed.count == 1)
    #expect(engine.snoozed.first?.threadID == target)
    #expect(engine.snoozed.first?.until == 1_780_000_000)
}

@Test func snoozeSelectedAdvancesSelectionLikeArchive() async {
    let store = makeTestMailStore(engine: SnoozeSpyEngine())
    await store.load()

    let first = store.selectedThreadID
    _ = await store.snoozeSelected(until: 1_780_000_000).value

    #expect(store.selectedThreadID != first)
    #expect(store.selectedThreadID != nil)
}

@Test func zenSnoozeCountsAsActioned() async {
    let store = makeTestMailStore(engine: SnoozeSpyEngine())
    await store.load()
    store.startZenSession()

    _ = await store.zenSnooze(until: 1_780_000_000).value

    #expect(store.zenActioned == 1)
}

@Test func snoozeWithNoSelectionIsANoOp() async {
    let engine = SnoozeSpyEngine()
    let store = makeTestMailStore(engine: engine)
    // No load — nothing selected.
    _ = await store.snoozeSelected(until: 1_780_000_000).value

    #expect(engine.snoozed.isEmpty)
}
