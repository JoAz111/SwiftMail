// SPDX-License-Identifier: MIT

// Parses the compose UI's free-text recipient fields, performs typo-level validation,
// and manages the active autocomplete token. Gmail remains the authority for complete
// RFC address validation and message delivery.

import Foundation

/// Splits and validates the free-text recipient fields of the compose form.
enum RecipientParsing {
    /// Split a typed recipient line on commas, semicolons, and whitespace.
    static func parse(_ input: String) -> [String] {
        input
            .components(separatedBy: CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Loose RFC-adjacent check: something@domain.tld. Gmail rejects the truly
    /// malformed server-side; this exists to catch typos before send.
    static func isValidEmail(_ address: String) -> Bool {
        address.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil
    }

    /// The first invalid address in a typed recipient line, or nil when all
    /// parse — so the compose form can name the offending entry.
    static func firstInvalid(in input: String) -> String? {
        parse(input).first { !isValidEmail($0) }
    }

    /// The fragment being typed after the last comma/semicolon — the token
    /// recipient autocomplete matches against.
    static func activeToken(in input: String) -> String {
        let lastSeparator = input.lastIndex { $0 == "," || $0 == ";" }
        let fragment = lastSeparator.map { input[input.index(after: $0)...] } ?? input[...]
        return fragment.trimmingCharacters(in: .whitespaces)
    }

    /// Replace the active token with a chosen suggestion, leaving the field
    /// ready for the next recipient ("a@b.com, jo" + jordan@x → "a@b.com, jordan@x, ").
    static func completing(_ input: String, with email: String) -> String {
        let kept: String
        if let lastSeparator = input.lastIndex(where: { $0 == "," || $0 == ";" }) {
            kept = String(input[...lastSeparator]) + " "
        } else {
            kept = ""
        }
        return kept + email + ", "
    }
}
