// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Parser Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

struct MailParserTests {
    @Test func parsesSimpleTextPlainMessage() throws {
        let message = try parseFixture("simple_text_plain")

        #expect(message.rfcMessageID == "<simple-1@example.test>")
        #expect(message.sender.name == "Ada Lovelace")
        #expect(message.sender.email == "ada@example.test")
        #expect(message.to == [ParsedRecipient(name: "Grace Hopper", email: "grace@example.test")])
        #expect(message.cc.isEmpty)
        #expect(message.bcc.isEmpty)
        #expect(message.subject == "Plain hello")
        #expect(message.date.timeIntervalSince1970 == 1_718_103_600)
        #expect(message.html == #"<pre style="white-space:pre-wrap; font:inherit; margin:0">Hello &amp; welcome"# + "\nLine two</pre>")
        #expect(message.attachments.isEmpty)
        #expect(message.cidReferences.isEmpty)
    }

    @Test func linkifiesPlainTextHTTPURLsAfterEscaping() throws {
        let message = try parsePlainText(
            "Visit https://example.com/path?x=1&safe=true and http://example.test/plain\nNo link: javascript:alert(1) <tag> > \"quote\" & raw"
        )

        #expect(message.html == #"<pre style="white-space:pre-wrap; font:inherit; margin:0">Visit <a href="https://example.com/path?x=1&amp;safe=true">https://example.com/path?x=1&amp;safe=true</a> and <a href="http://example.test/plain">http://example.test/plain</a>"# + "\nNo link: javascript:alert(1) &lt;tag&gt; &gt; &quot;quote&quot; &amp; raw</pre>")
    }

    @Test func prefersHTMLFromMultipartAlternative() throws {
        let message = try parseFixture("multipart_alternative")

        #expect(message.html == "<p>Hello <strong>HTML</strong></p>")
        #expect(message.cidReferences.isEmpty)
    }

    @Test func parsesNestedMixedMessageWithPDFAttachment() throws {
        let message = try parseFixture("nested_mixed_pdf")

        #expect(message.html == "<p>Invoice attached.</p>")
        #expect(message.attachments == [
            ParsedAttachment(
                attachmentId: "att-pdf-1",
                filename: "invoice.pdf",
                mimeType: "application/pdf",
                size: 2048,
                contentID: nil,
                isInline: false
            )
        ])
    }

    @Test func parsesInlineImageAndCIDReferences() throws {
        let message = try parseFixture("inline_image_cid")

        #expect(message.html == #"<p><img src="cid:chart-1@example.test"><img src="cid:logo-no-file@example.test"></p>"#)
        #expect(message.cidReferences == ["chart-1@example.test", "logo-no-file@example.test"])
        #expect(message.attachments == [
            ParsedAttachment(
                attachmentId: "img-1",
                filename: "chart.png",
                mimeType: "image/png",
                size: 512,
                contentID: "chart-1@example.test",
                isInline: true
            ),
            ParsedAttachment(
                attachmentId: "img-2",
                filename: "",
                mimeType: "image/png",
                size: 256,
                contentID: "logo-no-file@example.test",
                isInline: true
            )
        ])
    }

    @Test func parsesDeeplyNestedForwardedMessage() throws {
        let message = try parseFixture("deeply_nested_forwarded")

        #expect(message.inReplyTo == "<parent@example.test>")
        #expect(message.references == ["<root@example.test>", "<parent@example.test>"])
        #expect(message.html.contains("Forwarded body"))
    }

    @Test func fallsBackToInternalDateWhenMessageIDAndDateAreMissing() throws {
        let message = try parseFixture("missing_message_id")

        #expect(message.rfcMessageID == nil)
        #expect(message.date.timeIntervalSince1970 == 1_718_251_200)
    }

    @Test func decodesBase64URLWithoutPaddingAndWithURLSafeCharacters() throws {
        let message = try parseFixture("base64url_edge")

        #expect(message.html == "<p>URL safe? +/</p>")
    }

    @Test func handlesEmptyPartsAsEmptyBody() throws {
        let message = try parseFixture("empty_parts")

        #expect(message.html == "")
        #expect(message.attachments.isEmpty)
    }

    @Test func preservesReferencesOrder() throws {
        let message = try parseFixture("references_order")

        #expect(message.references == [
            "<first@example.test>",
            "<second@example.test>",
            "<third@example.test>",
        ])
    }

    @Test func readsHeadersCaseInsensitively() throws {
        let message = try parseFixture("case_insensitive_headers")

        #expect(message.rfcMessageID == "<case@example.test>")
        #expect(message.subject == "Case headers")
        #expect(message.sender.email == "case@example.test")
    }

    @Test func parsesReplyToSeparatelyFromVisibleRecipients() throws {
        let json = """
        {
          "id": "reply-to-message",
          "internalDate": "0",
          "payload": {
            "mimeType": "text/plain",
            "headers": [
              { "name": "From", "value": "Case Worker <case@example.test>" },
              { "name": "Reply-To", "value": "Case Desk <case-replies@example.test>" },
              { "name": "To", "value": "Reader <reader@example.test>" },
              { "name": "Cc", "value": "Counsel <counsel@example.test>" }
            ],
            "body": { "data": "SGVsbG8" }
          }
        }
        """
        let raw = try JSONDecoder().decode(GmailRawMessage.self, from: Data(json.utf8))

        let message = try GmailMessageParser().parse(raw)

        #expect(message.replyTo == [
            ParsedRecipient(name: "Case Desk", email: "case-replies@example.test")
        ])
        #expect(message.to == [
            ParsedRecipient(name: "Reader", email: "reader@example.test")
        ])
        #expect(message.cc == [
            ParsedRecipient(name: "Counsel", email: "counsel@example.test")
        ])
    }

    @Test func parsesInlineCalendarPartWithoutTreatingItAsMessageHTML() throws {
        let calendar = """
        BEGIN:VCALENDAR\r
        METHOD:REQUEST\r
        BEGIN:VEVENT\r
        UID:mail-invite\r
        DTSTART:20260101T100000Z\r
        DTEND:20260101T110000Z\r
        SUMMARY:Planning\r
        END:VEVENT\r
        END:VCALENDAR\r
        """
        let calendarData = Data(calendar.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let json = """
        {
          "id": "calendar-message",
          "internalDate": "0",
          "payload": {
            "mimeType": "multipart/mixed",
            "headers": [],
            "parts": [
              { "mimeType": "text/html", "body": { "data": "PHA-Qm9keTwvcD4" } },
              { "mimeType": "text/calendar; method=REQUEST", "filename": "invite.ics", "body": { "data": "\(calendarData)" } }
            ]
          }
        }
        """
        let raw = try JSONDecoder().decode(GmailRawMessage.self, from: Data(json.utf8))

        let message = try GmailMessageParser().parse(raw)

        #expect(message.html == "<p>Body</p>")
        #expect(message.calendarInvite?.uid == "mail-invite")
        #expect(message.calendarInvite?.summary == "Planning")
    }
}

private func parseFixture(_ name: String) throws -> ParsedMessage {
    let url = try #require(Bundle.module.url(
        forResource: name,
        withExtension: "json",
        subdirectory: "Fixtures/messages"
    ))
    let data = try Data(contentsOf: url)
    let raw = try JSONDecoder().decode(GmailRawMessage.self, from: data)
    return try GmailMessageParser().parse(raw)
}

private func parsePlainText(_ body: String) throws -> ParsedMessage {
    let encoded = Data(body.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let json = """
    {
      "id": "plain-link",
      "internalDate": "0",
      "payload": {
        "mimeType": "text/plain",
        "headers": [],
        "body": { "data": "\(encoded)" }
      }
    }
    """
    let raw = try JSONDecoder().decode(GmailRawMessage.self, from: Data(json.utf8))
    return try GmailMessageParser().parse(raw)
}
