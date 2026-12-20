// SPDX-License-Identifier: MIT
//
// This file contains executable tests for MIME Gmail Oracle. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
@testable import ZenMailNative

/// Test-only, builder-independent MIME adapter. It parses the RFC822 bytes as
/// a receiver would, converts the MIME tree to Gmail's `format=full` shape,
/// and retains decoded attachment bytes for end-to-end assertions.
struct MIMEGmailOracleResult {
    let rawMessage: GmailRawMessage
    let attachmentBytesByID: [String: Data]
}

enum MIMEGmailOracle {
    static func adapt(rawBase64URL: String) throws -> MIMEGmailOracleResult {
        let messageData = try decodeBase64URL(rawBase64URL)
        guard let message = String(data: messageData, encoding: .utf8) else {
            throw MIMEGmailOracleError.nonUTF8Envelope
        }
        var parser = Parser()
        let payload = try parser.gmailPart(from: try Entity.parse(message))
        let document: [String: Any] = [
            "id": "mime-oracle",
            "threadId": "mime-oracle-thread",
            "internalDate": "0",
            "payload": payload,
        ]
        let json = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        return MIMEGmailOracleResult(
            rawMessage: try JSONDecoder().decode(GmailRawMessage.self, from: json),
            attachmentBytesByID: parser.attachmentBytesByID
        )
    }

    private static func decodeBase64URL(_ value: String) throws -> Data {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else {
            throw MIMEGmailOracleError.invalidBase64URL
        }
        return data
    }

    private struct Parser {
        var attachmentBytesByID = [String: Data]()
        private var nextAttachmentID = 0

        mutating func gmailPart(from entity: Entity) throws -> [String: Any] {
            let contentType = entity.contentType
            var result: [String: Any] = [
                "mimeType": contentType,
                "headers": entity.headers.map { ["name": $0.name, "value": $0.value] },
            ]

            if contentType.lowercased().hasPrefix("multipart/") {
                guard let boundary = entity.parameter(named: "boundary", in: "content-type") else {
                    throw MIMEGmailOracleError.missingBoundary
                }
                result["body"] = ["size": 0]
                result["parts"] = try entity.multipartChildren(boundary: boundary).map { child in
                    try gmailPart(from: child)
                }
                return result
            }

            let transferEncoding = entity.firstHeader(named: "content-transfer-encoding")?.lowercased() ?? "7bit"
            let decodedBody = try decodeBody(entity.body, transferEncoding: transferEncoding)
            let filename = entity.filename
            let disposition = entity.firstHeader(named: "content-disposition")?.lowercased() ?? ""
            if !filename.isEmpty || disposition.hasPrefix("attachment") {
                let attachmentID = "mime-oracle-attachment-\(nextAttachmentID)"
                nextAttachmentID += 1
                attachmentBytesByID[attachmentID] = decodedBody
                result["filename"] = filename
                result["body"] = [
                    "attachmentId": attachmentID,
                    "size": decodedBody.count,
                ]
            } else {
                result["filename"] = ""
                result["body"] = [
                    "data": base64URL(decodedBody),
                    "size": decodedBody.count,
                ]
            }
            return result
        }

        private func decodeBody(_ body: String, transferEncoding: String) throws -> Data {
            switch transferEncoding {
            case "base64":
                guard let data = Data(base64Encoded: body, options: [.ignoreUnknownCharacters]) else {
                    throw MIMEGmailOracleError.invalidBase64Body
                }
                return data
            case "quoted-printable":
                return try decodeQuotedPrintable(body)
            default:
                return Data(body.utf8)
            }
        }

        private func decodeQuotedPrintable(_ value: String) throws -> Data {
            let bytes = Array(value.utf8)
            var output = Data()
            var index = 0
            while index < bytes.count {
                guard bytes[index] == 0x3D else {
                    output.append(bytes[index])
                    index += 1
                    continue
                }
                if index + 2 < bytes.count, bytes[index + 1] == 0x0D, bytes[index + 2] == 0x0A {
                    index += 3
                    continue
                }
                guard index + 2 < bytes.count,
                      let high = hexNibble(bytes[index + 1]),
                      let low = hexNibble(bytes[index + 2]) else {
                    throw MIMEGmailOracleError.invalidQuotedPrintable
                }
                output.append(high << 4 | low)
                index += 3
            }
            return output
        }

        private func hexNibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48 ... 57: byte - 48
            case 65 ... 70: byte - 55
            case 97 ... 102: byte - 87
            default: nil
            }
        }

        private func base64URL(_ value: Data) -> String {
            value.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    private struct Entity {
        struct Header {
            let name: String
            var value: String
        }

        let headers: [Header]
        let body: String

        static func parse(_ source: String) throws -> Entity {
            guard let separator = source.range(of: "\r\n\r\n") else {
                throw MIMEGmailOracleError.missingHeaderBodySeparator
            }
            let headerBlock = String(source[..<separator.lowerBound])
            let body = String(source[separator.upperBound...])
            var headers = [Header]()
            for line in headerBlock.components(separatedBy: "\r\n") {
                if line.first == " " || line.first == "\t" {
                    guard !headers.isEmpty else { throw MIMEGmailOracleError.invalidHeader }
                    headers[headers.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else {
                    throw MIMEGmailOracleError.invalidHeader
                }
                headers.append(Header(
                    name: String(line[..<colon]),
                    value: String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                ))
            }
            return Entity(headers: headers, body: body)
        }

        var contentType: String {
            let value = firstHeader(named: "content-type") ?? "text/plain"
            return value.split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? "text/plain"
        }

        var filename: String {
            guard let disposition = firstHeader(named: "content-disposition") else { return "" }
            let continuationPattern = #"filename\*(\d+)\*=([^;]+)"#
            if let regex = try? NSRegularExpression(pattern: continuationPattern, options: [.caseInsensitive]) {
                let range = NSRange(disposition.startIndex..<disposition.endIndex, in: disposition)
                let parts = regex.matches(in: disposition, range: range).compactMap { match -> (Int, String)? in
                    guard match.numberOfRanges == 3,
                          let indexRange = Range(match.range(at: 1), in: disposition),
                          let valueRange = Range(match.range(at: 2), in: disposition),
                          let index = Int(disposition[indexRange]) else { return nil }
                    return (index, String(disposition[valueRange]).trimmingCharacters(in: .whitespaces))
                }.sorted { $0.0 < $1.0 }
                if !parts.isEmpty {
                    let encoded = parts.map(\.1).joined()
                        .replacingOccurrences(of: "UTF-8''", with: "")
                    return encoded.removingPercentEncoding ?? ""
                }
            }
            if let extended = capture(#"filename\*=UTF-8''([^;]+)"#, in: disposition) {
                return extended.trimmingCharacters(in: .whitespaces).removingPercentEncoding ?? ""
            }
            return capture(#"filename=\"([^\"]*)\""#, in: disposition) ?? ""
        }

        func firstHeader(named name: String) -> String? {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        func parameter(named name: String, in headerName: String) -> String? {
            guard let value = firstHeader(named: headerName) else { return nil }
            return capture("(?:^|;)\\s*\(NSRegularExpression.escapedPattern(for: name))=\"([^\"]+)\"", in: value)
                ?? capture("(?:^|;)\\s*\(NSRegularExpression.escapedPattern(for: name))=([^;\\s]+)", in: value)
        }

        func multipartChildren(boundary: String) throws -> [Entity] {
            let delimiter = "--\(boundary)"
            let segments = body.components(separatedBy: delimiter)
            guard segments.count >= 3 else { throw MIMEGmailOracleError.invalidMultipart }
            var children = [Entity]()
            for rawSegment in segments.dropFirst() {
                if rawSegment.hasPrefix("--") { break }
                var segment = rawSegment
                if let prefix = segment.range(of: "\r\n"), prefix.lowerBound == segment.startIndex {
                    segment.removeSubrange(prefix)
                }
                if let suffix = segment.range(of: "\r\n", options: [.backwards]),
                   suffix.upperBound == segment.endIndex {
                    segment.removeSubrange(suffix)
                }
                children.append(try Entity.parse(segment))
            }
            return children
        }

        private func capture(_ pattern: String, in value: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(
                      in: value,
                      range: NSRange(value.startIndex..<value.endIndex, in: value)
                  ),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: value) else { return nil }
            return String(value[range])
        }
    }
}

private enum MIMEGmailOracleError: Error {
    case invalidBase64URL
    case nonUTF8Envelope
    case missingHeaderBodySeparator
    case invalidHeader
    case missingBoundary
    case invalidMultipart
    case invalidBase64Body
    case invalidQuotedPrintable
}
