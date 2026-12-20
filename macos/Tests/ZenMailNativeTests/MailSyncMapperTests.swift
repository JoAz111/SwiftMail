// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Sync Mapper Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

struct MailSyncMapperTests {
    @Test func mapperBuildsThreadSnapshotFromRawThread() throws {
        let raw = try decodeRawThreadFixture("inline_image_cid")
        let snapshot = try MailSyncMapper().snapshot(from: raw, accountID: "acct-1", fetchEpoch: 1)

        #expect(snapshot.accountID == "acct-1")
        #expect(snapshot.threadID == "thread-inline")
        #expect(snapshot.unread == true)
        #expect(snapshot.archived == false)
        #expect(snapshot.categories == ["Priority"])
        #expect(snapshot.messages.map(\.gmailMessageID) == ["msg-inline"])
        #expect(snapshot.messages.first?.rfcMessageID == "<inline@example.test>")
        #expect(snapshot.attachments.count == 2)
    }

    @Test func mapperCarriesCalendarInviteIntoMessageSnapshot() throws {
        let raw = try calendarRawThread()

        let snapshot = try MailSyncMapper().snapshot(from: raw, accountID: "acct-1", fetchEpoch: 1)

        #expect(snapshot.messages.first?.calendarInvite?.uid == "planning-uid")
        #expect(snapshot.messages.first?.calendarInvite?.summary == "Planning")
    }

    @Test func mapperPersistsToCcBccAndReplyToInTheMessageEnvelope() throws {
        let json = """
        {
          "id": "recipient-thread",
          "messages": [{
            "id": "recipient-message",
            "internalDate": "0",
            "labelIds": ["INBOX"],
            "payload": {
              "mimeType": "text/plain",
              "headers": [
                { "name": "From", "value": "Lawyer <lawyer@example.test>" },
                { "name": "Reply-To", "value": "Case Desk <case@example.test>" },
                { "name": "To", "value": "Client <client@example.test>" },
                { "name": "Cc", "value": "Counsel <counsel@example.test>" },
                { "name": "Bcc", "value": "Archive <archive@example.test>" },
                { "name": "Subject", "value": "Case update" }
              ],
              "body": { "data": "SGVsbG8" }
            }
          }]
        }
        """
        let raw = try JSONDecoder().decode(GmailRawThread.self, from: Data(json.utf8))

        let snapshot = try MailSyncMapper().snapshot(from: raw, accountID: "acct-1", fetchEpoch: 1)
        let recipients = try #require(snapshot.messages.first?.recipients)

        #expect(recipients.map(\.kind) == ["to", "cc", "bcc", "reply-to"])
        #expect(recipients.map(\.email) == [
            "client@example.test",
            "counsel@example.test",
            "archive@example.test",
            "case@example.test",
        ])
    }

}

private func calendarRawThread() throws -> GmailRawThread {
    let calendar = """
    BEGIN:VCALENDAR
    METHOD:REQUEST
    BEGIN:VEVENT
    UID:planning-uid
    DTSTART:20260101T100000Z
    DTEND:20260101T110000Z
    SUMMARY:Planning
    END:VEVENT
    END:VCALENDAR
    """
    let encoded = Data(calendar.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let json = """
    {
      "id": "calendar-thread",
      "messages": [{
        "id": "calendar-message",
        "internalDate": "0",
        "labelIds": ["INBOX"],
        "payload": {
          "mimeType": "multipart/alternative",
          "headers": [{ "name": "Subject", "value": "Planning" }],
          "parts": [
            { "mimeType": "text/plain", "body": { "data": "UGxhbm5pbmc" } },
            { "mimeType": "text/calendar; method=REQUEST", "body": { "data": "\(encoded)" } }
          ]
        }
      }]
    }
    """
    return try JSONDecoder().decode(GmailRawThread.self, from: Data(json.utf8))
}

private func decodeRawThreadFixture(
    _ name: String,
    labels: [String] = ["INBOX", "UNREAD", "CATEGORY_PERSONAL"]
) throws -> GmailRawThread {
    let url = try #require(Bundle.module.url(
        forResource: name,
        withExtension: "json",
        subdirectory: "Fixtures/messages"
    ))
    let data = try Data(contentsOf: url)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var message = json
    message["labelIds"] = labels
    let threadJSON: [String: Any] = [
        "id": "thread-inline",
        "historyId": "history-inline",
        "messages": [message],
    ]
    let threadData = try JSONSerialization.data(withJSONObject: threadJSON)
    return try JSONDecoder().decode(GmailRawThread.self, from: threadData)
}
