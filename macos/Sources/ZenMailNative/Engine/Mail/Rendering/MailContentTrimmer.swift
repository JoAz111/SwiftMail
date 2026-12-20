// SPDX-License-Identifier: MIT

// Splits sanitized message HTML at the earliest recognizable quoted-history or signature
// boundary. It does not parse MIME or modify HTML; presentation decides whether and how to
// reveal the collapsed suffix.

import Foundation
import SwiftSoup

struct TrimmedMailContent: Equatable {
    let visibleHTML: String
    let collapsedHTML: String?
}

enum MailContentTrimmer {
    /// Thread cards keep the complete sanitized quote behind their disclosure,
    /// but only the small visible prefix needs DOM balancing. Reparsing every
    /// cumulative quoted suffix makes real legal/contract threads quadratic.
    static func threadCard(_ html: String) -> TrimmedMailContent {
        guard let range = firstBoundary(in: html) else {
            return TrimmedMailContent(visibleHTML: html, collapsedHTML: nil)
        }
        return TrimmedMailContent(
            visibleHTML: balancedFragment(String(html[..<range.lowerBound])),
            collapsedHTML: String(html[range.lowerBound...])
        )
    }

    static func trim(_ html: String) -> TrimmedMailContent {
        guard let range = firstBoundary(in: html) else {
            return TrimmedMailContent(visibleHTML: html, collapsedHTML: nil)
        }
        return TrimmedMailContent(
            visibleHTML: balancedFragment(String(html[..<range.lowerBound])),
            collapsedHTML: balancedFragment(String(html[range.lowerBound...]))
        )
    }

    /// Provider quote markers are often nested inside the current message's
    /// outer wrapper. Splitting at that marker therefore leaves one unmatched
    /// wrapper on each side unless both fragments are reparsed independently.
    private static func balancedFragment(_ html: String) -> String {
        do {
            let document = try SwiftSoup.parseBodyFragment(html)
            return try document.body()?.html() ?? html
        } catch {
            ZenLog.render.error("quoted history balancing failed; retaining sanitized fragment")
            return html
        }
    }

    private static func firstBoundary(in html: String) -> Range<String.Index>? {
        let patterns = [
            #"<[^>]+class\s*=\s*["'][^"']*\b(?:gmail_quote|yahoo_quoted|protonmail_quote|moz-cite-prefix)\b[^"']*["'][^>]*>"#,
            #"<[^>]+id\s*=\s*["'](?:divRplyFwdMsg|appendonsend|yahoo_quoted[^"']*)["'][^>]*>"#,
            #"<blockquote\b[^>]*\btype\s*=\s*["']?cite["']?[^>]*>"#,
            #"(?is)<[^>]*>\s*On\s+[\s\S]{1,240}?wrote:\s*</[^>]+>\s*(?=<blockquote\b[^>]*\btype\s*=\s*["']?cite["']?)"#,
            #"(?is)(?:<br\s*/?>|\n|\r|^)\s*--\s*(?:<br\s*/?>|\n|\r)"#,
        ]

        return patterns
            .compactMap { html.range(of: $0, options: [.regularExpression, .caseInsensitive]) }
            .min { $0.lowerBound < $1.lowerBound }
    }
}
