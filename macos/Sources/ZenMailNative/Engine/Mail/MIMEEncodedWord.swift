// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine MIME Encoded Word layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import Foundation

/// RFC 2047 UTF-8 encoded-word support shared by outgoing headers and the
/// parser used to verify the emitted message. Other charsets remain untouched
/// so this utility never guesses at a lossy conversion.
enum MIMEEncodedWord {
    private static let wrapperByteCount = 12 // =?UTF-8?B? + ?=
    private static let maximumEncodedWordByteCount = 75

    static func encodeUTF8IfNeeded(_ value: String, firstLinePrefixByteCount: Int) -> String {
        guard !value.unicodeScalars.allSatisfy(\.isASCII) || value.contains("=?") else {
            return value
        }

        let firstChunkLimit = maximumSourceBytes(
            forEncodedWordByteCount: min(
                maximumEncodedWordByteCount,
                max(0, 76 - firstLinePrefixByteCount)
            )
        )
        let continuationChunkLimit = maximumSourceBytes(
            forEncodedWordByteCount: maximumEncodedWordByteCount
        )
        guard firstChunkLimit > 0, continuationChunkLimit > 0 else {
            return value
        }

        let chunks = utf8ScalarChunks(
            value,
            firstLimit: firstChunkLimit,
            continuationLimit: continuationChunkLimit
        )
        return chunks.map { chunk in
            "=?UTF-8?B?\(Data(chunk.utf8).base64EncodedString())?="
        }.joined(separator: "\r\n ")
    }

    static func decodeUTF8Words(in value: String) -> String {
        guard let expression = try? NSRegularExpression(
            pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#
        ) else {
            return value
        }

        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        let matches = expression.matches(in: value, range: range)
        guard !matches.isEmpty else { return value }

        var output = ""
        var cursor = value.startIndex
        var previousWasDecodedWord = false
        for match in matches {
            guard let matchRange = Range(match.range, in: value),
                  let charsetRange = Range(match.range(at: 1), in: value),
                  let encodingRange = Range(match.range(at: 2), in: value),
                  let payloadRange = Range(match.range(at: 3), in: value)
            else { continue }

            let interstitial = String(value[cursor..<matchRange.lowerBound])
            if !previousWasDecodedWord || !interstitial.allSatisfy(\.isWhitespace) {
                output += interstitial
            }

            let rawWord = String(value[matchRange])
            if let decoded = decode(
                charset: String(value[charsetRange]),
                encoding: String(value[encodingRange]),
                payload: String(value[payloadRange])
            ) {
                output += decoded
                previousWasDecodedWord = true
            } else {
                output += rawWord
                previousWasDecodedWord = false
            }
            cursor = matchRange.upperBound
        }
        output += value[cursor...]
        return output
    }

    private static func maximumSourceBytes(forEncodedWordByteCount limit: Int) -> Int {
        guard limit > wrapperByteCount else { return 0 }
        return ((limit - wrapperByteCount) / 4) * 3
    }

    private static func utf8ScalarChunks(
        _ value: String,
        firstLimit: Int,
        continuationLimit: Int
    ) -> [String] {
        var chunks = [String]()
        var current = ""
        var currentByteCount = 0
        var currentLimit = firstLimit

        for scalar in value.unicodeScalars {
            let scalarString = String(scalar)
            let scalarByteCount = scalarString.utf8.count
            if !current.isEmpty, currentByteCount + scalarByteCount > currentLimit {
                chunks.append(current)
                current = ""
                currentByteCount = 0
                currentLimit = continuationLimit
            }
            current += scalarString
            currentByteCount += scalarByteCount
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private static func decode(charset: String, encoding: String, payload: String) -> String? {
        guard charset.caseInsensitiveCompare("utf-8") == .orderedSame
                || charset.caseInsensitiveCompare("utf8") == .orderedSame else {
            return nil
        }

        let data: Data?
        if encoding.caseInsensitiveCompare("b") == .orderedSame {
            data = Data(base64Encoded: payload)
        } else {
            data = decodeQuotedPrintableHeader(payload)
        }
        return data.flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func decodeQuotedPrintableHeader(_ value: String) -> Data? {
        let bytes = Array(value.utf8)
        var decoded = Data()
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 0x5F: // _ represents a space in RFC 2047 Q encoding.
                decoded.append(0x20)
                index += 1
            case 0x3D:
                guard index + 2 < bytes.count,
                      let high = hexNibble(bytes[index + 1]),
                      let low = hexNibble(bytes[index + 2]) else {
                    return nil
                }
                decoded.append(high << 4 | low)
                index += 3
            default:
                decoded.append(bytes[index])
                index += 1
            }
        }
        return decoded
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48 ... 57: byte - 48
        case 65 ... 70: byte - 55
        case 97 ... 102: byte - 87
        default: nil
        }
    }
}
