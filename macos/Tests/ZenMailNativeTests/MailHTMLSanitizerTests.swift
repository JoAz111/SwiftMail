// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail HTML Sanitizer Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func sanitizerRemovesActiveContentAndUnsafeUrls() {
    let dirty = """
    <div onclick="steal()" style="position:fixed; color:#333; width:100px; background-image:url(javascript:steal)">
      <script>alert(1)</script><iframe src="https://example.test"></iframe>
      <a href="javascript:alert(1)" target="_blank">bad</a>
      <a href="https://example.test/ok" target="_blank">ok</a>
      <img src="https://example.test/tracker.png">
      <img src="data:text/html;base64,PHNjcmlwdD4=" onerror="steal()">
      <img src="data:image/png;base64,AAAA" width="12" height="13">
      <img src="data:image/svg+xml;base64,PHN2ZyBvbmxvYWQ9YWxlcnQoMSk+">
    </div>
    """

    let clean = MailHTMLSanitizer.sanitize(dirty)

    assertNoUnsafeSurface(clean)
    #expect(clean.contains("https://example.test/ok"))
    #expect(clean.contains("https://example.test/tracker.png"))
    #expect(clean.contains("data:image/png;base64,AAAA"))
    #expect(!clean.contains("data:image/svg+xml"))
    #expect(clean.contains("width=\"12\""))
    #expect(clean.contains("height=\"13\""))
    #expect(!clean.lowercased().contains("target="))
}

@Test func sanitizerPreservesMailLayoutMarkup() {
    let dirty = """
    <table class="outer" cellpadding="0" cellspacing="0" width="100%">
      <tr><td align="left" style="font-family:Arial; padding:12px; position:sticky">
        <font color="#333">Hello</font>
        <blockquote type="cite"><div class="gmail_quote">quoted</div></blockquote>
      </td></tr>
    </table>
    """

    let clean = MailHTMLSanitizer.sanitize(dirty)

    #expect(clean.contains("<table"))
    #expect(clean.contains("<tr"))
    #expect(clean.contains("<td"))
    #expect(clean.contains("class=\"outer\""))
    #expect(clean.contains("cellpadding=\"0\""))
    #expect(clean.contains("cellspacing=\"0\""))
    #expect(clean.contains("font-family"))
    #expect(clean.contains("<blockquote"))
    #expect(!clean.lowercased().contains("position:sticky"))
}

@Test func sanitizerCorpusCoversRequiredCasesAndStaysSafe() throws {
    let corpus = try corpusFiles(extension: "html", excludingSuffix: ".oracle.html")
    #expect(corpus.count >= 25)

    for file in corpus {
        let clean = MailHTMLSanitizer.sanitize(try String(contentsOf: file, encoding: .utf8))
        assertNoUnsafeSurface(clean, sourceLocation: SourceLocation(fileID: #fileID, filePath: #filePath, line: #line, column: #column))
    }
}

@Test func sanitizerOracleMatchesRustSecurityPolicyWhenDumpsExist() throws {
    let corpus = try corpusFiles(extension: "html", excludingSuffix: ".oracle.html")
    let oracleFiles = corpus.map { $0.deletingPathExtension().appendingPathExtension("oracle.html") }
    guard oracleFiles.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return }

    for file in corpus {
        let dirty = try String(contentsOf: file, encoding: .utf8)
        let swift = MailHTMLSanitizer.sanitize(dirty)
        let oracle = try String(contentsOf: file.deletingPathExtension().appendingPathExtension("oracle.html"), encoding: .utf8)

        let swiftSignature = securitySignature(swift)
        let oracleSignature = securitySignature(oracle)

        assertNoUnsafeSurface(swift)
        #expect(swiftSignature.keepsHttpsLink == oracleSignature.keepsHttpsLink)
        #expect(swiftSignature.keepsMailtoLink == oracleSignature.keepsMailtoLink)
        #expect(swiftSignature.keepsCidImage == oracleSignature.keepsCidImage || documentedPreservationDivergences[file.lastPathComponent]?.contains(.cidImage) == true)
        #expect(swiftSignature.keepsDataImage == oracleSignature.keepsDataImage || documentedPreservationDivergences[file.lastPathComponent]?.contains(.dataImage) == true)
        #expect(swiftSignature.keepsTable == oracleSignature.keepsTable)
        #expect(oracleSignature.unsafeTokens.isEmpty || documentedOracleDivergences[file.lastPathComponent] == oracleSignature.unsafeTokens)
    }
}

// MARK: - Presentation fidelity
//
// A CSS property the allowlist omits is deleted silently, so the message still
// renders — wrongly. Each case below pins a symptom seen in real mail rather
// than the property name alone.

@Test func sanitizerKeepsBrandedHeaderTypography() {
    let dirty = """
    <div style="text-transform:uppercase; letter-spacing:0.08em; word-spacing:2px; color:#6b7280">
      Public Launch
    </div>
    """

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    // Dropping text-transform re-renders "PUBLIC LAUNCH" as "Public Launch".
    #expect(clean.contains("text-transform:uppercase"))
    #expect(clean.contains("letter-spacing:0.08em"))
    #expect(clean.contains("word-spacing:2px"))
}

@Test func sanitizerKeepsRoundedCornersOnCardsAndButtons() {
    let dirty = """
    <a style="border-radius:9999px; padding:14px 28px">Get ZenMail</a>
    <div style="border-top-left-radius:12px; border-bottom-right-radius:12px"></div>
    """

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    #expect(clean.contains("border-radius:9999px"))
    #expect(clean.contains("border-top-left-radius:12px"))
    #expect(clean.contains("border-bottom-right-radius:12px"))
}

/// A leaked preheader shows the hidden preview line as the message's first
/// paragraph. Templates hide it with the properties Gmail honors, so all of
/// them have to survive together.
@Test func sanitizerKeepsHiddenPreheadersHidden() {
    let dirty = """
    <div style="display:none; max-height:0; overflow:hidden; opacity:0; font-size:1px">
      ZenMail is live - thanks to you.
    </div>
    """

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    #expect(clean.contains("display:none"))
    #expect(clean.contains("max-height:0"))
    #expect(clean.contains("overflow:hidden"))
    #expect(clean.contains("opacity:0"))
}

@Test func sanitizerKeepsBoxMetricsUsedBySpacerRows() {
    let dirty = """
    <table><tr><td style="height:24px; min-height:24px; line-height:24px; width:100%">x</td></tr></table>
    """

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    // `width` was allowed while `height` was not, collapsing spacer rows.
    #expect(clean.contains("height:24px"))
    #expect(clean.contains("min-height:24px"))
    #expect(clean.contains("width:100%"))
}

@Test func sanitizerKeepsBackgroundShorthandUsedByNewsletterCards() {
    let dirty = #"<div style="background:#f5f5f5; border:1px solid #e5e7eb">card</div>"#

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    #expect(clean.contains("background:#f5f5f5"))
}

@Test func sanitizerKeepsRightToLeftDirectionForHebrewAndArabicMail() {
    let dirty = #"<div style="direction:rtl; unicode-bidi:embed; text-align:right">שלום</div>"#

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    #expect(clean.contains("direction:rtl"))
    #expect(clean.contains("unicode-bidi:embed"))
}

@Test func sanitizerPreservesGmailStylesheetsAsInertRendererInput() {
    let dirty = """
    <html><head><style>
      .headline { text-transform: uppercase; }
      @media screen and (max-width: 600px) { .column { display: block; width: 100%; } }
    </style></head><body><h1 class="headline">Launch</h1></body></html>
    """

    let clean = MailHTMLSanitizer.sanitize(dirty)

    #expect(clean.contains("data-zenmail-author-stylesheets="))
    #expect(!clean.lowercased().contains("<style"))
    #expect(clean.contains("Launch"))
}

@Test func sanitizerRetainsOriginalInlineCSSForTheIsolatedWebKitPolicy() {
    let dirty = #"<div style="background-image:url(https://cdn.example.test/hero.png);max-width:600px">Launch</div>"#

    let clean = MailHTMLSanitizer.sanitize(dirty)

    #expect(clean.contains("data-zenmail-author-style="))
    #expect(clean.contains("cdn.example.test"))
    #expect(normalizedDeclarations(clean).contains("max-width:600px"))
}

// MARK: - Security regressions for the widened CSS surface
//
// Property names widened; values stayed the boundary. These must hold before
// and after the allowlist change.

@Test func sanitizerStillBlocksResourceLoadingThroughNewlyAllowedProperties() {
    let dirty = """
    <div style="background:url(https://tracker.test/p.gif) #fff;
                background-image:url('https://tracker.test/q.gif');
                overflow:hidden">x</div>
    """

    let clean = MailHTMLSanitizer.sanitize(dirty)

    // The declarations are inert renderer input. They must not survive in the
    // active style attribute; WebKit later applies the remote-image policy.
    let activeStyle = clean
        .replacingOccurrences(
            of: #" data-zenmail-author-style="[^"]*""#,
            with: "",
            options: .regularExpression
        )
    #expect(!activeStyle.lowercased().contains("tracker.test"))
    #expect(!activeStyle.lowercased().contains("url("))
    // The safe declaration sharing that attribute still survives.
    #expect(normalizedDeclarations(clean).contains("overflow:hidden"))
}

@Test func sanitizerStillBlocksActiveContentThroughNewlyAllowedProperties() {
    let dirty = """
    <div style="height:expression(alert(1)); background:expression(alert(2)); color:#333">x</div>
    """

    let clean = MailHTMLSanitizer.sanitize(dirty)

    #expect(!clean.lowercased().contains("expression("))
    #expect(normalizedDeclarations(clean).contains("color:#333"))
}

@Test func sanitizerNeverCarriesExecutableCSSIntoTheInertPayload() {
    let dirty = #"<div style="background:url(javascript:steal());color:#333">x</div>"#

    let clean = MailHTMLSanitizer.sanitize(dirty)

    #expect(!clean.lowercased().contains("javascript:"))
    #expect(!clean.lowercased().contains("url(javascript"))
    #expect(normalizedDeclarations(clean).contains("color:#333"))
}

/// Overlay and stacking stay out: the app renders its own message chrome into
/// the same document, so email content must not float above or hide beneath it.
@Test func sanitizerStillRejectsOverlayAndPositioningProperties() {
    let dirty = """
    <div style="position:fixed; top:0; left:0; z-index:9999; visibility:hidden; color:#333">x</div>
    """

    let clean = normalizedDeclarations(MailHTMLSanitizer.sanitize(dirty))

    #expect(!clean.contains("position:"))
    #expect(!clean.contains("z-index"))
    #expect(!clean.contains("visibility"))
    #expect(clean.contains("color:#333"))
}

@Test func sanitizerDropsTheStyleAttributeWhenNoDeclarationSurvives() {
    let dirty = #"<div style="position:absolute; z-index:5">x</div>"#

    let clean = MailHTMLSanitizer.sanitize(dirty)

    #expect(!clean.lowercased().contains("style="))
    #expect(clean.contains("x"))
}

@Test func sanitizerHandlesEmptyAndStyleFreeInput() {
    #expect(MailHTMLSanitizer.sanitize("") == "")
    #expect(MailHTMLSanitizer.sanitize("<p>plain</p>").contains("plain"))
}

/// Inline styles are re-serialized by the sanitizer, so assertions normalize
/// whitespace instead of depending on the exact spacing it emits.
private func normalizedDeclarations(_ html: String) -> String {
    html.lowercased().replacingOccurrences(of: " ", with: "")
}

private func corpusFiles(extension ext: String, excludingSuffix suffix: String) throws -> [URL] {
    let root = try #require(Bundle.module.url(
        forResource: "corpus",
        withExtension: nil,
        subdirectory: "Fixtures"
    ))
    return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == ext && !$0.lastPathComponent.hasSuffix(suffix) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

private func assertNoUnsafeSurface(
    _ html: String,
    sourceLocation: SourceLocation = SourceLocation(fileID: #fileID, filePath: #filePath, line: #line, column: #column)
) {
    let lower = html.lowercased()
    for token in ["<script", "<object", "<embed", "<applet", "<iframe", "<form", "<input", "<meta", "<base", "<link"] {
        #expect(!lower.contains(token), sourceLocation: sourceLocation)
    }
    #expect(!lower.contains("javascript:"), sourceLocation: sourceLocation)
    #expect(!lower.contains("data:text"), sourceLocation: sourceLocation)
    #expect(!lower.contains("expression("), sourceLocation: sourceLocation)
    #expect(!lower.contains("url(javascript"), sourceLocation: sourceLocation)
    #expect(!lower.contains("position:fixed"), sourceLocation: sourceLocation)
    #expect(!lower.contains("position:sticky"), sourceLocation: sourceLocation)
    #expect(!lower.contains(" onload="), sourceLocation: sourceLocation)
    #expect(!lower.contains(" onclick="), sourceLocation: sourceLocation)
    #expect(!lower.contains(" onerror="), sourceLocation: sourceLocation)
}

private struct SecuritySignature: Equatable {
    var unsafeTokens: Set<String>
    var keepsHttpsLink: Bool
    var keepsMailtoLink: Bool
    var keepsCidImage: Bool
    var keepsDataImage: Bool
    var keepsTable: Bool
}

private func securitySignature(_ html: String) -> SecuritySignature {
    let lower = html.lowercased()
    let unsafeTokens = Set(
        ["<script", "<meta", "javascript:", "expression(", "url(javascript", "position:fixed", "position:sticky", " onerror="]
            .filter { lower.contains($0) }
    )
    return SecuritySignature(
        unsafeTokens: unsafeTokens,
        keepsHttpsLink: lower.contains("href=\"https://safe.example"),
        keepsMailtoLink: lower.contains("mailto:help@example.test"),
        keepsCidImage: lower.contains("cid:logo"),
        keepsDataImage: lower.contains("data:image"),
        keepsTable: lower.contains("<table")
    )
}

private let documentedOracleDivergences: [String: Set<String>] = [
    "14-css-expression.html": ["expression("],
    "15-css-url-javascript.html": ["javascript:", "url(javascript"],
    "20-head-meta-base-link.html": ["<meta"],
    "22-sticky-position.html": ["position:sticky"],
]

private enum PreservationDivergence {
    case cidImage
    case dataImage
}

private let documentedPreservationDivergences: [String: Set<PreservationDivergence>] = [
    "05-data-image.html": [.dataImage],
    "06-cid-image.html": [.cidImage],
]
