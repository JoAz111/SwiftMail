// SPDX-License-Identifier: MIT
//
// This file provides shared Mailto URL Parser helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

/// Converts an external `mailto:` URL into inert compose state. The parser is
/// intentionally pure and bounded; app-delegate URL callbacks only hand the
/// result to `MailStore` and never interpret mail headers themselves.
enum MailtoURLParser {
    private static let urlByteLimit = 64 * 1_024
    private static let subjectByteLimit = 32 * 1_024
    private static let bodyByteLimit = 1 * 1_024 * 1_024
    private static let recipientLimit = 100
    private static let recipientByteLimit = 320

    static func parse(_ url: URL) -> ComposePrefill? {
        guard url.scheme?.lowercased() == "mailto",
              url.absoluteString.utf8.count <= urlByteLimit,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        var toValues = [components.path]
        var ccValues: [String] = []
        var subject = ""
        var body = ""
        for item in components.queryItems ?? [] {
            switch item.name.lowercased() {
            case "to": toValues.append(item.value ?? "")
            case "cc": ccValues.append(item.value ?? "")
            case "subject": subject = item.value ?? ""
            case "body": body = item.value ?? ""
            default: continue
            }
        }

        guard subject.utf8.count <= subjectByteLimit,
              body.utf8.count <= bodyByteLimit,
              !subject.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }),
              !body.contains("\0"),
              let to = recipients(from: toValues),
              let cc = recipients(from: ccValues),
              !to.isEmpty,
              to.count + cc.count <= recipientLimit
        else { return nil }

        return ComposePrefill(
            to: to,
            cc: cc,
            subject: subject,
            bodyHTML: "<pre>\(escapeHTML(body))</pre>",
            bodyPreview: body
        )
    }

    private static func recipients(from values: [String]) -> [String]? {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            for recipient in RecipientParsing.parse(value) {
                guard recipient.utf8.count <= recipientByteLimit,
                      RecipientParsing.isValidEmail(recipient) else { return nil }
                if seen.insert(recipient.lowercased()).inserted {
                    result.append(recipient)
                }
            }
        }
        return result
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
