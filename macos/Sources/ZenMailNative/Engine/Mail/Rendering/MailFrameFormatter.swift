// SPDX-License-Identifier: MIT

// Wraps one sanitized message body as an isolated iframe document with explicit CSP,
// appearance variables, responsive media rules, and author-color handling. Thread-card
// assembly and WebKit navigation remain outside this formatter.

import Foundation

enum MailFrameFormatter {
    enum QuotedHistoryPresentation: Equatable, Sendable {
        case collapse
        case preserve
    }

    static func document(
        bodyHTML: String,
        remoteImages: Bool = true,
        darkMode: Bool = false,
        optimizeThreadQuotedHistory: Bool = false,
        isThreadCard: Bool = false,
        quotedHistory: QuotedHistoryPresentation = .collapse
    ) -> String {
        let originalBodyHTML = bodyHTML
        let threadContent = optimizeThreadQuotedHistory && quotedHistory != .preserve
            ? MailContentTrimmer.threadCard(bodyHTML)
            : nil
        var bodyHTML = threadContent?.visibleHTML ?? bodyHTML
        let styled = !isColorNeutral(originalBodyHTML)
        if let threadContent {
            bodyHTML = appendCollapsedHistory(
                threadContent.collapsedHTML,
                to: bodyHTML
            )
        } else if quotedHistory == .collapse {
            bodyHTML = collapseQuotedHistory(in: bodyHTML)
        }
        let htmlAttributes = htmlAttributes(
            styled: styled,
            darkMode: darkMode,
            remoteImages: remoteImages
        )
        // Authored layouts usually provide their own outer inset. Inside a
        // thread card, avoid stacking another top gutter above styled mail.
        let canvasPadding = isThreadCard
            ? (styled ? "0 12px 18px" : "6px 12px 16px")
            : (styled ? "18px 22px 26px" : "16px 22px 28px")
        return """
        <!doctype html>
        <html\(htmlAttributes)>
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: cid: \(EmailHTMLDocument.renderingScheme):\(remoteImages ? " http: https:" : ""); media-src data: cid:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-src 'none'; object-src 'none';">
        \(baseCSS)
              img, video { max-width: 100%; height: auto; }
              table { max-width: 100%; }
              pre, code { white-space: pre-wrap; word-break: break-word; }
              .zen-email-canvas {
                box-sizing: border-box;
                max-width: 100%;
                overflow-x: auto;
                background: var(--zen-email-bg);
                padding: \(canvasPadding);
              }
              \(quotedHistoryCSS)
            </style>
          </head>
          <body>
            <div class="zen-email-canvas">\(bodyHTML)</div>
          </body>
        </html>
        """
    }

    /// True when the body never declares its own colors, so it is safe to
    /// restyle for either appearance without breaking author-intended
    /// contrast. Canonical home — `EmailHTMLDocument` delegates here.
    static func isColorNeutral(_ html: String) -> Bool {
        let lower = html.lowercased()
        return !["color:", "color=", "bgcolor", "background:", "background-color", "background="]
            .contains { lower.contains($0) }
            && !lower.contains(MailHTMLSanitizer.authorStylesheetsAttribute)
    }

    static let darkCanvasCSSColor = "#1c1c1e"

    static func collapseQuotedHistory(in html: String) -> String {
        let trimmed = MailContentTrimmer.trim(html)
        return appendCollapsedHistory(trimmed.collapsedHTML, to: trimmed.visibleHTML)
    }

    private static func appendCollapsedHistory(_ collapsedHTML: String?, to visibleHTML: String) -> String {
        guard let collapsedHTML else { return visibleHTML }
        return visibleHTML + """
        <details class="zen-quoted-history"><summary class="zen-quoted-history-toggle">\
        <span class="zen-quote-show">Show quoted history</span><span class="zen-quote-hide">Hide quoted history</span></summary>\
        <div class="zen-quoted-history-content">\(collapsedHTML)</div></details>
        """
    }

    static let quotedHistoryCSS = """
    .zen-quoted-history { margin-top: 12px; }
    .zen-quoted-history > summary::-webkit-details-marker { display: none; }
    .zen-quoted-history-toggle {
      display: inline-flex !important; align-items: center; gap: 7px;
      list-style: none; padding: 4px 9px; border-radius: 6px;
      background: rgba(127,127,127,0.08);
      color: var(--zen-secondary-label-color); font: 500 12px/1.4 -apple-system, sans-serif;
      cursor: pointer; user-select: none;
    }
    .zen-quoted-history-toggle::before {
      content: ""; width: 5px; height: 5px; border: solid currentColor;
      border-width: 0 1.5px 1.5px 0; transform: rotate(-45deg);
    }
    .zen-quoted-history-toggle:hover { background: rgba(127,127,127,0.16); }
    .zen-quoted-history[open] > summary::before { transform: rotate(45deg); }
    .zen-quoted-history[open] .zen-quote-show,
    .zen-quoted-history:not([open]) .zen-quote-hide { display: none !important; }
    .zen-quoted-history-content { margin-top: 8px; }
    """

    private static func htmlAttributes(
        styled: Bool,
        darkMode: Bool,
        remoteImages: Bool
    ) -> String {
        var attributes: [String] = []
        if styled {
            attributes.append(#"class="zen-mail-forced-light""#)
        }
        if darkMode {
            attributes.append(#"data-zenmail-requested-dark-mode="true""#)
            if styled {
                attributes.append(#"data-zenmail-appearance="pending""#)
            } else {
                attributes.append(#"data-zenmail-dark-mode="true""#)
            }
        }
        attributes.append(#"data-zenmail-remote-images="\#(remoteImages ? "true" : "false")""#)
        guard !attributes.isEmpty else { return "" }
        return " " + attributes.joined(separator: " ")
    }

    private static let baseCSS = """
            <style data-zenmail-owned-style="true">
              :root {
                color-scheme: light dark;
                --zen-label-color: var(--NSColor_labelColor, CanvasText);
                --zen-text-color: var(--NSColor_textColor, CanvasText);
                --zen-secondary-label-color: var(--NSColor_secondaryLabelColor, GrayText);
                --zen-link-color: var(--NSColor_linkColor, LinkText);
                --zen-separator-color: var(--NSColor_separatorColor, rgba(127,127,127,0.28));
                --zen-email-bg: Canvas;
                --zen-email-fg: var(--zen-text-color);
                --zen-email-force-light-fg: #1a1a1a;
                --zen-email-dark-border: #3d4046;
              }
              :root:not([data-zenmail-dark-mode="true"]) {
                --zen-secondary-label-color: #626267;
              }
              :root[data-zenmail-dark-mode="true"] {
                color-scheme: dark;
                --zen-secondary-label-color: rgba(240,240,242,0.72);
                --zen-link-color: #7ab6ff;
                --zen-separator-color: rgba(255,255,255,0.14);
                --zen-email-bg: \(darkCanvasCSSColor);
                --zen-email-fg: #f0f0f2;
              }
              :root.zen-mail-forced-light {
                color-scheme: light;
                background: #ffffff;
                color: var(--zen-email-force-light-fg);
                --zen-email-bg: #ffffff;
                --zen-email-fg: var(--zen-email-force-light-fg);
                --zen-link-color: #0b66c3;
              }
              :root[data-zenmail-appearance="pending"] {
                background: \(darkCanvasCSSColor);
                --zen-email-bg: \(darkCanvasCSSColor);
              }
              :root[data-zenmail-appearance="pending"] .zen-email-canvas {
                visibility: hidden;
              }
              html, body { margin: 0; background: var(--zen-email-bg); }
              body {
                box-sizing: border-box;
                color: var(--zen-email-fg);
                font: 15px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif;
                -webkit-text-size-adjust: 100%;
                word-break: break-word;
                overflow-x: hidden;
              }
              a { color: var(--zen-link-color); }
              blockquote {
                margin: 0.4em 0 0.4em 2px;
                padding-left: 12px;
                border-left: 2px solid var(--zen-separator-color);
                color: var(--zen-secondary-label-color);
              }
        """
}
