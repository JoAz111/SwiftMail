// SPDX-License-Identifier: MIT
//
// This file provides shared Zen Log helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation
import OSLog

enum ZenLog {
    static let subsystem = "app.zenmail"
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let auth = Logger(subsystem: subsystem, category: "auth")
    static let send = Logger(subsystem: subsystem, category: "send")
    static let render = Logger(subsystem: subsystem, category: "render")
    static let categoryNames = ["auth", "render", "send", "sync"]
}

enum ZenLogRedaction {
    private static let punctuation: Set<Character> = [":", ",", "\"", "'", "(", ")", "[", "]", "{", "}"]
    private static let tokenCharacters: Set<Character> = ["+", "/", "=", "-", "_", "."]

    static func sanitize(_ input: String) -> String {
        var output = ""
        output.reserveCapacity(input.count)

        var index = input.startIndex
        while index < input.endIndex {
            if input[index].isWhitespace {
                output.append(input[index])
                input.formIndex(after: &index)
                continue
            }

            let wordStart = index
            while index < input.endIndex, !input[index].isWhitespace {
                input.formIndex(after: &index)
            }
            output.append(redactWord(String(input[wordStart..<index])))
        }

        return output
    }

    static func containsSensitiveValue(_ input: String) -> Bool {
        sanitize(input) != input
    }

    private static func redactWord(_ word: String) -> String {
        let prefix = String(word.prefix { punctuation.contains($0) })
        let suffix = String(word.reversed().prefix { punctuation.contains($0) }.reversed())
        let trimmed = word.dropFirst(prefix.count).dropLast(suffix.count)

        if trimmed.contains("@") {
            return "\(prefix)[email]\(suffix)"
        }
        if looksLikeToken(trimmed) {
            return "\(prefix)[token]\(suffix)"
        }
        return word
    }

    private static func looksLikeToken(_ value: Substring) -> Bool {
        guard value.count >= 40,
              !value.contains("://"),
              !value.hasPrefix("/")
        else { return false }

        let matchingCount = value.count(where: {
            $0.isLetter || $0.isNumber || tokenCharacters.contains($0)
        })
        return matchingCount * 100 / value.count >= 95
    }
}
