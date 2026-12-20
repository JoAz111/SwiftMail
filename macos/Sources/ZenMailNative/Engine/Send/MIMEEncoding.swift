// SPDX-License-Identifier: MIT

import Foundation

extension MailMIMEBuilder {
    static func quotedPrintable(_ value: String) -> String {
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

    static func base64URL(_ value: Data) -> String {
        value
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct Base64LineEncoder {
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

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
