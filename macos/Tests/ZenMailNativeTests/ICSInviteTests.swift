// SPDX-License-Identifier: MIT
//
// This file contains executable tests for ICS Invite Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

struct ICSInviteTests {
    @Test func parsesFoldedEscapedGoogleRequestAcrossDST() throws {
        let fixture = try calendarFixture("google_request")
        let invite = try #require(ICSInviteParser().parse(fixture))

        #expect(invite.method == .request)
        #expect(invite.uid == "google-request@example.test")
        #expect(invite.sequence == 2)
        #expect(invite.summary == "Roadmap, phase 2")
        #expect(invite.location == "Room; East")
        #expect(invite.details == "Line one\nLine two that is intentionally long andfolded safely")
        #expect(invite.organizer == ICSParticipant(
            name: "Ada Lovelace",
            email: "ada@example.test",
            participationStatus: nil,
            responseRequested: false
        ))
        #expect(invite.attendees == [ICSParticipant(
            name: "Jordan",
            email: "jordan@example.test",
            participationStatus: .needsAction,
            responseRequested: true
        )])
        #expect(invite.timeZoneIdentifier == "America/New_York")
        #expect(invite.isAllDay == false)
        // The local wall clock jumps from 01:59 to 03:00 on this date.
        #expect(invite.end.timeIntervalSince(invite.start) == 3_600)
        #expect(invite.sourceData == fixture)
        #expect(try JSONDecoder().decode(ICSInvite.self, from: JSONEncoder().encode(invite)) == invite)
    }

    @Test func parsesOutlookStyleCancellationWithUTCValues() throws {
        let invite = try #require(ICSInviteParser().parse(try calendarFixture("outlook_cancel")))

        #expect(invite.method == .cancel)
        #expect(invite.uid == "outlook-cancel@example.test")
        #expect(invite.sequence == 4)
        #expect(invite.summary == "Cancelled review")
        #expect(invite.timeZoneIdentifier == "UTC")
        #expect(invite.end.timeIntervalSince(invite.start) == 1_800)
        #expect(invite.organizer?.name == "Grace Hopper")
        #expect(invite.organizer?.email == "grace@example.test")
    }

    @Test func allDayEndRemainsExclusiveAndUsesGregorianCalendar() throws {
        let invite = try #require(ICSInviteParser().parse(try calendarFixture("all_day_request")))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        #expect(invite.isAllDay)
        #expect(calendar.dateComponents([.year, .month, .day], from: invite.start)
            == DateComponents(year: 2026, month: 12, day: 24))
        #expect(calendar.dateComponents([.year, .month, .day], from: invite.end)
            == DateComponents(year: 2026, month: 12, day: 26))
    }

    @Test func malformedUnknownZoneAndOversizedInputFailClosed() throws {
        #expect(ICSInviteParser().parse(try calendarFixture("malformed")) == nil)
        #expect(ICSInviteParser().parse(Data(repeating: 65, count: 256 * 1_024 + 1)) == nil)
        #expect(ICSInviteParser().parse(Data("not a calendar".utf8)) == nil)
    }

    @Test func projectsOnlyTheFirstEvent() {
        let source = """
        BEGIN:VCALENDAR\r
        METHOD:REQUEST\r
        BEGIN:VEVENT\r
        UID:first\r
        DTSTART:20260101T100000Z\r
        DTEND:20260101T110000Z\r
        SUMMARY:First\r
        END:VEVENT\r
        BEGIN:VEVENT\r
        UID:second\r
        DTSTART:20260102T100000Z\r
        DTEND:20260102T110000Z\r
        SUMMARY:Second\r
        END:VEVENT\r
        END:VCALENDAR\r
        """

        #expect(ICSInviteParser().parse(Data(source.utf8))?.uid == "first")
    }

    @Test func presentationUsesExplicitLocaleCalendarAndTimeZone() throws {
        let invite = try #require(ICSInviteParser().parse(Data("""
        BEGIN:VCALENDAR
        METHOD:REQUEST
        BEGIN:VEVENT
        UID:presentation
        DTSTART:20260101T100000Z
        DTEND:20260101T110000Z
        SUMMARY:Planning & review
        LOCATION:Room A
        ORGANIZER;CN=Ada:mailto:ada@example.test
        END:VEVENT
        END:VCALENDAR
        """.utf8)))
        let presentation = ICSInvitePresentation(
            invite: invite,
            locale: Locale(identifier: "en_US"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        #expect(presentation.title == "Planning & review")
        #expect(presentation.startText.contains("Jan 1, 2026"))
        #expect(presentation.startText.contains("10:00"))
        #expect(presentation.endText.contains("11:00"))
        #expect(presentation.organizerText == "Ada (ada@example.test)")
        #expect(presentation.statusText == nil)
    }

    @Test func explicitCalendarHandoffWritesExactPrivateICSFile() throws {
        let invite = try #require(ICSInviteParser().parse(try calendarFixture("google_request")))
        let root = FileManager.default.temporaryDirectory
            .appending(path: "CalendarInviteFileWriterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = try CalendarInviteFileWriter(directory: root).write(
            invite,
            identifier: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!
        )

        #expect(url.pathExtension == "ics")
        #expect(try Data(contentsOf: url) == invite.sourceData)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func replyBuilderRejectsHeaderInjectionAndFoldsUTF8Lines() throws {
        let invite = try #require(ICSInviteParser().parse(try calendarFixture("google_request")))
        #expect(throws: ICSReplyBuilderError.invalidAttendee) {
            _ = try ICSReplyBuilder.build(
                invite: invite,
                attendeeEmail: "jordan@example.test\r\nX-Evil: yes",
                attendeeName: nil,
                response: .declined
            )
        }

        let reply = try ICSReplyBuilder.build(
            invite: invite,
            attendeeEmail: "jordan@example.test",
            attendeeName: String(repeating: "東京", count: 30),
            response: .tentative
        )
        let source = try #require(String(data: reply, encoding: .utf8))
        #expect(source.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        #expect(source.contains("PARTSTAT=TENTATIVE"))
    }
}

private func calendarFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(
        forResource: name,
        withExtension: "ics",
        subdirectory: "Fixtures/calendar"
    ))
    return try Data(contentsOf: url)
}
