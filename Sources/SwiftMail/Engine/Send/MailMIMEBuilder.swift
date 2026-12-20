// SPDX-License-Identifier: MIT

import MailFormats

// Encodes `OutgoingEmail` as Gmail's raw base64url MIME payload with safe headers,
// RFC threading metadata, line folding, and quoted-printable HTML. It performs no send,
// persistence, draft mutation, or HTML sanitization.

import Foundation

struct BuiltOutgoingMessage: Equatable, Sendable {
    let rawBase64URL: String
    let rfcMessageID: String
    let references: [String]
    let date: Date
}

enum MailMIMEBuilder {
    static func build(
        _ authenticatedEmail: AuthenticatedOutgoingEmail,
        existingReferences: [String],
        now: Date,
        idSeed: UUID,
        rfcMessageID: String? = nil,
        attachmentFileURL: ((OutgoingAttachment) throws -> URL)? = nil,
        attachmentFileRead: (FileHandle, Int) throws -> Data? = { handle, maximumCount in
            try handle.read(upToCount: maximumCount)
        },
        attachmentData: (OutgoingAttachment) throws -> Data = { _ in
            throw OutgoingAttachmentError.unavailable
        }
    ) throws -> BuiltOutgoingMessage {
        let email = authenticatedEmail.transport
        let messageID = rfcMessageID ?? "<\(idSeed.uuidString.lowercased())@swiftmail.local>"
        let references = mergedReferences(existingReferences, replyTo: email.replyToRFCMessageID)
        let headerLines = headers(
            for: email, sender: authenticatedEmail.sender, messageID: messageID, references: references,
            now: now
        )
        try OutgoingAttachmentPolicy.validateSourceBytes(email.attachments)
        if let calendarReply = email.calendarReply,
           !ICSReplyBuilder.isValid(calendarReply) {
            throw ICSReplyBuilderError.invalidReply
        }
        // A nested boundary must not start with its parent's token: MIME
        // parsers scan parent delimiters through the entire child body.
        let alternativeBoundary = "swiftmail-alt-\(idSeed.uuidString.lowercased())"
        let alternativeBody = multipartAlternativeBody(
            boundary: alternativeBoundary,
            plainText: MailPlainTextAlternative.make(from: email.bodyHTML), html: email.bodyHTML,
            calendarReply: email.calendarReply
        )
        let mime: Data
        if email.attachments.isEmpty {
            let alternativeHeaders = addingContentType(
                "Content-Type: multipart/alternative; boundary=\"\(alternativeBoundary)\"",
                to: headerLines
            )
            var alternativeMessage = Data(alternativeHeaders.joined(separator: "\r\n").utf8)
            alternativeMessage.append(Data("\r\n\r\n".utf8))
            alternativeMessage.append(alternativeBody)
            mime = alternativeMessage
        } else {
            mime = try mixedMessage(email, idSeed: idSeed, headerLines: headerLines,
                alternativeBoundary: alternativeBoundary, alternativeBody: alternativeBody,
                attachmentFileURL: attachmentFileURL, attachmentFileRead: attachmentFileRead,
                attachmentData: attachmentData)
        }
        try OutgoingAttachmentPolicy.validateMessageBytes(Int64(mime.count))

        return BuiltOutgoingMessage(
            rawBase64URL: base64URL(mime), rfcMessageID: messageID, references: references,
            date: now
        )
    }

    private static func multipartAlternativeBody(
        boundary: String,
        plainText: String,
        html: String,
        calendarReply: Data?
    ) -> Data {
        var result = Data(("--\(boundary)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Transfer-Encoding: quoted-printable\r\n\r\n"
            + quotedPrintable(plainText)
            + "\r\n"
            + "--\(boundary)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Transfer-Encoding: quoted-printable\r\n\r\n"
            + quotedPrintable(html)
            + "\r\n").utf8)
        if let calendarReply {
            result.append(Data(("--\(boundary)\r\n"
                + "Content-Type: text/calendar; method=REPLY; charset=utf-8\r\n"
                + "Content-Transfer-Encoding: base64\r\n"
                + "Content-Disposition: inline\r\n\r\n").utf8))
            appendBase64Lines(calendarReply, to: &result)
            result.append(Data("\r\n".utf8))
        }
        result.append(Data("--\(boundary)--\r\n".utf8))
        return result
    }

    private static func addingContentType(_ contentType: String, to headers: [String]) -> [String] {
        var result = headers
        let insertionIndex = result.firstIndex { $0.hasPrefix("MIME-Version:") }
            .map { result.index(after: $0) }
            ?? result.endIndex
        result.insert(contentType, at: insertionIndex)
        return result
    }

    private static func appendBase64Lines(_ data: Data, to output: inout Data) {
        let chunkSize = 57 * 1_000
        var encoder = Base64LineEncoder()
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            encoder.append(data[offset ..< end], to: &output)
            offset = end
        }
        encoder.finish(to: &output)
    }

    private static func projectedMultipartByteCount(
        messagePreamble: Data,
        attachmentPreambles: [Data],
        attachments: [OutgoingAttachment],
        closingBoundary: Data
    ) throws -> Int64 {
        guard attachmentPreambles.count == attachments.count else {
            throw OutgoingAttachmentError.corrupt
        }
        var total = try checkedByteCount(messagePreamble.count)
        for (attachment, preamble) in zip(attachments, attachmentPreambles) {
            total = try checkedAdd(total, checkedByteCount(preamble.count))
            total = try checkedAdd(total, base64BodyByteCount(for: attachment.byteCount))
            total = try checkedAdd(total, 2) // Blank line before the next MIME boundary.
        }
        return try checkedAdd(total, checkedByteCount(closingBoundary.count))
    }

    private static func base64BodyByteCount(for sourceBytes: Int64) throws -> Int64 {
        guard sourceBytes >= 0 else { throw OutgoingAttachmentError.corrupt }
        let padded = sourceBytes.addingReportingOverflow(2)
        guard !padded.overflow else { throw OutgoingAttachmentError.corrupt }
        let quartetCount = padded.partialValue / 3
        let encoded = quartetCount.multipliedReportingOverflow(by: 4)
        guard !encoded.overflow else { throw OutgoingAttachmentError.corrupt }
        guard encoded.partialValue > 0 else { return 0 }
        let lineCount = try checkedAdd(encoded.partialValue, 75) / 76
        let lineEndings = lineCount.multipliedReportingOverflow(by: 2)
        guard !lineEndings.overflow else { throw OutgoingAttachmentError.corrupt }
        return try checkedAdd(encoded.partialValue, lineEndings.partialValue)
    }

    private static func checkedByteCount(_ count: Int) throws -> Int64 {
        guard let count = Int64(exactly: count) else { throw OutgoingAttachmentError.corrupt }
        return count
    }

    private static func checkedAdd(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let sum = lhs.addingReportingOverflow(rhs)
        guard !sum.overflow, sum.partialValue >= 0 else { throw OutgoingAttachmentError.corrupt }
        return sum.partialValue
    }

    private static func appendBase64File(
        _ url: URL,
        expectedByteCount: Int64,
        readChunk: (FileHandle, Int) throws -> Data?,
        to output: inout Data
    ) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw OutgoingAttachmentError.unavailable }
        defer { try? handle.close() }
        var readBytes: Int64 = 0
        var carry = Data()
        var encoder = Base64LineEncoder()
        do {
            while let chunk = try readChunk(handle, 57 * 1_000), !chunk.isEmpty {
                let nextReadBytes = readBytes.addingReportingOverflow(Int64(chunk.count))
                guard !nextReadBytes.overflow,
                      nextReadBytes.partialValue <= expectedByteCount else {
                    throw OutgoingAttachmentError.corrupt
                }
                readBytes = nextReadBytes.partialValue

                carry.append(chunk)
                let completeByteCount = carry.count - carry.count % 3
                if completeByteCount > 0 {
                    encoder.append(carry.prefix(completeByteCount), to: &output)
                    carry.removeFirst(completeByteCount)
                }
            }
        } catch let error as OutgoingAttachmentError {
            throw error
        } catch {
            throw OutgoingAttachmentError.unavailable
        }
        guard readBytes == expectedByteCount else { throw OutgoingAttachmentError.corrupt }
        if !carry.isEmpty {
            encoder.append(carry, to: &output)
        }
        encoder.finish(to: &output)
    }

    private static func mixedMessage(
        _ email: OutgoingEmail, idSeed: UUID, headerLines: [String],
        alternativeBoundary: String, alternativeBody: Data, attachmentFileURL: ((OutgoingAttachment) throws -> URL)?,
        attachmentFileRead: (FileHandle, Int) throws -> Data?, attachmentData: (OutgoingAttachment) throws -> Data
    ) throws -> Data {
        let boundary = "swiftmail-\(idSeed.uuidString.lowercased())"
        let multipartHeaders = addingContentType(
            "Content-Type: multipart/mixed; boundary=\"\(boundary)\"",
            to: headerLines
        )
        let messagePreamble = Data((multipartHeaders.joined(separator: "\r\n")
            + "\r\n\r\n"
            + "--\(boundary)\r\n"
            + "Content-Type: multipart/alternative; boundary=\"\(alternativeBoundary)\"\r\n\r\n").utf8)
            + alternativeBody
        let attachmentPreambles = email.attachments.map { attachment in
            let filename = OutgoingAttachmentStagingStore.safeBasename(attachment.filename)
            let mimeType = OutgoingAttachmentStagingStore.safeMIMEType(attachment.mimeType)
            let disposition = contentDispositionHeaderLines(filename: filename)
                .joined(separator: "\r\n")
            return Data(("--\(boundary)\r\n"
                + "Content-Type: \(mimeType)\r\n"
                + "Content-Transfer-Encoding: base64\r\n"
                + disposition
                + "\r\n\r\n").utf8)
        }
        let closingBoundary = Data("--\(boundary)--\r\n".utf8)
        let projectedByteCount = try projectedMultipartByteCount(
            messagePreamble: messagePreamble,
            attachmentPreambles: attachmentPreambles, attachments: email.attachments,
            closingBoundary: closingBoundary
        )
        // The Gmail discovery document caps the decoded RFC822 media at
        // 36,700,160 bytes. Check the exact projection before resolving or
        // reading any staged file; the outer JSON base64url is not this cap.
        try OutgoingAttachmentPolicy.validateMessageBytes(projectedByteCount)

        var result = Data()
        if let capacity = Int(exactly: projectedByteCount) {
            result.reserveCapacity(capacity)
        }
        result.append(messagePreamble)
        for (attachment, attachmentPreamble) in zip(email.attachments, attachmentPreambles) {
            result.append(attachmentPreamble)
            if let attachmentFileURL {
                try appendBase64File(
                    try attachmentFileURL(attachment), expectedByteCount: attachment.byteCount,
                    readChunk: attachmentFileRead, to: &result
                )
            } else {
                let bytes = try attachmentData(attachment)
                guard bytes.count == attachment.byteCount else { throw OutgoingAttachmentError.corrupt }
                appendBase64Lines(bytes, to: &result)
            }
            result.append(Data("\r\n".utf8))
        }
        result.append(closingBoundary)
        guard Int64(result.count) == projectedByteCount else {
            throw OutgoingAttachmentError.corrupt
        }
        return result
    }
}
