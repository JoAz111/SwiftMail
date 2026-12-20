// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

extension MailMIMEBuilder {
    private static func asciiFilename(_ filename: String) -> String {
        let folded = filename.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let ascii = folded.unicodeScalars.map { scalar -> Character in
            guard scalar.isASCII, scalar.value >= 0x20, scalar.value < 0x7F, scalar != "\"", scalar != "\\" else { return "_" }
            return Character(String(scalar))
        }
        let result = String(ascii)
        return result.isEmpty ? "attachment" : result
    }

    static func contentDispositionHeaderLines(filename: String) -> [String] {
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

    static func headers(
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

    static func mergedReferences(_ existing: [String], replyTo: String?) -> [String] {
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
}
