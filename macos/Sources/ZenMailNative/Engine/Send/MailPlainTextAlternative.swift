// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine Mail Plain Text Alternative layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import Foundation
import SwiftSoup

/// Produces the readable text/plain representation paired with an outgoing
/// HTML message. The DOM traversal preserves user-visible paragraph breaks and
/// expands anchors so a plain-text client does not lose the destination.
enum MailPlainTextAlternative {
    static func make(from html: String) -> String {
        do {
            let document = try SwiftSoup.parseBodyFragment(html)
            guard let body = document.body() else { return "" }
            let visitor = PlainTextVisitor()
            try body.traverse(visitor)
            return visitor.value
        } catch {
            // The HTML alternative remains authoritative if a malformed draft
            // cannot be parsed. Do not emit markup as a misleading text body.
            return ""
        }
    }
}

private final class PlainTextVisitor: NodeVisitor {
    private static let blockElements: Set<String> = [
        "article", "blockquote", "div", "footer", "h1", "h2", "h3", "h4",
        "h5", "h6", "header", "li", "p", "pre", "section", "table", "tr",
    ]
    private static let ignoredElements: Set<String> = ["head", "noscript", "script", "style", "template", "title"]

    private var text = ""
    private var ignoredDepth = 0

    var value: String {
        text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    func head(_ node: Node, _ depth: Int) throws {
        if let element = node as? Element {
            let name = element.nodeName().lowercased()
            if Self.ignoredElements.contains(name) {
                ignoredDepth += 1
                return
            }
            guard ignoredDepth == 0 else { return }
            if name == "br" || Self.blockElements.contains(name) {
                appendNewline()
            }
            return
        }

        guard ignoredDepth == 0, let textNode = node as? TextNode else { return }
        appendText(textNode.getWholeText())
    }

    func tail(_ node: Node, _ depth: Int) throws {
        guard let element = node as? Element else { return }
        let name = element.nodeName().lowercased()
        if Self.ignoredElements.contains(name) {
            ignoredDepth -= 1
            return
        }
        guard ignoredDepth == 0 else { return }

        if name == "a" {
            let href = try element.attr("href").trimmingCharacters(in: .whitespacesAndNewlines)
            if !href.isEmpty {
                appendText("(\(href))")
            }
        }
        if Self.blockElements.contains(name) {
            appendNewline()
        }
    }

    private func appendText(_ value: String) {
        let normalized = value
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return }
        if let last = text.last, !last.isWhitespace {
            text.append(" ")
        }
        text += normalized
    }

    private func appendNewline() {
        while text.last?.isWhitespace == true {
            text.removeLast()
        }
        guard !text.isEmpty, text.last != "\n" else { return }
        text.append("\n")
    }
}
