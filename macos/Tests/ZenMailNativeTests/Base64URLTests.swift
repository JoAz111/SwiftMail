// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the single-pass base64url decoder used for Gmail message bodies and attachments. The decoder must stay byte-for-byte equivalent to the previous String-rewriting decoder.

import Foundation
import Testing
@testable import ZenMailNative

struct Base64URLTests {
    /// RFC 4648 §10 test vectors, with Gmail's omitted padding and with padding.
    @Test(arguments: [
        ("", ""),
        ("Zg", "f"),
        ("Zm8", "fo"),
        ("Zm9v", "foo"),
        ("Zm9vYg", "foob"),
        ("Zm9vYmE", "fooba"),
        ("Zm9vYmFy", "foobar"),
        ("Zg==", "f"),
        ("Zm8=", "fo"),
        ("Zm9vYmE=", "fooba"),
    ])
    func decodesRFC4648Vectors(encoded: String, expected: String) {
        #expect(Base64URL.decode(encoded) == Data(expected.utf8))
    }

    /// Gmail uses the URL-safe alphabet: `-` and `_` stand for `+` and `/`.
    @Test func decodesURLSafeAlphabet() {
        let bytes = Data([0xFB, 0xFF, 0xBF, 0xFB, 0xEF])
        #expect(Base64URL.decode("-_-_--8") == bytes)
        // Standard-alphabet input was accepted before and still is.
        #expect(Base64URL.decode("+/+/++8=") == bytes)
    }

    /// Malformed payloads surface as nil so callers raise `invalidPayload`
    /// rather than rendering garbage.
    @Test(arguments: ["Z", "Zm9vY", "Zm9*", "Zm 9v", "Zm9v\n", "é123"])
    func rejectsInvalidInput(encoded: String) {
        #expect(Base64URL.decode(encoded) == nil)
        #expect(Base64URL.decode(encoded) == legacyDecode(encoded))
    }

    /// Multi-megabyte attachments decode identically to the old decoder for
    /// every padding remainder.
    @Test(arguments: [0, 1, 2])
    func largePayloadMatchesPreviousDecoder(extraBytes: Int) {
        var generator = SplitMix64(seed: 0x5EED)
        let original = Data((0..<(3 * 700_000 + extraBytes)).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let encoded = original.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let decoded = Base64URL.decode(encoded)

        #expect(decoded == original)
        #expect(decoded == legacyDecode(encoded))
    }
}

/// The decoder `GmailService` and `GmailMessageParser` used before N5.
private func legacyDecode(_ encoded: String) -> Data? {
    var value = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    let remainder = value.count % 4
    if remainder != 0 {
        value += String(repeating: "=", count: 4 - remainder)
    }
    return Data(base64Encoded: value)
}

private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
