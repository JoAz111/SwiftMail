// SPDX-License-Identifier: MIT

// Sanitizes hostile email HTML before it is persisted or rendered. The allowlist removes
// active content and unsafe attributes; a second pass applies the app's data-image prefix policy.

import Foundation
import SwiftSoup

/// Sanitizes untrusted Gmail HTML before it reaches the WebKit email renderer.
///
/// The allowlist removes active content and unsafe attributes; a second pass applies the explicit
/// remote-image policy while preserving safe inline `data:image/*` content. On parser failure the
/// sanitizer returns an empty safe document rather than exposing the original HTML.
enum MailHTMLSanitizer {
    /// Bump when the stored source/sanitized contract changes. Existing rows
    /// default to zero and are rehydrated lazily from Gmail.
    static let sourceRevision: Int64 = 2
    static let authorStyleAttribute = "data-swiftmail-author-style"
    static let authorStylesheetsAttribute = "data-swiftmail-author-stylesheets"

    enum RemoteImagePolicy {
        case preserve
        case strip
    }

    static func sanitize(
        _ html: String,
        remoteImages: RemoteImagePolicy = .preserve
    ) -> String {
        do {
            let prepared = try preparedBody(from: html)
            var clean = try SwiftSoup.clean(prepared.bodyHTML, MailHTMLAllowlist.value) ?? ""
            if !prepared.stylesheets.isEmpty {
                let data = try JSONEncoder().encode(prepared.stylesheets)
                let payload = data.base64EncodedString()
                clean += #"<template \#(authorStylesheetsAttribute)="\#(payload)"></template>"#
            }
            return try sanitizeImageSources(in: clean, remoteImages: remoteImages)
        } catch {
            AppLog.render.error("mail sanitization failed; returning safe fallback")
            return ""
        }
    }

    private static func preparedBody(from html: String) throws -> (
        bodyHTML: String,
        stylesheets: [String]
    ) {
        let document = try SwiftSoup.parse(html)
        let stylesheets = try document.select("style").array().map { $0.data() }

        for element in try document.getAllElements() {
            try element.removeAttr(authorStyleAttribute)
            try element.removeAttr(authorStylesheetsAttribute)
        }
        for element in try document.select("[style]") {
            let source = try element.attr("style")
            let inertSource = inertInlineCSS(source)
            if !inertSource.isEmpty {
                try element.attr(authorStyleAttribute, inertSource)
            }
        }
        for stylesheet in try document.select("style") {
            try stylesheet.remove()
        }
        return (try document.body()?.html() ?? "", stylesheets)
    }

    private static func containsExecutableCSS(_ css: String) -> Bool {
        let lower = css.lowercased()
        return ["expression(", "javascript:", "@import", "behavior:", "-moz-binding"]
            .contains { lower.contains($0) }
    }

    private static func inertInlineCSS(_ css: String) -> String {
        let disallowedProperties: Set<String> = [
            "position", "z-index", "visibility", "top", "right", "bottom", "left",
        ]
        return css.split(separator: ";").compactMap { declaration -> String? in
            guard let colon = declaration.firstIndex(of: ":") else { return nil }
            let property = declaration[..<colon]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !property.isEmpty,
                  !disallowedProperties.contains(property),
                  !containsExecutableCSS(String(declaration))
            else { return nil }
            return declaration.trimmingCharacters(in: .whitespacesAndNewlines)
        }.joined(separator: ";")
    }

    private static func sanitizeImageSources(
        in html: String,
        remoteImages: RemoteImagePolicy
    ) throws -> String {
        let document = try SwiftSoup.parseBodyFragment(html)
        for image in try document.select("img[src]") {
            let src = try image.attr("src")
            if shouldStripImageSource(src, remoteImages: remoteImages) {
                try image.removeAttr("src")
            }
        }
        return try document.body()?.html() ?? ""
    }

    private static func shouldStripImageSource(
        _ src: String,
        remoteImages: RemoteImagePolicy
    ) -> Bool {
        let lower = src.lowercased()
        if lower.hasPrefix("data:") {
            return !isSafeDataImageURL(src)
        }
        return remoteImages == .strip
            && (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
    }

    private static func isSafeDataImageURL(_ src: String) -> Bool {
        let lower = src.lowercased()
        return [
            "data:image/png",
            "data:image/jpeg",
            "data:image/jpg",
            "data:image/gif",
            "data:image/webp",
            "data:image/bmp",
            "data:image/avif",
        ].contains { lower.hasPrefix($0) }
    }
}
