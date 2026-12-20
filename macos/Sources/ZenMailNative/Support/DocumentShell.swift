// SPDX-License-Identifier: MIT

import Foundation

extension EmailHTMLDocument {
    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func escapeAttribute(_ text: String) -> String {
        escape(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: - Shared canvas CSS

    /// Canvas rules for color-neutral bodies (used by single and card modes).
    static let adaptiveCanvasCSS = """
    html, body { margin: 0; background: var(--zen-email-bg); }
    body { color: var(--zen-email-fg); }
    a { color: var(--zen-link-color); }
    blockquote {
      margin: 0.4em 0 0.4em 2px;
      padding-left: 12px;
      border-left: 2px solid var(--zen-separator-color);
      color: var(--zen-secondary-label-color);
    }
    .zen-email-canvas { padding: 8px 22px 20px; }
    """

    /// Canvas rules for author-styled bodies: app chrome stays adaptive, while
    /// the author content keeps a forced-light white card.
    static let styledCanvasCSS = """
    html, body { margin: 0; background: transparent; }
    body { color: var(--zen-email-fg); }
    .zen-email-author-styled {
      color-scheme: light;
      background: #ffffff;
      color: #1a1a1a;
      border-radius: 10px;
      padding: 18px 22px 26px;
      margin: 0 12px 12px;
    }
    .zen-email-author-styled a { color: #0b66c3; }
    :root[data-zenmail-dark-mode="true"] .zen-email-author-styled {
      color-scheme: dark;
      background: transparent;
      color: var(--zen-email-fg);
      border-radius: 0;
    }
    :root[data-zenmail-dark-mode="true"] .zen-email-author-styled a {
      color: var(--zen-link-color);
    }
    """

    static func document(
        css: String,
        bodyHTML: String,
        remoteImages: Bool,
        canvasClass: String,
        darkMode: Bool = false,
        pendingDarkAppearance: Bool = false
    ) -> String {
        document(
            css: css,
            rawBody: "<div class=\"\(canvasClass)\">\(bodyHTML)</div>",
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingDarkAppearance: pendingDarkAppearance
        )
    }

    static func document(
        css: String,
        rawBody: String,
        remoteImages: Bool,
        frameSource: String = "'none'",
        darkMode: Bool = false,
        pendingDarkAppearance: Bool = false
    ) -> String {
        var attributes: [String] = []
        if pendingDarkAppearance {
            attributes.append(#"class="zen-mail-forced-light""#)
        }
        if darkMode {
            attributes.append(#"data-zenmail-requested-dark-mode="true""#)
            if pendingDarkAppearance {
                attributes.append(#"data-zenmail-appearance="pending""#)
            } else {
                attributes.append(#"data-zenmail-dark-mode="true""#)
            }
        }
        let htmlAttributes = attributes.isEmpty ? "" : " " + attributes.joined(separator: " ")
        return """
        <!doctype html>
        <html\(htmlAttributes)>
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: cid: \(renderingScheme):\(remoteImages ? " http: https:" : ""); media-src data: cid:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-src \(frameSource); object-src 'none';">
            <style data-zenmail-owned-style="true">
        \(documentCSS)
            </style>
            <style data-zenmail-dynamic-style="true">\(css)</style>
          </head>
          <body>
            \(rawBody)
          </body>
        </html>
        """
    }

    private static let documentCSS = """
              :root {
                color-scheme: light dark;
                --zen-label-color: var(--NSColor_labelColor, CanvasText);
                --zen-text-color: var(--NSColor_textColor, CanvasText);
                --zen-secondary-label-color: var(--NSColor_secondaryLabelColor, GrayText);
                --zen-link-color: var(--NSColor_linkColor, LinkText);
                --zen-separator-color: var(--NSColor_separatorColor, rgba(127,127,127,0.28));
                --zen-draft-color: #2f8f4e;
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
                --zen-draft-color: #68d391;
                --zen-email-bg: \(MailFrameFormatter.darkCanvasCSSColor);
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
                background: \(MailFrameFormatter.darkCanvasCSSColor);
                --zen-email-bg: \(MailFrameFormatter.darkCanvasCSSColor);
              }
              :root[data-zenmail-appearance="pending"] .zen-email-canvas {
                visibility: hidden;
              }
              body {
                box-sizing: border-box;
                background: var(--zen-email-bg);
                color: var(--zen-email-fg);
                font: 15px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif;
                -webkit-text-size-adjust: 100%;
                word-break: break-word;
                overflow-x: hidden;
              }
              img, video { max-width: 100%; height: auto; }
              img:not([src]), img[src=""] { display: none !important; }
              table { max-width: 100%; }
              pre { white-space: pre-wrap; word-break: break-word; }
              code { word-break: break-word; }
              hr.zen-msg-sep {
                border: none;
                border-top: 1px solid var(--zen-separator-color);
                margin: 26px 0;
              }
        """
}
