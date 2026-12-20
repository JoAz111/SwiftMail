// SPDX-License-Identifier: MIT

// Decodes Gmail's base64url payloads (RFC 4648 §5, padding optional) in one
// pass over the UTF-8 bytes. Message bodies and attachments are the largest
// strings the app handles; this avoids the two full String copies of
// `replacingOccurrences` plus a padded copy before decoding.

import Foundation

package enum Base64URL {
    /// Returns the decoded bytes, or nil when the input is not valid base64
    /// or base64url. Missing `=` padding is restored; standard-alphabet input
    /// (`+`, `/`) is accepted unchanged, matching the previous decoder.
    package static func decode(_ encoded: String) -> Data? {
        var encoded = encoded
        return encoded.withUTF8 { source -> Data? in
            let remainder = source.count % 4
            // A single dangling sextet can never encode a byte.
            guard remainder != 1 else { return nil }
            let padding = remainder == 0 ? 0 : 4 - remainder
            var standard = Data(count: source.count + padding)
            standard.withUnsafeMutableBytes { raw in
                let destination = raw.bindMemory(to: UInt8.self)
                for index in 0..<source.count {
                    switch source[index] {
                    case UInt8(ascii: "-"): destination[index] = UInt8(ascii: "+")
                    case UInt8(ascii: "_"): destination[index] = UInt8(ascii: "/")
                    case let byte: destination[index] = byte
                    }
                }
                for index in source.count..<(source.count + padding) {
                    destination[index] = UInt8(ascii: "=")
                }
            }
            return Data(base64Encoded: standard)
        }
    }
}
