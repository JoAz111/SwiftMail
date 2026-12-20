// SPDX-License-Identifier: MIT

import MailFormats

// Replaces inline-message `cid:` image references with downloaded safe data URIs before
// isolated frame rendering. Attachment discovery and download remain in the engine; this
// helper performs deterministic HTML rewriting only.

import Foundation
import SwiftSoup

enum MailCIDImageRewriter {
    static func rewrite(_ bodyHTML: String, cidURLs: [String: String]) -> String {
        rewriteBody(bodyHTML, replacements: cidURLs)
    }

    /// Kept for isolated formatter callers; the reading pane uses app-owned
    /// resource URLs so attachment bytes never become part of the document.
    static func rewrite(_ bodyHTML: String, cidDataURIs: [String: String]) -> String {
        rewriteBody(bodyHTML, replacements: cidDataURIs)
    }

    private static func rewriteBody(_ bodyHTML: String, replacements: [String: String]) -> String {
        let lookup = normalizedLookup(from: replacements)
        guard !lookup.isEmpty else { return bodyHTML }

        do {
            let document = try SwiftSoup.parseBodyFragment(bodyHTML)
            guard let body = document.body() else { return bodyHTML }
            var changed = false
            for image in try body.select("img[src]") {
                let src = try image.attr("src")
                guard let cid = MailContentID.normalizedReference(src), let replacement = lookup[cid] else { continue }
                try image.attr("src", replacement)
                changed = true
            }
            return changed ? (try body.html()) : bodyHTML
        } catch {
            AppLog.render.error("inline image rewrite failed; returning original body")
            return bodyHTML
        }
    }

    private static func normalizedLookup(from replacements: [String: String]) -> [String: String] {
        var lookup: [String: String] = [:]
        for (cid, replacement) in replacements {
            guard let normalized = MailContentID.normalizedIdentifier(cid) else { continue }
            lookup[normalized] = replacement
        }
        return lookup
    }

}
