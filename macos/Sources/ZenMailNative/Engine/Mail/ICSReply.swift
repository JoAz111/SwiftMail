// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine ICS Reply layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import Foundation

enum ICSRSVPResponse: String, Codable, Equatable, Sendable {
    case accepted = "ACCEPTED"
    case tentative = "TENTATIVE"
    case declined = "DECLINED"
}

enum ICSReplyBuilderError: Error, Equatable, Sendable {
    case missingOrganizer
    case invalidAttendee
    case invalidReply
}

/// Builds the small RFC 5545 METHOD:REPLY body used by RSVP email. Dates are
/// projected in UTC (or DATE form for all-day events), avoiding custom time
/// zone arithmetic while preserving the event UID and sequence.
enum ICSReplyBuilder {
    static let maximumBytes = 256 * 1_024

    static func build(
        invite: ICSInvite,
        attendeeEmail: String,
        attendeeName: String?,
        response: ICSRSVPResponse
    ) throws -> Data {
        guard let organizer = invite.organizer,
              isSafeMailbox(organizer.email) else {
            throw ICSReplyBuilderError.missingOrganizer
        }
        guard isSafeMailbox(attendeeEmail) else {
            throw ICSReplyBuilderError.invalidAttendee
        }

        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//SwiftMail//Calendar RSVP//EN",
            "METHOD:REPLY",
            "BEGIN:VEVENT",
            "UID:\(escapeText(invite.uid))",
            "SEQUENCE:\(invite.sequence)",
            dateLine(name: "DTSTART", date: invite.start, allDay: invite.isAllDay),
            dateLine(name: "DTEND", date: invite.end, allDay: invite.isAllDay),
            "ORGANIZER:mailto:\(organizer.email)",
        ]
        var attendee = "ATTENDEE"
        if let attendeeName, !attendeeName.isEmpty {
            attendee += ";CN=\(escapeParameter(attendeeName))"
        }
        attendee += ";PARTSTAT=\(response.rawValue):mailto:\(attendeeEmail)"
        lines.append(attendee)
        lines.append(contentsOf: ["END:VEVENT", "END:VCALENDAR"])

        let source = lines.flatMap(fold).joined(separator: "\r\n") + "\r\n"
        let data = Data(source.utf8)
        guard isValid(data) else { throw ICSReplyBuilderError.invalidReply }
        return data
    }

    static func isValid(_ data: Data) -> Bool {
        guard !data.isEmpty,
              data.count <= maximumBytes,
              let source = String(data: data, encoding: .utf8) else { return false }
        return source.hasPrefix("BEGIN:VCALENDAR\r\n")
            && source.contains("\r\nMETHOD:REPLY\r\n")
            && source.contains("\r\nBEGIN:VEVENT\r\n")
            && source.hasSuffix("\r\nEND:VCALENDAR\r\n")
    }

    private static func dateLine(name: String, date: Date, allDay: Bool) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = allDay ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'"
        return allDay
            ? "\(name);VALUE=DATE:\(formatter.string(from: date))"
            : "\(name):\(formatter.string(from: date))"
    }

    private static func isSafeMailbox(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= 1_024
            && value.contains("@")
            && !value.contains(where: { $0.isWhitespace || $0.isNewline || $0.isASCII && $0.asciiValue! < 0x20 })
    }

    private static func escapeText(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func escapeParameter(_ value: String) -> String {
        escapeText(value).replacingOccurrences(of: ":", with: "\\:")
    }

    /// RFC 5545 recommends 75-octet content lines. Continuation whitespace is
    /// included in that bound and UTF-8 scalars are never split.
    private static func fold(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var limit = 75
        for character in line {
            let bytes = String(character).utf8.count
            if !current.isEmpty, current.utf8.count + bytes > limit {
                result.append(current)
                current = " "
                limit = 75
            }
            current.append(character)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
