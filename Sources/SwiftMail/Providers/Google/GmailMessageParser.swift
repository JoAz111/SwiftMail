// SPDX-License-Identifier: MIT

import MailFormats

// Parses Gmail's recursive MIME payload into normalized headers, recipients, body HTML,
// attachments, and Content-ID references. Sanitization is intentionally separate and must
// run in `MailSyncMapper` before parsed HTML reaches persistence or WebKit.

import Foundation

struct ParsedRecipient: Equatable, Sendable {
    let name: String?
    let email: String
}

struct ParsedAttachment: Equatable, Sendable {
    let attachmentId: String
    let filename: String
    let mimeType: String
    let size: Int
    let contentID: String?
    let isInline: Bool
}

struct ParsedMessage: Equatable, Sendable {
    let rfcMessageID: String?
    let inReplyTo: String?
    let references: [String]
    let sender: ParsedRecipient
    let replyTo: [ParsedRecipient]
    let to: [ParsedRecipient]
    let cc: [ParsedRecipient]
    let bcc: [ParsedRecipient]
    let subject: String
    let date: Date
    let html: String
    let bodyAvailable: Bool
    let calendarInvite: ICSInvite?
    let attachments: [ParsedAttachment]
    let cidReferences: [String]
}

enum GmailMessageParserError: Error, Equatable {
    case missingPayload
}

struct GmailMessageParser {
    func parse(_ raw: GmailRawMessage) throws -> ParsedMessage {
        guard let payload = raw.payload else { throw GmailMessageParserError.missingPayload }

        let headers = HeaderBag(headers: payload.headers ?? [])
        let part = Self.bodyPart(payload)
        let html = part.flatMap { chosenHTML(from: $0, bytes: raw.bodyBytes) }
        return ParsedMessage(
            rfcMessageID: normalizeMessageID(headers.first("message-id")),
            inReplyTo: normalizeMessageID(headers.first("in-reply-to")),
            references: parseReferences(headers.first("references")),
            sender: parseRecipientList(headers.first("from") ?? "").first ?? ParsedRecipient(name: nil, email: ""),
            replyTo: parseRecipientList(headers.first("reply-to") ?? ""),
            to: parseRecipientList(headers.first("to") ?? ""),
            cc: parseRecipientList(headers.first("cc") ?? ""),
            bcc: parseRecipientList(headers.first("bcc") ?? ""),
            subject: MIMEEncodedWord.decodeUTF8Words(in: headers.first("subject") ?? ""),
            date: internalDate(raw.internalDate) ?? parseDate(headers.first("date")) ?? Date(timeIntervalSince1970: 0),
            html: html ?? "",
            bodyAvailable: part == nil || html != nil,
            calendarInvite: firstCalendarInvite(in: payload),
            attachments: attachments(in: payload),
            cidReferences: cidReferences(in: html ?? "")
        )
    }

    // Only alternatives compete on fidelity. In mixed mail the first
    // body wins, and attached documents never become the message.
    static func bodyPart(_ part: GmailRawMessagePart, depth: Int = 0) -> GmailRawMessagePart? {
        let headers = HeaderBag(headers: part.headers ?? [])
        guard depth < 32, part.filename?.isEmpty != false,
              headers.first("content-disposition")?.lowercased().hasPrefix("attachment") != true
        else { return nil }
        let type = part.mimeType?.lowercased() ?? ""
        if type == "text/html" || type == "text/plain" { return part }
        guard type.hasPrefix("multipart/") || type.isEmpty, let children = part.parts else { return nil }
        if type == "multipart/related" {
            let start = headers.parameter("start")
            let root = start.flatMap { id in
                children.first { HeaderBag(headers: $0.headers ?? []).first("content-id") == id }
            } ?? children.first
            return root.flatMap { bodyPart($0, depth: depth + 1) }
        }
        var plain: GmailRawMessagePart?
        for child in children {
            guard let candidate = bodyPart(child, depth: depth + 1) else { continue }
            if type != "multipart/alternative" || candidate.mimeType?.lowercased() == "text/html" {
                return candidate
            }
            plain = candidate
        }
        return plain
    }

    private func chosenHTML(from part: GmailRawMessagePart, bytes: Data?) -> String? {
        guard let data = bytes ?? decodeData(part.body?.data) else {
            return part.body?.size == 0 ? "" : nil
        }
        if data.isEmpty && (part.body?.size ?? 0) > 0 { return nil }
        let charset = HeaderBag(headers: part.headers ?? []).parameter("charset") ?? "utf-8"
        var encoding = String.Encoding.utf8
        if charset.lowercased() != "utf-8" {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cf != kCFStringEncodingInvalidId {
                encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            }
        }
        guard let text = String(data: data, encoding: encoding) ?? String(data: data, encoding: .utf8) else { return nil }
        if part.mimeType?.lowercased() == "text/html" { return text }
        return #"<pre style="white-space:pre-wrap; font:inherit; margin:0">"# + linkifyEscapedURLs(escapeHTML(text)) + "</pre>"
    }

    private func firstCalendarInvite(in part: GmailRawMessagePart) -> ICSInvite? {
        if part.mimeType?.lowercased().hasPrefix("text/calendar") == true,
           let data = decodeData(part.body?.data),
           let invite = ICSInviteParser().parse(data) {
            return invite
        }
        for child in part.parts ?? [] {
            if let invite = firstCalendarInvite(in: child) { return invite }
        }
        return nil
    }

    private func attachments(in part: GmailRawMessagePart) -> [ParsedAttachment] {
        var found = [ParsedAttachment]()
        collectAttachments(part, into: &found)
        return found
    }

    private func collectAttachments(_ part: GmailRawMessagePart, into found: inout [ParsedAttachment]) {
        let headers = HeaderBag(headers: part.headers ?? [])
        let contentID = MailContentID.normalizedIdentifier(headers.first("content-id"))
        if let attachmentId = part.body?.attachmentId,
           (!(part.filename ?? "").isEmpty || contentID != nil) {
            let disposition = headers.first("content-disposition")?.lowercased() ?? ""
            found.append(ParsedAttachment(
                attachmentId: attachmentId,
                filename: part.filename ?? "",
                mimeType: part.mimeType ?? "application/octet-stream",
                size: part.body?.size ?? 0,
                contentID: contentID,
                isInline: disposition.contains("inline") || contentID != nil
            ))
        }
        for child in part.parts ?? [] {
            collectAttachments(child, into: &found)
        }
    }

    private func decodeData(_ encodedValue: String?) -> Data? {
        encodedValue.flatMap(Base64URL.decode)
    }

    private func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func linkifyEscapedURLs(_ text: String) -> String {
        let pattern = #"https?://(?:[^\s<>&]|&(?!quot;|lt;|gt;))*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var output = ""
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: range) {
            guard let matchRange = Range(match.range, in: text), !matchRange.isEmpty else { continue }
            output += text[cursor..<matchRange.lowerBound]
            let url = text[matchRange]
            output += #"<a href=""# + url + #"">"# + url + "</a>"
            cursor = matchRange.upperBound
        }
        output += text[cursor...]
        return output
    }

    private func parseRecipientList(_ value: String) -> [ParsedRecipient] {
        splitAddresses(value).compactMap { parseRecipient($0) }
    }

    private func splitAddresses(_ value: String) -> [String] {
        var parts = [String]()
        var current = ""
        var inQuotes = false
        for char in value {
            if char == "\"" { inQuotes.toggle() }
            if char == ",", !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    private func parseRecipient(_ value: String) -> ParsedRecipient? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let name = trimmed[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            let email = trimmed[trimmed.index(after: open)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedRecipient(name: cleanName(String(name)), email: String(email))
        }
        return ParsedRecipient(name: nil, email: trimmed)
    }

    private func cleanName(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let decoded = MIMEEncodedWord.decodeUTF8Words(in: trimmed)
        return decoded.isEmpty ? nil : decoded
    }

    private func normalizeMessageID(_ value: String?) -> String? {
        guard let stripped = stripAngles(value), !stripped.isEmpty else { return nil }
        return "<\(stripped)>"
    }

    private func parseReferences(_ value: String?) -> [String] {
        guard let value else { return [] }
        let pattern = #"<[^>]+>|[^\s<>]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.matches(in: value, range: range).compactMap { match in
            guard let range = Range(match.range, in: value) else { return nil }
            return normalizeMessageID(String(value[range]))
        }
    }

    private func stripAngles(_ value: String?) -> String? {
        value?.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
    }

    private func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    private func internalDate(_ value: String?) -> Date? {
        guard let milliseconds = Double(value ?? ""), milliseconds.isFinite, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    private func cidReferences(in html: String) -> [String] {
        let pattern = #"cid:[^"'\s>)]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let range = Range(match.range, in: html) else { return nil }
            return MailContentID.normalizedReference(String(html[range]))
        }
    }
}

private struct HeaderBag {
    let headers: [GmailRawHeader]

    func parameter(_ name: String) -> String? {
        guard let type = first("content-type") else { return nil }
        for parameter in type.split(separator: ";").dropFirst() {
            let fields = parameter.split(separator: "=", maxSplits: 1)
            if fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces).lowercased() == name {
                return fields[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            }
        }
        return nil
    }

    func first(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
