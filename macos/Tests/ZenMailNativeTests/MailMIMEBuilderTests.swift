// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail MIME Builder Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func draftLifecycleMessageIDIsStableOpaqueAndLifecycleSpecific() throws {
    let accountID = "person@example.com"
    let draftID = "local/draft-123"
    let createdAt = Date(timeIntervalSince1970: 1_721_234_567.125)

    let first = DraftLifecycleMessageID.make(
        accountID: accountID,
        draftID: draftID,
        createdAt: createdAt
    )
    let reproduced = DraftLifecycleMessageID.make(
        accountID: accountID,
        draftID: draftID,
        createdAt: createdAt
    )
    let nextLifecycle = DraftLifecycleMessageID.make(
        accountID: accountID,
        draftID: draftID,
        createdAt: createdAt.addingTimeInterval(1)
    )

    #expect(first == reproduced)
    #expect(first != nextLifecycle)
    #expect(first.range(
        of: #"^<[A-Za-z0-9._-]+@[A-Za-z0-9.-]+>$"#,
        options: .regularExpression
    ) != nil)
    #expect(first.contains(accountID) == false)
    #expect(first.contains(draftID) == false)
}

@Test func explicitMessageIDSurvivesEveryDraftWriteShape() throws {
    let messageID = DraftLifecycleMessageID.make(
        accountID: "private-account-id",
        draftID: "private-draft-id",
        createdAt: Date(timeIntervalSince1970: 1_721_234_567)
    )
    let writeShapes = ["create", "update", "send-via-draft update", "terminal raw send"]

    for (index, writeShape) in writeShapes.enumerated() {
        let built = try MailMIMEBuilder.build(
            authenticated(
            OutgoingEmail(
                to: ["friend@example.com"],
                subject: writeShape,
                bodyHTML: "<p>Draft content</p>"
            ),
                senderEmail: "me@example.com"
            ),
            existingReferences: [],
            now: Date(timeIntervalSince1970: 1_721_234_567),
            idSeed: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index + 1)")!,
            rfcMessageID: messageID
        )
        let mime = try decodedRaw(built.rawBase64URL)

        #expect(built.rfcMessageID == messageID)
        #expect(mime.contains("Message-ID: \(messageID)\r\n"))
        #expect(mime.contains("private-account-id") == false)
        #expect(mime.contains("private-draft-id") == false)
    }
}

@Test func multipartMixedRoundTripsAttachmentBytesWithRfc2231Filename() throws {
    let bytes = Data((0 ..< 257).map { UInt8($0 % 251) })
    let attachment = OutgoingAttachment(
        id: "opaque",
        filename: "../../résumé\r\nX-Evil: yes.pdf",
        mimeType: "application/pdf",
        byteCount: Int64(bytes.count)
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Files",
            bodyHTML: "<p>Attached</p>",
            attachments: [attachment]
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000222")!,
        attachmentData: { _ in bytes }
    )
    let mime = try decodedRaw(built.rawBase64URL)
    let attachmentPart = try #require(mime.components(separatedBy: "Content-Disposition: attachment;").last)
    let encodedBody = try #require(attachmentPart.components(separatedBy: "\r\n\r\n").dropFirst().first)
        .components(separatedBy: "\r\n--").first ?? ""
    let lines = encodedBody.components(separatedBy: "\r\n").filter { !$0.isEmpty }

    #expect(mime.contains("Content-Type: multipart/mixed; boundary=\"zenmail-00000000-0000-0000-0000-000000000222\""))
    #expect(mime.contains("filename*=UTF-8''r%C3%A9sum%C3%A9__X-Evil%3A%20yes.pdf"))
    #expect(mime.contains("../../") == false)
    #expect(mime.contains("\r\nX-Evil: yes.pdf") == false)
    #expect(lines.allSatisfy { $0.count <= 76 })
    #expect(Data(base64Encoded: lines.joined()) == bytes)
    #expect(mime.contains("--zenmail-00000000-0000-0000-0000-000000000222--\r\n"))
}

@Test func noAttachmentMIMEUsesPlainTextAlternativeBeforeHTML() throws {
    let email = OutgoingEmail(to: ["friend@example.com"], subject: "Hello", bodyHTML: "<p>Body = ok</p>")
    let built = try MailMIMEBuilder.build(
        authenticated(
        email,
            senderEmail: "me@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000333")!,
        attachmentData: { _ in Issue.record("No attachment bytes should be requested"); return Data() }
    )
    let mime = try decodedRaw(built.rawBase64URL)

    let plainRange = try #require(mime.range(of: "Content-Type: text/plain; charset=utf-8"))
    let htmlRange = try #require(mime.range(of: "Content-Type: text/html; charset=utf-8"))
    #expect(plainRange.lowerBound < htmlRange.lowerBound)
    #expect(mime.contains("Content-Type: multipart/alternative; boundary="))
    #expect(mime.contains("multipart/mixed") == false)
    #expect(mime.contains("Body =3D ok"))
    #expect(mime.hasSuffix("\r\n"))
}

@Test func calendarReplyRoundTripsAsInlineAlternativePart() throws {
    let invite = try #require(ICSInviteParser().parse(Data("""
    BEGIN:VCALENDAR
    METHOD:REQUEST
    BEGIN:VEVENT
    UID:reply-uid
    SEQUENCE:2
    DTSTART:20260101T100000Z
    DTEND:20260101T110000Z
    SUMMARY:Planning
    ORGANIZER;CN=Ada:mailto:ada@example.test
    END:VEVENT
    END:VCALENDAR
    """.utf8)))
    let reply = try ICSReplyBuilder.build(
        invite: invite,
        attendeeEmail: "jordan@example.test",
        attendeeName: "Jordan",
        response: .accepted
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["ada@example.test"],
            subject: "Re: Planning",
            bodyHTML: "<p>Accepted</p>",
            calendarReply: reply
        ),
            senderEmail: "jordan@example.test"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000334")!
    )
    let mime = try decodedRaw(built.rawBase64URL)
    let calendarSection = try #require(mime.components(
        separatedBy: "Content-Type: text/calendar; method=REPLY; charset=utf-8"
    ).last)
    let calendarBody = try #require(
        calendarSection.components(separatedBy: "\r\n\r\n").dropFirst().first
    )
    let encodedPart = try #require(calendarBody.components(separatedBy: "\r\n--").first)
    let encoded = encodedPart.components(separatedBy: "\r\n").joined()

    #expect(mime.contains("Content-Disposition: inline"))
    #expect(Data(base64Encoded: encoded) == reply)
    #expect(String(data: reply, encoding: .utf8)?.contains("METHOD:REPLY\r\n") == true)
    #expect(String(data: reply, encoding: .utf8)?.contains("ATTENDEE;CN=Jordan;PARTSTAT=ACCEPTED:mailto:jordan@example.test") == true)
}

@Test func multipartAlternativeEncodesLongUTF8SubjectAndExpandsLinksInPlainText() throws {
    let subject = String(repeating: "東京 👩🏽‍🚀 ", count: 10)
    let bodyHTML = #"<p>Hello <a href="https://example.test/guide">guide</a><br>Thanks</p>"#
    let attachment = OutgoingAttachment(
        id: "alternative",
        filename: "report.pdf",
        mimeType: "application/pdf",
        byteCount: 1
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: subject,
            bodyHTML: bodyHTML,
            attachments: [attachment]
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: ["<root@example.com>"],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000989")!,
        attachmentData: { _ in Data([0x2A]) }
    )
    let raw = try decodedRaw(built.rawBase64URL)
    let headerBlock = try #require(raw.components(separatedBy: "\r\n\r\n").first)
    let plainRange = try #require(raw.range(of: "Content-Type: text/plain; charset=utf-8"))
    let htmlRange = try #require(raw.range(of: "Content-Type: text/html; charset=utf-8"))
    let plainPart = String(raw[plainRange.lowerBound...htmlRange.lowerBound])
    let oracle = try MIMEGmailOracle.adapt(rawBase64URL: built.rawBase64URL)
    let parsed = try GmailMessageParser().parse(oracle.rawMessage)

    #expect(raw.contains("Content-Type: multipart/mixed; boundary="))
    #expect(raw.contains("Content-Type: multipart/alternative; boundary="))
    #expect(plainRange.lowerBound < htmlRange.lowerBound)
    #expect(plainPart.contains("Hello guide (https://example.test/guide)\r\nThanks"))
    #expect(headerBlock.contains("Subject: =?UTF-8?B?"))
    #expect(headerBlock.components(separatedBy: "\r\n").filter {
        $0.hasPrefix("Subject:") || $0.hasPrefix(" ")
    }.allSatisfy { $0.utf8.count <= 76 })
    #expect(parsed.subject == subject)
    #expect(parsed.inReplyTo == nil)
    #expect(parsed.references == ["<root@example.com>"])
    #expect(parsed.html == bodyHTML)
}

@Test func fromHeaderUsesSelectedAliasAndRFC2047DisplayName() throws {
    let identity = SendAsIdentity(
        email: "billing@example.com",
        displayName: "Zoë 東京",
        signatureHTML: "",
        isPrimary: false
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Alias",
            bodyHTML: "<p>Body</p>",
            fromIdentity: identity
        ),
            senderEmail: "primary@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000990")!
    )
    let raw = try decodedRaw(built.rawBase64URL)
    let oracle = try MIMEGmailOracle.adapt(rawBase64URL: built.rawBase64URL)
    let parsed = try GmailMessageParser().parse(oracle.rawMessage)

    #expect(raw.contains("From: =?UTF-8?B?"))
    #expect(raw.contains("\r\n <billing@example.com>"))
    #expect(parsed.sender.email == "billing@example.com")
    #expect(parsed.sender.name == "Zoë 東京")
}

@Test func attachmentPreflightRejectsSourceAndCompleteMIMELimits() throws {
    let oversized = OutgoingAttachment(
        id: "too-large",
        filename: "large.bin",
        mimeType: "application/octet-stream",
        byteCount: 25_000_001
    )
    #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(actualBytes: 25_000_001)) {
        _ = try MailMIMEBuilder.build(
            authenticated(
            OutgoingEmail(to: ["a@example.com"], subject: "Large", bodyHTML: "", attachments: [oversized]),
                senderEmail: "me@example.com"
            ),
            existingReferences: [],
            now: .distantPast,
            idSeed: UUID(),
            attachmentData: { _ in Issue.record("Preflight must reject before reading staged data"); return Data() }
        )
    }

    #expect(throws: OutgoingAttachmentError.messageLimitExceeded(actualBytes: 36_700_161)) {
        try OutgoingAttachmentPolicy.validateMessageBytes(36_700_161)
    }
}

@Test func decodedMessageLimitIsProjectedBeforeResolvingOrEncodingAttachmentBytes() throws {
    let attachment = OutgoingAttachment(
        id: "large-but-source-valid",
        filename: "large.bin",
        mimeType: "application/octet-stream",
        byteCount: OutgoingAttachmentPolicy.maximumSourceBytes
    )
    var resolverWasCalled = false

    do {
        _ = try MailMIMEBuilder.build(
            authenticated(
            OutgoingEmail(
                to: ["a@example.com"],
                subject: "Large complete message",
                bodyHTML: String(repeating: "x", count: 2_600_000),
                attachments: [attachment]
            ),
                senderEmail: "me@example.com"
            ),
            existingReferences: [],
            now: Date(timeIntervalSince1970: 1_718_114_400),
            idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000444")!,
            attachmentData: { _ in
                resolverWasCalled = true
                throw OutgoingAttachmentError.unavailable
            }
        )
        Issue.record("Expected complete decoded RFC822 size rejection")
    } catch let error as OutgoingAttachmentError {
        guard case .messageLimitExceeded(let actualBytes) = error else {
            Issue.record("Expected messageLimitExceeded, got \(error)")
            return
        }
        #expect(actualBytes > OutgoingAttachmentPolicy.maximumMessageBytes)
    }

    #expect(resolverWasCalled == false)
}

@Test func longUTF8FilenameUsesBoundedRFC2231ContinuationsWithoutSplittingPercentTriplets() throws {
    let basename = String(repeating: "résumé report ", count: 100) + "final.pdf"
    let attachment = OutgoingAttachment(
        id: "long-name",
        filename: "../../\(basename)",
        mimeType: "application/pdf",
        byteCount: 1
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Long filename",
            bodyHTML: "<p>Attached</p>",
            attachments: [attachment]
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000555")!,
        attachmentData: { _ in Data([0x2A]) }
    )
    let mime = try decodedRaw(built.rawBase64URL)
    let headerBlock = try #require(
        mime.components(separatedBy: "\r\n\r\n").first { $0.contains("Content-Disposition: attachment") }
    )
    let physicalLines = headerBlock.components(separatedBy: "\r\n")
    let continuations = physicalLines.filter { $0.hasPrefix(" filename*") }

    #expect(continuations.count > 1)
    #expect(physicalLines.allSatisfy { $0.utf8.count <= 78 })
    #expect(physicalLines.allSatisfy { $0.utf8.count <= 998 })
    #expect(continuations.allSatisfy { line in
        let value = line.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: ";"))
            .replacingOccurrences(of: "UTF-8''", with: "")
        return !trimmed.hasSuffix("%")
            && trimmed.range(of: #"%[0-9A-F]$"#, options: .regularExpression) == nil
            && trimmed.replacingOccurrences(of: #"%[0-9A-F]{2}"#, with: "", options: .regularExpression)
                .contains("%") == false
    })
    #expect(mime.contains("../../") == false)
}

@Test func fileBase64StreamingCarriesBytesAcrossArbitraryShortReads() throws {
    let bytes = Data((0 ..< 333).map { UInt8($0 % 251) })
    let reader = ArbitraryShortReader(bytes: bytes, readSizes: [1, 2, 5, 1, 7, 2, 3, 11])
    let source = FileManager.default.temporaryDirectory
        .appending(path: "zenmail-mime-stream-\(UUID().uuidString).bin")
    defer { try? FileManager.default.removeItem(at: source) }
    try Data().write(to: source)
    let attachment = OutgoingAttachment(
        id: "streamed",
        filename: "streamed.bin",
        mimeType: "application/octet-stream",
        byteCount: Int64(bytes.count)
    )

    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Streamed",
            bodyHTML: "<p>Attached</p>",
            attachments: [attachment]
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000666")!,
        attachmentFileURL: { _ in source },
        attachmentFileRead: { _, maximumCount in
            try reader.read(upToCount: maximumCount)
        }
    )
    let encodedLines = try attachmentBase64Lines(in: decodedRaw(built.rawBase64URL))

    #expect(encodedLines.allSatisfy { $0.utf8.count <= 76 })
    #expect(Data(base64Encoded: encodedLines.joined()) == bytes)
}

@Test func fileBase64StreamingDetectsShortAndLongSourceSizeMismatches() throws {
    let source = FileManager.default.temporaryDirectory
        .appending(path: "zenmail-mime-mismatch-\(UUID().uuidString).bin")
    defer { try? FileManager.default.removeItem(at: source) }
    try Data().write(to: source)

    for (expected, actual) in [(4, Data([1, 2, 3])), (3, Data([1, 2, 3, 4]))] {
        let reader = ArbitraryShortReader(bytes: actual, readSizes: [1])
        let attachment = OutgoingAttachment(
            id: "mismatch-\(expected)",
            filename: "mismatch.bin",
            mimeType: "application/octet-stream",
            byteCount: Int64(expected)
        )
        #expect(throws: OutgoingAttachmentError.corrupt) {
            _ = try MailMIMEBuilder.build(
                authenticated(
                OutgoingEmail(
                    to: ["friend@example.com"],
                    subject: "Mismatch",
                    bodyHTML: "",
                    attachments: [attachment]
                ),
                    senderEmail: "me@example.com"
                ),
                existingReferences: [],
                now: Date(timeIntervalSince1970: 1_718_114_400),
                idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000777")!,
                attachmentFileURL: { _ in source },
                attachmentFileRead: { _, maximumCount in
                    try reader.read(upToCount: maximumCount)
                }
            )
        }
    }
}

@Test func builtMIMERoundTripsThroughIndependentGmailPayloadOracle() throws {
    let bodyHTML = "<p>Résumé = attached</p>"
    let filename = "résumé 📎 " + String(repeating: "long-name-", count: 12) + ".pdf"
    let bytes = Data((0 ..< 513).map { UInt8(($0 * 17) % 251) })
    let attachment = OutgoingAttachment(
        id: "oracle",
        filename: "../../\(filename)",
        mimeType: "application/pdf",
        byteCount: Int64(bytes.count)
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Oracle",
            bodyHTML: bodyHTML,
            attachments: [attachment]
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000888")!,
        attachmentData: { _ in bytes }
    )

    let oracle = try MIMEGmailOracle.adapt(rawBase64URL: built.rawBase64URL)
    let parsed = try GmailMessageParser().parse(oracle.rawMessage)
    let parsedAttachment = try #require(parsed.attachments.first)

    #expect(parsed.html == bodyHTML)
    #expect(parsedAttachment.filename == filename)
    #expect(parsedAttachment.mimeType == "application/pdf")
    #expect(parsedAttachment.size == bytes.count)
    #expect(oracle.attachmentBytesByID[parsedAttachment.attachmentId] == bytes)
}

@Test func replyMimeUsesRfcReplyHeadersAndNeverRemoteThreadIDs() throws {
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Status",
            bodyHTML: "<p>Thanks</p>",
            replyToRFCMessageID: "<old@example.com>",
            threadID: "remote-thread-1"
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: ["<root@example.com>"],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!
    )
    let mime = try decodedRaw(built.rawBase64URL)

    #expect(mime.contains("Message-ID: <00000000-0000-0000-0000-000000000123@zenmail.local>"))
    #expect(mime.contains("In-Reply-To: <old@example.com>"))
    #expect(mime.contains("References: <root@example.com> <old@example.com>"))
    #expect(mime.contains("remote-thread-1") == false)
    #expect(built.rfcMessageID == "<00000000-0000-0000-0000-000000000123@zenmail.local>")
    #expect(built.references == ["<root@example.com>", "<old@example.com>"])
    #expect(built.date == Date(timeIntervalSince1970: 1_718_114_400))
}

@Test func replyUserHTMLAndRecognizableQuotedHistoryRoundTripThroughMIME() throws {
    let thread = MailThread(
        id: "thread-quote",
        sender: "Ada",
        senderEmail: "ada@example.com",
        subject: "Status",
        snippet: "",
        dateLabel: "",
        categories: [],
        avatarText: "A",
        isUnread: false,
        bodyPreview: "",
        bodyHTML: ""
    )
    let message = MailMessage(
        id: "message-quote",
        threadID: thread.id,
        senderName: "Ada",
        senderEmail: "ada@example.com",
        subject: "Status",
        timestamp: 1_718_114_000,
        bodyHTML: "<p>Original status</p>",
        bodyText: "Original status",
        rfcMessageID: "<original@example.com>"
    )
    let context = ReplyBuilder.make(
        mode: .reply,
        thread: thread,
        messages: [message],
        ownEmail: "me@example.com"
    )
    let expectedHTML = ReplyBuilder.outgoingHTML(
        userHTML: "<p>Thanks, received.</p>",
        context: context
    )
    let built = try MailMIMEBuilder.build(
        authenticated(
            OutgoingEmail(
                to: context.to,
                subject: context.subject,
                bodyHTML: expectedHTML,
                replyToRFCMessageID: context.replyToRFCMessageID,
                threadID: context.threadID
            ),
            senderEmail: "me@example.com"
        ),
        existingReferences: ["<root@example.com>"],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000125")!
    )
    let oracle = try MIMEGmailOracle.adapt(rawBase64URL: built.rawBase64URL)
    let parsed = try GmailMessageParser().parse(oracle.rawMessage)

    #expect(parsed.html == expectedHTML)
    #expect(parsed.html.contains("<p>Thanks, received.</p>"))
    #expect(parsed.html.contains("<p>Original status</p>"))
    #expect(parsed.html.contains(#"class="gmail_quote zen-quote""#))
    #expect(parsed.html.contains(#"blockquote type="cite""#))
}

@Test func omitsNonRFCReplyIdentifiersFromReplyHeaders() throws {
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: ["friend@example.com"],
            subject: "Re: Status",
            bodyHTML: "<p>Thanks</p>",
            replyToRFCMessageID: "msg-123",
            threadID: "remote-thread-1"
        ),
            senderEmail: "me@example.com"
        ),
        existingReferences: [
            "<root@example.com>",
            "remote-thread-1",
            "msg-123",
            "<prior@example.com>"
        ],
        now: Date(timeIntervalSince1970: 1_718_114_400),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000124")!
    )
    let mime = try decodedRaw(built.rawBase64URL)

    #expect(mime.contains("In-Reply-To:") == false)
    #expect(mime.contains("References: <root@example.com> <prior@example.com>"))
    #expect(mime.contains("remote-thread-1") == false)
    #expect(mime.contains("msg-123") == false)
    #expect(built.references == ["<root@example.com>", "<prior@example.com>"])
}

@Test func foldsRecipientsSanitizesHeadersAndUsesBase64URL() throws {
    let built = try MailMIMEBuilder.build(
        authenticated(
        OutgoingEmail(
            to: [
                "avery.long.recipient.one@example.com",
                "avery.long.recipient.two@example.com",
                "avery.long.recipient.three@example.com"
            ],
            cc: ["copy.one@example.com", "copy.two@example.com"],
            bcc: ["blind.one@example.com"],
            subject: "Hello\r\nInjected: nope",
            bodyHTML: "<p>Body = ok</p>"
        ),
            senderEmail: "sender@example.com"
        ),
        existingReferences: [],
        now: Date(timeIntervalSince1970: 1_718_200_000),
        idSeed: UUID(uuidString: "00000000-0000-0000-0000-000000000999")!
    )
    let mime = try decodedRaw(built.rawBase64URL)

    #expect(built.rawBase64URL.contains("+") == false)
    #expect(built.rawBase64URL.contains("/") == false)
    #expect(built.rawBase64URL.contains("=") == false)
    #expect(mime.contains("To: avery.long.recipient.one@example.com"))
    #expect(mime.contains("\r\n avery.long.recipient.three@example.com"))
    #expect(mime.contains("Cc: copy.one@example.com, copy.two@example.com"))
    #expect(mime.contains("Bcc: blind.one@example.com"))
    #expect(mime.contains("Subject: Hello  Injected: nope"))
    #expect(mime.contains("Subject: Hello\r\nInjected: nope") == false)
    #expect(mime.contains("Content-Transfer-Encoding: quoted-printable"))
    #expect(mime.contains("<p>Body =3D ok</p>"))
}

private func decodedRaw(_ rawBase64URL: String) throws -> String {
    var base64 = rawBase64URL
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")

    let padding = base64.count % 4
    if padding != 0 {
        base64 += String(repeating: "=", count: 4 - padding)
    }

    guard let data = Data(base64Encoded: base64),
          let string = String(data: data, encoding: .utf8) else {
        throw MIMEBuilderTestError.invalidBase64URL
    }

    return string
}

private func authenticated(
    _ email: OutgoingEmail,
    senderEmail: String
) throws -> AuthenticatedOutgoingEmail {
    let identity = email.fromIdentity
    let address = try #require(EmailAddress(identity?.email ?? senderEmail))
    return AuthenticatedOutgoingEmail(
        email,
        sender: AuthenticatedSender(
            address: address,
            displayName: identity?.displayName,
            signatureHTML: identity?.signatureHTML ?? ""
        )
    )
}

private func attachmentBase64Lines(in mime: String) throws -> [String] {
    let attachmentPart = try #require(mime.components(separatedBy: "Content-Disposition: attachment").last)
    let body = try #require(attachmentPart.components(separatedBy: "\r\n\r\n").dropFirst().first)
    let encoded = body.components(separatedBy: "\r\n--").first ?? ""
    return encoded.components(separatedBy: "\r\n").filter { !$0.isEmpty }
}

private final class ArbitraryShortReader {
    private let bytes: Data
    private let readSizes: [Int]
    private var offset = 0
    private var readIndex = 0

    init(bytes: Data, readSizes: [Int]) {
        self.bytes = bytes
        self.readSizes = readSizes
    }

    func read(upToCount maximumCount: Int) throws -> Data? {
        guard offset < bytes.count else { return nil }
        let requested = readSizes[readIndex % readSizes.count]
        readIndex += 1
        let count = min(maximumCount, requested, bytes.count - offset)
        defer { offset += count }
        return bytes[offset ..< offset + count]
    }
}

private enum MIMEBuilderTestError: Error {
    case invalidBase64URL
}
