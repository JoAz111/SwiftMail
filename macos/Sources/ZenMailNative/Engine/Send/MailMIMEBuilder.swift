// SPDX-License-Identifier: MIT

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
        let messageID = rfcMessageID ?? "<\(idSeed.uuidString.lowercased())@zenmail.local>"
        let references = mergedReferences(existingReferences, replyTo: email.replyToRFCMessageID)
        let headerLines = headers(
            for: email,
            sender: authenticatedEmail.sender,
            messageID: messageID,
            references: references,
            now: now
        )
        try OutgoingAttachmentPolicy.validateSourceBytes(email.attachments)
        if let calendarReply = email.calendarReply,
           !ICSReplyBuilder.isValid(calendarReply) {
            throw ICSReplyBuilderError.invalidReply
        }
        // A nested boundary must not start with its parent's token: MIME
        // parsers scan parent delimiters through the entire child body.
        let alternativeBoundary = "zenmail-alt-\(idSeed.uuidString.lowercased())"
        let alternativeBody = multipartAlternativeBody(
            boundary: alternativeBoundary,
            plainText: MailPlainTextAlternative.make(from: email.bodyHTML),
            html: email.bodyHTML,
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
            let boundary = "zenmail-\(idSeed.uuidString.lowercased())"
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
                attachmentPreambles: attachmentPreambles,
                attachments: email.attachments,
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
                        try attachmentFileURL(attachment),
                        expectedByteCount: attachment.byteCount,
                        readChunk: attachmentFileRead,
                        to: &result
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
            mime = result
        }
        try OutgoingAttachmentPolicy.validateMessageBytes(Int64(mime.count))

        return BuiltOutgoingMessage(
            rawBase64URL: base64URL(mime),
            rfcMessageID: messageID,
            references: references,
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

    private static func asciiFilename(_ filename: String) -> String {
        let folded = filename.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let ascii = folded.unicodeScalars.map { scalar -> Character in
            guard scalar.isASCII, scalar.value >= 0x20, scalar.value < 0x7F, scalar != "\"", scalar != "\\" else { return "_" }
            return Character(String(scalar))
        }
        let result = String(ascii)
        return result.isEmpty ? "attachment" : result
    }

    private static func contentDispositionHeaderLines(filename: String) -> [String] {
        let fallbackPrefix = " filename=\""
        let fallbackSuffix = "\";"
        let fallbackLimit = 78 - fallbackPrefix.utf8.count - fallbackSuffix.utf8.count
        let fallback = String(asciiFilename(filename).prefix(fallbackLimit))
        var lines = [
            "Content-Disposition: attachment;",
            fallbackPrefix + fallback + fallbackSuffix,
        ]
        let tokens = rfc2231FilenameTokens(filename)
        let encoded = tokens.joined()
        let singlePrefix = " filename*=UTF-8''"
        if singlePrefix.utf8.count + encoded.utf8.count <= 78 {
            lines.append(singlePrefix + encoded)
            return lines
        }

        var segments = [String]()
        var tokenIndex = 0
        var segmentIndex = 0
        while tokenIndex < tokens.count {
            let prefix = " filename*\(segmentIndex)*=" + (segmentIndex == 0 ? "UTF-8''" : "")
            // Reserve one byte for the semicolon added to every non-final part.
            let valueLimit = 78 - prefix.utf8.count - 1
            var value = ""
            while tokenIndex < tokens.count,
                  value.utf8.count + tokens[tokenIndex].utf8.count <= valueLimit {
                value += tokens[tokenIndex]
                tokenIndex += 1
            }
            guard !value.isEmpty else {
                // A percent token is three ASCII bytes and every continuation
                // budget is much larger; this is a defensive invariant only.
                return ["Content-Disposition: attachment", " filename=\"attachment\""]
            }
            segments.append(prefix + value)
            segmentIndex += 1
        }
        for index in segments.indices.dropLast() {
            segments[index] += ";"
        }
        lines.append(contentsOf: segments)
        return lines
    }

    private static func rfc2231FilenameTokens(_ filename: String) -> [String] {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$&+-.^_`|~".utf8)
        return filename.utf8.map { byte in
            allowed.contains(byte) ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
        }
    }

    private static func headers(
        for email: OutgoingEmail,
        sender: AuthenticatedSender,
        messageID: String,
        references: [String],
        now: Date
    ) -> [String] {
        let subject = MIMEEncodedWord.encodeUTF8IfNeeded(
            sanitizeHeaderValue(email.subject),
            firstLinePrefixByteCount: "Subject: ".utf8.count
        )
        let from = formattedMailbox(
            sender.address.value,
            displayName: sender.displayName
        )
        var lines = [
            "From: \(from)",
            "To: \(foldCommaSeparated(email.to, header: "To"))",
        ]

        if !email.cc.isEmpty {
            lines.append("Cc: \(foldCommaSeparated(email.cc, header: "Cc"))")
        }
        if !email.bcc.isEmpty {
            lines.append("Bcc: \(foldCommaSeparated(email.bcc, header: "Bcc"))")
        }

        lines.append(contentsOf: [
            "Subject: \(subject)",
            "Date: \(rfc2822Date(now))",
            "MIME-Version: 1.0",
            "Message-ID: \(messageID)",
        ])

        if let replyTo = canonicalReplyHeaderMessageID(email.replyToRFCMessageID) {
            lines.append("In-Reply-To: \(replyTo)")
        }
        if !references.isEmpty {
            lines.append("References: \(foldSpaceSeparated(references, header: "References"))")
        }

        return lines
    }

    private static func formattedMailbox(_ email: String, displayName: String?) -> String {
        let safeEmail = sanitizeHeaderValue(email).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let displayName else { return safeEmail }
        let safeDisplayName = sanitizeHeaderValue(displayName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeDisplayName.isEmpty else { return safeEmail }

        if !safeDisplayName.unicodeScalars.allSatisfy(\.isASCII) || safeDisplayName.contains("=?") {
            let encodedDisplayName = MIMEEncodedWord.encodeUTF8IfNeeded(
                safeDisplayName,
                firstLinePrefixByteCount: "From: ".utf8.count
            )
            // Keep the encoded display name's first physical header line
            // within the RFC limit; the mailbox is a folded continuation.
            return "\(encodedDisplayName)\r\n <\(safeEmail)>"
        }

        let quotedDisplayName = safeDisplayName
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(quotedDisplayName)\" <\(safeEmail)>"
    }

    private static func mergedReferences(_ existing: [String], replyTo: String?) -> [String] {
        var values = existing
            .compactMap(canonicalReplyHeaderMessageID)

        if let replyTo = canonicalReplyHeaderMessageID(replyTo),
           !values.contains(replyTo) {
            values.append(replyTo)
        }

        return values
    }

    private static func canonicalReplyHeaderMessageID(_ value: String?) -> String? {
        guard let value else { return nil }
        let sanitized = sanitizeHeaderValue(value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRFCMessageIDShape(sanitized) else { return nil }
        return sanitized
    }

    private static func isRFCMessageIDShape(_ value: String) -> Bool {
        guard value.first == "<", value.last == ">" else { return false }

        let inner = value.dropFirst().dropLast()
        guard !inner.isEmpty,
              inner.contains("@"),
              !inner.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" }) else {
            return false
        }

        let parts = inner.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !parts[1].isEmpty else {
            return false
        }

        return true
    }

    private static func foldCommaSeparated(_ values: [String], header: String) -> String {
        fold(values.map(sanitizeHeaderValue), separator: ", ", foldedSeparator: ",\r\n ", firstLineCount: header.count + 2)
    }

    private static func foldSpaceSeparated(_ values: [String], header: String) -> String {
        fold(values.map(sanitizeHeaderValue), separator: " ", foldedSeparator: "\r\n ", firstLineCount: header.count + 2)
    }

    private static func fold(
        _ values: [String],
        separator: String,
        foldedSeparator: String,
        firstLineCount: Int
    ) -> String {
        guard var line = values.first, !line.isEmpty else { return "" }
        var currentLineCount = firstLineCount + line.count

        for value in values.dropFirst() where !value.isEmpty {
            let candidateCount = currentLineCount + separator.count + value.count
            if candidateCount <= 78 {
                line += separator + value
                currentLineCount = candidateCount
            } else {
                line += foldedSeparator + value
                currentLineCount = 1 + value.count
            }
        }

        return line
    }

    private static func sanitizeHeaderValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func rfc2822Date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }

    private static func quotedPrintable(_ value: String) -> String {
        normalizedLines(value).map(quotedPrintableLine).joined(separator: "\r\n")
    }

    private static func normalizedLines(_ value: String) -> [String] {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func quotedPrintableLine(_ line: String) -> String {
        var encoded = ""
        var column = 0
        let bytes = Array(line.utf8)

        for (index, byte) in bytes.enumerated() {
            let token = quotedPrintableToken(byte, isLast: index == bytes.count - 1)
            if column + token.count > 76 {
                encoded += "=\r\n"
                column = 0
            }
            encoded += token
            column += token.count
        }

        return encoded
    }

    private static func quotedPrintableToken(_ byte: UInt8, isLast: Bool) -> String {
        switch byte {
        case 9 where !isLast:
            return "\t"
        case 32 where !isLast:
            return " "
        case 33 ... 60, 62 ... 126:
            return String(UnicodeScalar(byte))
        default:
            return String(format: "=%02X", byte)
        }
    }

    private static func base64URL(_ value: Data) -> String {
        value
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private struct Base64LineEncoder {
    private var column = 0

    mutating func append<C: DataProtocol>(_ bytes: C, to output: inout Data) {
        guard !bytes.isEmpty else { return }
        let encoded = Data(bytes).base64EncodedString()
        var offset = encoded.startIndex
        while offset < encoded.endIndex {
            let available = 76 - column
            let end = encoded.index(offset, offsetBy: available, limitedBy: encoded.endIndex)
                ?? encoded.endIndex
            output.append(Data(encoded[offset ..< end].utf8))
            column += encoded.distance(from: offset, to: end)
            offset = end
            if column == 76 {
                output.append(Data("\r\n".utf8))
                column = 0
            }
        }
    }

    mutating func finish(to output: inout Data) {
        guard column > 0 else { return }
        output.append(Data("\r\n".utf8))
        column = 0
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
