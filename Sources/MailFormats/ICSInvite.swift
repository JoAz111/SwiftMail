// SPDX-License-Identifier: MIT

import Foundation

package enum ICSInviteMethod: String, Codable, Equatable, Sendable {
    case request = "REQUEST"
    case cancel = "CANCEL"
}

package enum ICSParticipationStatus: String, Codable, Equatable, Sendable {
    case needsAction = "NEEDS-ACTION"
    case accepted = "ACCEPTED"
    case declined = "DECLINED"
    case tentative = "TENTATIVE"
    case delegated = "DELEGATED"
}

package struct ICSParticipant: Codable, Equatable, Sendable {
    package let name: String?
    package let email: String
    package let participationStatus: ICSParticipationStatus?
    package let responseRequested: Bool

    package init(name: String?, email: String, participationStatus: ICSParticipationStatus?, responseRequested: Bool) {
        self.name = name
        self.email = email
        self.participationStatus = participationStatus
        self.responseRequested = responseRequested
    }
}

package struct ICSInvite: Codable, Equatable, Sendable {
    package let method: ICSInviteMethod
    package let uid: String
    package let sequence: Int
    package let summary: String
    package let location: String?
    package let details: String?
    package let organizer: ICSParticipant?
    package let attendees: [ICSParticipant]
    package let start: Date
    package let end: Date
    package let isAllDay: Bool
    package let timeZoneIdentifier: String
    /// The already-bounded source used only for an explicit system handoff or
    /// standards-compliant RSVP construction. It is never rendered as HTML.
    package let sourceData: Data
}

/// A deliberately bounded RFC 5545 projection for mail invitation cards.
/// It unfolds content lines, reads the first VEVENT, and rejects unsupported
/// or malformed date/time values instead of guessing sender intent.
package struct ICSInviteParser {
    private static let maximumBytes = 256 * 1_024
    private static let maximumLines = 4_096
    private static let maximumLineBytes = 8 * 1_024

    private struct Property {
        let name: String
        let parameters: [String: String]
        let value: String
    }

    private struct ParsedDate {
        let date: Date
        let allDay: Bool
        let identifier: String
    }

    private let defaultTimeZone: TimeZone

    package init(defaultTimeZone: TimeZone = .current) {
        self.defaultTimeZone = defaultTimeZone
    }

    package func parse(_ data: Data) -> ICSInvite? {
        guard !data.isEmpty,
              data.count <= Self.maximumBytes,
              let source = String(data: data, encoding: .utf8),
              let lines = unfoldedLines(source)
        else { return nil }

        var method: ICSInviteMethod?
        var event: [Property] = []
        var inEvent = false
        var completedEvent = false
        var nestedDepth = 0

        for line in lines {
            guard let property = parseProperty(line) else { return nil }
            if !inEvent, property.name == "METHOD" {
                method = ICSInviteMethod(rawValue: property.value.uppercased())
            }
            if property.name == "BEGIN", property.value.caseInsensitiveCompare("VEVENT") == .orderedSame {
                guard !completedEvent else { continue }
                inEvent = true
                continue
            }
            guard inEvent else { continue }
            if property.name == "BEGIN" {
                nestedDepth += 1
                continue
            }
            if property.name == "END" {
                if nestedDepth > 0 {
                    nestedDepth -= 1
                    continue
                }
                guard property.value.caseInsensitiveCompare("VEVENT") == .orderedSame else {
                    return nil
                }
                inEvent = false
                completedEvent = true
                continue
            }
            if nestedDepth == 0 { event.append(property) }
        }

        guard completedEvent, let method else { return nil }
        return makeInvite(method, event: event, data: data)
    }

    private func makeInvite(_ method: ICSInviteMethod, event: [Property], data: Data) -> ICSInvite? {
        guard let uid = first("UID", in: event)?.value.trimmingCharacters(in: .whitespaces),
              !uid.isEmpty,
              let startProperty = first("DTSTART", in: event),
              let start = parseDate(startProperty),
              let endProperty = first("DTEND", in: event),
              let end = parseDate(endProperty),
              start.allDay == end.allDay,
              end.date > start.date
        else { return nil }

        let summary = first("SUMMARY", in: event).map { unescapeText($0.value) } ?? "Invitation"
        let location = nonempty(first("LOCATION", in: event).map { unescapeText($0.value) })
        let details = nonempty(first("DESCRIPTION", in: event).map { unescapeText($0.value) })
        let sequence = first("SEQUENCE", in: event).flatMap { Int($0.value) } ?? 0
        guard sequence >= 0 else { return nil }

        return ICSInvite(
            method: method,
            uid: uid,
            sequence: sequence,
            summary: summary,
            location: location,
            details: details,
            organizer: first("ORGANIZER", in: event).flatMap(participant),
            attendees: event.filter { $0.name == "ATTENDEE" }.compactMap(participant),
            start: start.date,
            end: end.date,
            isAllDay: start.allDay,
            timeZoneIdentifier: start.identifier,
            sourceData: data
        )
    }

    private func unfoldedLines(_ source: String) -> [String]? {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var unfolded: [String] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            guard line.utf8.count <= Self.maximumLineBytes else { return nil }
            if line.first == " " || line.first == "\t" {
                guard !unfolded.isEmpty else { return nil }
                unfolded[unfolded.count - 1] += line.dropFirst()
            } else if !line.isEmpty {
                unfolded.append(line)
                guard unfolded.count <= Self.maximumLines else { return nil }
            }
        }
        return unfolded
    }

    private func parseProperty(_ line: String) -> Property? {
        guard let colon = firstDelimiter(":", in: line) else { return nil }
        let header = String(line[..<colon])
        let value = String(line[line.index(after: colon)...])
        let fields = splitOutsideQuotes(header, separator: ";")
        guard let rawName = fields.first else { return nil }
        let name = rawName.uppercased()
        guard !name.isEmpty else { return nil }
        var parameters: [String: String] = [:]
        for field in fields.dropFirst() {
            guard let equals = field.firstIndex(of: "=") else { return nil }
            let key = field[..<equals].uppercased()
            var parameterValue = String(field[field.index(after: equals)...])
            if parameterValue.first == "\"", parameterValue.last == "\"", parameterValue.count >= 2 {
                parameterValue.removeFirst()
                parameterValue.removeLast()
            }
            parameters[key] = parameterValue
        }
        return Property(name: name, parameters: parameters, value: value)
    }

    private func parseDate(_ property: Property) -> ParsedDate? {
        let valueType = property.parameters["VALUE"]?.uppercased()
        if valueType == "DATE" || (valueType == nil && property.value.count == 8) {
            guard let components = dateComponents(property.value, allDay: true) else { return nil }
            let zone = TimeZone(secondsFromGMT: 0)!
            return strictDate(components, timeZone: zone).map {
                ParsedDate(date: $0, allDay: true, identifier: "UTC")
            }
        }

        let isUTC = property.value.hasSuffix("Z")
        let rawValue = isUTC ? String(property.value.dropLast()) : property.value
        guard let components = dateComponents(rawValue, allDay: false) else { return nil }
        let zone: TimeZone
        if isUTC {
            zone = TimeZone(secondsFromGMT: 0)!
        } else if let identifier = property.parameters["TZID"] {
            guard let resolved = TimeZone(identifier: identifier) else { return nil }
            zone = resolved
        } else {
            zone = defaultTimeZone
        }
        return strictDate(components, timeZone: zone).map {
            ParsedDate(
                date: $0,
                allDay: false,
                identifier: isUTC ? "UTC" : zone.identifier
            )
        }
    }

    private func dateComponents(_ value: String, allDay: Bool) -> DateComponents? {
        let expectedCount = allDay ? 8 : 15
        guard value.count == expectedCount else { return nil }
        let characters = Array(value)
        if !allDay, characters[8] != "T" { return nil }
        func number(_ range: Range<Int>) -> Int? {
            Int(String(characters[range]))
        }
        var components = DateComponents()
        components.year = number(0..<4)
        components.month = number(4..<6)
        components.day = number(6..<8)
        if !allDay {
            components.hour = number(9..<11)
            components.minute = number(11..<13)
            components.second = number(13..<15)
        }
        guard components.year != nil, components.month != nil, components.day != nil,
              allDay || (components.hour != nil && components.minute != nil && components.second != nil)
        else { return nil }
        return components
    }

    private func strictDate(_ components: DateComponents, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: components) else { return nil }
        let fields: Set<Calendar.Component> = components.hour == nil
            ? [.year, .month, .day]
            : [.year, .month, .day, .hour, .minute, .second]
        let roundTrip = calendar.dateComponents(fields, from: date)
        for field in fields where roundTrip.value(for: field) != components.value(for: field) {
            return nil
        }
        return date
    }

    private func participant(_ property: Property) -> ICSParticipant? {
        var address = property.value.trimmingCharacters(in: .whitespaces)
        if address.lowercased().hasPrefix("mailto:") { address.removeFirst("mailto:".count) }
        guard !address.isEmpty, address.contains("@") else { return nil }
        return ICSParticipant(
            name: nonempty(property.parameters["CN"]),
            email: address.lowercased(),
            participationStatus: property.parameters["PARTSTAT"]
                .flatMap { ICSParticipationStatus(rawValue: $0.uppercased()) },
            responseRequested: property.parameters["RSVP"]?.caseInsensitiveCompare("TRUE") == .orderedSame
        )
    }

    private func first(_ name: String, in properties: [Property]) -> Property? {
        properties.first { $0.name == name }
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func unescapeText(_ value: String) -> String {
        var output = ""
        var escaped = false
        for character in value {
            if escaped {
                switch character {
                case "n", "N": output.append("\n")
                case "\\", ",", ";": output.append(character)
                default:
                    output.append("\\")
                    output.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                output.append(character)
            }
        }
        if escaped { output.append("\\") }
        return output
    }

    private func firstDelimiter(_ delimiter: Character, in value: String) -> String.Index? {
        var quoted = false
        for index in value.indices {
            if value[index] == "\"" { quoted.toggle() }
            if value[index] == delimiter, !quoted { return index }
        }
        return nil
    }

    private func splitOutsideQuotes(_ value: String, separator: Character) -> [String] {
        var parts: [String] = []
        var start = value.startIndex
        var quoted = false
        for index in value.indices {
            if value[index] == "\"" { quoted.toggle() }
            if value[index] == separator, !quoted {
                parts.append(String(value[start..<index]))
                start = value.index(after: index)
            }
        }
        parts.append(String(value[start...]))
        return parts
    }
}
