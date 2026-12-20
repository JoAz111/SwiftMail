// SPDX-License-Identifier: MIT

// Defines the only HTML tags, attributes, CSS properties, and image protocols allowed to
// survive message sanitization. Rendering policy is separate; this file is the hostile-
// input boundary that `MailHTMLSanitizer` applies before persistence or WebKit.
//
// This active inline-style fallback covers the Gmail properties most likely to affect
// message fidelity. The original inline declarations and style sheets are stored inertly;
// `MailAuthorStylePolicy.js` applies the broader Gmail-compatible policy inside the
// isolated WebKit message frame while enforcing the current remote-image setting.
//
// Deliberately excluded, matching Gmail: `position`, `z-index`, and `visibility`. The app
// keeps message content in a constrained frame, and these properties are unnecessary for
// normal mail while making deceptive overlays and hidden content easier to construct.

import SwiftSoup

enum MailHTMLAllowlist {
    static let value: Whitelist = {
        do {
            return try Whitelist.relaxed()
                .addTags("center", "font")
                .addAttributes(
                    ":all",
                    "align", "bgcolor", "border", "cellpadding", "cellspacing", "class",
                    "data-swiftmail-author-style", "dir", "height", "id", "lang", "style",
                    "valign", "width"
                )
                .addAttributes("font", "color", "face", "size")
                .addAttributes("td", "bgcolor", "valign")
                .addAttributes("th", "bgcolor", "valign")
                .addAttributes("table", "bgcolor", "border", "cellpadding", "cellspacing")
                .addCSSProperties(
                    ":all",
                    "background", "background-clip", "background-color", "background-image",
                    "background-origin", "background-position", "background-repeat",
                    "background-size", "border", "border-bottom", "border-bottom-color",
                    "border-bottom-left-radius", "border-bottom-right-radius",
                    "border-bottom-style", "border-bottom-width", "border-collapse",
                    "border-color", "border-left", "border-left-color", "border-left-style",
                    "border-left-width", "border-radius", "border-right", "border-right-color",
                    "border-right-style", "border-right-width", "border-spacing", "border-style",
                    "border-top", "border-top-color", "border-top-left-radius",
                    "border-top-right-radius", "border-top-style", "border-top-width",
                    "border-width", "box-sizing", "caption-side", "clear", "color", "direction",
                    "display", "empty-cells", "float", "font", "font-family", "font-size",
                    "font-style", "font-weight", "height", "letter-spacing", "line-height",
                    "list-style", "list-style-position", "list-style-type", "margin",
                    "margin-bottom", "margin-left", "margin-right", "margin-top", "max-height",
                    "max-width", "min-height", "min-width", "opacity", "overflow", "overflow-x",
                    "overflow-y", "padding", "padding-bottom", "padding-left", "padding-right",
                    "padding-top", "table-layout", "text-align", "text-decoration", "text-indent",
                    "text-overflow", "text-transform", "unicode-bidi", "vertical-align",
                    "white-space", "width", "word-break", "word-spacing", "word-wrap"
                )
                .addProtocols("img", "src", "http", "https", "cid", "data")
                .urlWhitespace(.trim)
        } catch {
            preconditionFailure("Mail HTML allowlist failed to build: \(error)")
        }
    }()
}
