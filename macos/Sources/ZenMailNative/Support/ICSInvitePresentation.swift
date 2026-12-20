// SPDX-License-Identifier: MIT
//
// This file provides shared ICS Invite Presentation helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

/// Locale-aware native text derived from the bounded calendar projection.
/// Keeping this separate from SwiftUI makes sender-controlled values and date
/// formatting independently testable.
struct ICSInvitePresentation: Equatable, Sendable {
    let title: String
    let startText: String
    let endText: String
    let locationText: String?
    let organizerText: String?
    let detailsText: String?
    let statusText: String?

    init(
        invite: ICSInvite,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        let style = Date.FormatStyle(
            date: .abbreviated,
            time: invite.isAllDay ? .omitted : .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: timeZone
        )
        let displayedEnd = invite.isAllDay
            ? calendar.date(byAdding: .day, value: -1, to: invite.end) ?? invite.end
            : invite.end

        title = invite.summary
        startText = invite.start.formatted(style)
        endText = displayedEnd.formatted(style)
        locationText = invite.location
        detailsText = invite.details
        statusText = invite.method == .cancel ? "Cancelled" : nil
        if let organizer = invite.organizer {
            organizerText = organizer.name.map { "\($0) (\(organizer.email))" } ?? organizer.email
        } else {
            organizerText = nil
        }
    }
}

enum CalendarInviteFileWriterError: Error, Equatable, Sendable {
    case invalidSource
}

/// Writes the bounded original invitation to a private temporary file. The UI
/// calls this only from the explicit “Add to Calendar” action, then asks
/// `NSWorkspace` to open the returned URL.
struct CalendarInviteFileWriter {
    private static let maximumBytes = 256 * 1_024

    let directory: URL
    private let fileManager: FileManager

    init(
        directory: URL = FileManager.default.temporaryDirectory
            .appending(path: "ZenMailCalendarInvites", directoryHint: .isDirectory),
        fileManager: FileManager = .default
    ) {
        self.directory = directory
        self.fileManager = fileManager
    }

    func write(_ invite: ICSInvite, identifier: UUID = UUID()) throws -> URL {
        guard !invite.sourceData.isEmpty,
              invite.sourceData.count <= Self.maximumBytes else {
            throw CalendarInviteFileWriterError.invalidSource
        }
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let url = directory.appending(
            path: "invite-\(identifier.uuidString.lowercased()).ics",
            directoryHint: .notDirectory
        )
        try invite.sourceData.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }
}
