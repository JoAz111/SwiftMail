// SPDX-License-Identifier: MIT
//
// WebKit integration coverage for author-styled dark-mode email rendering.

import AppKit
import Foundation
import Testing
import WebKit
@testable import SwiftMail

extension MailRenderingRuleListTests {
    enum DarkFallbackCase: String, CaseIterable, Sendable {
        case modernComputedColor
        case compositedOpacity
        case boxlessTextBackground
        case oversizedDocument

        var html: String {
            switch self {
            case .modernComputedColor:
                return """
                <style>
                  .surface { background: #ffffff; }
                  .modern-color { color: color(display-p3 0.03 0.03 0.03); }
                </style>
                <div class="surface"><span id="target" class="modern-color">Modern color</span></div>
                """
            case .compositedOpacity:
                return """
                <style>
                  .faded { background: #ffffff; color: #111111; opacity: 0.2; }
                </style>
                <div id="target" class="faded">Faded text</div>
                """
            case .boxlessTextBackground:
                return """
                <style>
                  .boxless { display: contents; background: #ffd84d; color: #111111; }
                </style>
                <div id="target" class="boxless">Boxless text</div>
                """
            case .oversizedDocument:
                return """
                <style>
                  .many { background: #ffffff; color: #111111; }
                </style>
                <div id="target" class="many">
                  \(String(repeating: "<span>Bounded text</span>", count: 2_001))
                </div>
                """
            }
        }
    }

    @MainActor @Test func isolatedDarkFrameKeepsAuthorCSSReadableAfterPolicyReplay() async throws {
        let sanitized = MailHTMLSanitizer.sanitize("""
        <style>
          .sheet-light { background: #ffffff; color: #111111; }
          .sheet-hsl { color: hsl(0 0% 7%); }
          .brand { background: #ffd84d; color: #111111; }
          .sender-dark { background: #ffffff; color: #111111; }
          .sender-responsive { background: #ffd84d; color: #111111; max-width: 800px; }
          .stateful { color: #111111; }
          .stateful:hover { background: #ffffff; color: #111111; }
          .stateful::first-letter { color: #111111; }
          .attribute-state { background: #ffd84d; color: #111111; }
          .attribute-state[open] { background: #1c1c1e; color: #111111; }
          @media (prefers-color-scheme: dark) {
            .sender-dark { background: #1b1d20; color: #f4f5f7; }
          }
          @media screen and (prefers-color-scheme: dark) and (max-width: 600px) {
            .sender-responsive {
              background: #1c1c1e;
              color: #111111;
              max-width: 600px;
              text-transform: uppercase;
            }
          }
        </style>
        <div id="inline-light" style="background:#ffffff;color:#111111">Inline light</div>
        <div id="sheet-light" class="sheet-light">Stylesheet light</div>
        <div id="sheet-hsl" class="sheet-hsl">Stylesheet HSL</div>
        <div id="brand" class="brand">Brand block</div>
        <div id="sender-dark" class="sender-dark">Sender dark mode</div>
        <div id="sender-responsive" class="sender-responsive">Responsive sender mode</div>
        <div id="stateful" class="stateful">Stateful color</div>
        <div id="attribute-state" class="attribute-state">Attribute state</div>
        <div id="blocked-hero" style="background:#fff url(https://images.example.test/hero.png);color:#111">Blocked hero</div>
        """)
        let message = MailMessage(
            id: "dark-styled-message",
            threadID: "dark-styled-thread",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Dark styled",
            timestamp: 1_780_000_000,
            bodyHTML: sanitized,
            bodyText: "Dark styled"
        )
        let document = EmailHTMLDocument.makeRendered(
            messages: [message],
            remoteImages: false,
            darkMode: true
        )
        let fixture = try await mountEmail(document, presentationID: message.threadID)
        defer { Self.tearDownAndRetainWebKitLifetime(fixture) }

        try await applyDarkAuthorScenario(in: fixture.webView)
        let values: DarkAuthorStyleSnapshot = try await waitForSnapshot(
            in: fixture.webView,
            script: darkAuthorStyleSnapshotScript
        ) { _ in true }

        #expect(values.darkMode)
        #expect(values.frameReady)
        #expect(values.appearanceDurationMilliseconds < 30)
        #expect(values.lightAuthorMedia == "not all")
        #expect(!values.darkAuthorCSS.contains(":hover"))
        #expect(!values.darkAuthorCSS.contains("::first-letter"))
        #expect(!values.darkAuthorCSS.contains(".attribute-state[open]"))
        #expect(values.darkAuthorCSS.contains("max-width:600px"))
        #expect(values.darkAuthorCSS.contains("text-transform:uppercase"))
        #expect(!values.darkAuthorCSS.contains("background:#1c1c1e"))
        #expect(values.lightAuthorCSS.contains(":hover"))
        #expect(values.lightAuthorCSS.contains("::first-letter"))
        #expect(values.lightAuthorCSS.contains(".attribute-state[open]"))
        for key in [
            "inline", "sheet", "hsl", "brand", "sender", "senderResponsive",
            "stateful", "attributeState", "blockedHero",
        ] {
            let result = try #require(values.elements[key])
            let contrast = try contrastRatio(
                for: result,
                canvasBackground: values.canvasBackground
            )
            #expect(
                contrast >= 4.5,
                "\(key) must remain readable after author CSS is restored"
            )
        }
        for key in ["inline", "sheet"] {
            let result = try #require(values.elements[key])
            #expect(result.background == "rgb(28, 28, 30)")
            #expect(result.color == "rgb(240, 240, 242)")
        }
        let brand = try #require(values.elements["brand"])
        #expect(brand.background == "rgb(255, 216, 77)")
        #expect(brand.color == "rgb(17, 17, 17)")
        let sender = try #require(values.elements["sender"])
        #expect(sender.background == "rgb(27, 29, 32)")
        #expect(sender.color == "rgb(244, 245, 247)")
        let senderResponsive = try #require(values.elements["senderResponsive"])
        #expect(senderResponsive.background == "rgb(255, 216, 77)")
        #expect(senderResponsive.color == "rgb(17, 17, 17)")
        #expect(senderResponsive.maxWidth == "600px")
        #expect(senderResponsive.textTransform == "uppercase")
        let attributeState = try #require(values.elements["attributeState"])
        #expect(attributeState.background == "rgb(255, 216, 77)")
        #expect(attributeState.color == "rgb(17, 17, 17)")
        let blockedHero = try #require(values.elements["blockedHero"])
        #expect(blockedHero.backgroundImage == "none")

        let duringCopy: ClipboardAppearanceSnapshot = try await waitForSnapshot(
            in: fixture.webView,
            script: clipboardAppearanceSnapshotScript
        ) { $0.forcedLight }
        #expect(!duringCopy.darkMode)
        #expect(duringCopy.background == "rgb(255, 255, 255)")
        #expect(duringCopy.color == "rgb(17, 17, 17)")
        #expect(duringCopy.darkAuthorMedia == "not all")
        #expect(duringCopy.lightAuthorMedia == "all")

        let restored: DarkAuthorStyleSnapshot = try await waitForSnapshot(
            in: fixture.webView,
            script: darkAuthorStyleSnapshotScript
        ) { $0.darkMode }
        #expect(!restored.forcedLight)
        #expect(restored.elements["inline"]?.background == "rgb(28, 28, 30)")
        #expect(restored.elements["inline"]?.color == "rgb(240, 240, 242)")
    }

    @MainActor @Test func isolatedDarkFrameFallsBackToLightForTextOverComplexBackground() async throws {
        let sanitized = MailHTMLSanitizer.sanitize("""
        <style>
          .hero {
            background-color: #ffffff;
            background-image: linear-gradient(#ffffff, #ffffff);
            color: #111111;
          }
          @media (prefers-color-scheme: dark) {
            .hero {
              background-color: #1b1d20;
              background-image: linear-gradient(#1b1d20, #1b1d20);
              color: #f4f5f7;
            }
          }
        </style>
        <div id="hero" class="hero">Text over an authored image</div>
        """)
        let message = MailMessage(
            id: "complex-background-message",
            threadID: "complex-background-thread",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Complex background",
            timestamp: 1_780_000_000,
            bodyHTML: sanitized,
            bodyText: "Text over an authored image"
        )
        let document = EmailHTMLDocument.makeRendered(
            messages: [message],
            remoteImages: false,
            darkMode: true
        )
        let fixture = try await mountEmail(document, presentationID: message.threadID)
        defer { Self.tearDownAndRetainWebKitLifetime(fixture) }

        let values = try await darkFallbackSnapshot(in: fixture.webView)

        #expect(!values.darkMode)
        #expect(values.forcedLight)
        #expect(values.frameReady)
        #expect(values.appearanceDurationMilliseconds < 30)
        #expect(values.color == "rgb(17, 17, 17)")
        #expect(values.backgroundImage.contains("linear-gradient"))
        #expect(values.backgroundImage.contains("rgb(255, 255, 255)"))
        #expect(values.canvasBackground == "rgb(255, 255, 255)")
        #expect(values.canvasColor == "rgb(26, 26, 26)")
    }

    @MainActor @Test func nativeCopySerializesLightAuthorColorsThenRestoresDark() async throws {
        let message = MailMessage(
            id: "native-copy-message",
            threadID: "native-copy-thread",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Native copy",
            timestamp: 1_780_000_000,
            bodyHTML: MailHTMLSanitizer.sanitize(
                #"<div id="copy-target" style="background-color:#ffffff;color:#111111">Native copy source</div>"#
            ),
            bodyText: "Native copy source"
        )
        let document = EmailHTMLDocument.makeRendered(
            messages: [message],
            remoteImages: false,
            darkMode: true
        )
        let fixture = try await mountEmail(document, presentationID: message.threadID)
        defer { Self.tearDownAndRetainWebKitLifetime(fixture) }

        let initial: NativeCopyFrameSnapshot = try await waitForSnapshot(
            in: fixture.webView,
            script: nativeCopyFrameSnapshotScript
        ) { $0.darkMode && $0.frameReady }
        #expect(initial.color == "rgb(240, 240, 242)")
        #expect(initial.background == "rgb(28, 28, 30)")

        let selected = try #require(
            try await fixture.webView.evaluateJavaScript(selectNativeCopyTargetScript) as? String
        )
        #expect(selected == "Native copy source")
        fixture.window.makeKeyAndOrderFront(nil)
        #expect(fixture.window.makeFirstResponder(fixture.webView))

        let pasteboard = NSPasteboard.general
        let previousPasteboard = PasteboardContents(pasteboard)
        defer { previousPasteboard.restore(to: pasteboard) }
        pasteboard.clearContents()
        let emptyChangeCount = pasteboard.changeCount

        let copied = NSApplication.shared.sendAction(
            #selector(NSText.copy(_:)),
            to: fixture.webView,
            from: nil
        )
        #expect(copied)
        let pasteboardDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < pasteboardDeadline,
              (pasteboard.changeCount <= emptyChangeCount
               || pasteboard.string(forType: .html) == nil
               || pasteboard.data(forType: .rtf) == nil) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pasteboardUpdated = pasteboard.changeCount > emptyChangeCount
            && pasteboard.string(forType: .html) != nil
            && pasteboard.data(forType: .rtf) != nil
        try #require(pasteboardUpdated)

        let html = try #require(
            pasteboard.string(forType: .html)?.lowercased(),
            "Native copy types: \(pasteboard.types?.map(\.rawValue) ?? [])"
        )
        #expect(html.contains("native copy source"))
        #expect(
            html.contains("rgb(255, 255, 255)") || html.contains("#ffffff"),
            "HTML clipboard data must use the sender's light background"
        )
        #expect(
            html.contains("rgb(17, 17, 17)") || html.contains("#111111"),
            "HTML clipboard data must use the sender's light text color"
        )

        let rtf = try #require(pasteboard.data(forType: .rtf))
        let attributed = try NSAttributedString(
            data: rtf,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        )
        let foreground = try #require(
            attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        ).usingColorSpace(.sRGB)
        #expect((foreground?.redComponent ?? 1) < 0.2)
        #expect((foreground?.greenComponent ?? 1) < 0.2)
        #expect((foreground?.blueComponent ?? 1) < 0.2)

        let restored: NativeCopyFrameSnapshot = try await waitForSnapshot(
            in: fixture.webView,
            script: nativeCopyFrameSnapshotScript
        ) { $0.darkMode && !$0.forcedLight }
        #expect(restored.color == "rgb(240, 240, 242)")
        #expect(restored.background == "rgb(28, 28, 30)")
    }

    @MainActor @Test(arguments: DarkFallbackCase.allCases)
    func isolatedDarkFrameFailsLightWhenComputedContrastCannotBeProven(
        scenario: DarkFallbackCase
    ) async throws {
        let message = MailMessage(
            id: "dark-fallback-\(scenario.rawValue)",
            threadID: "dark-fallback-\(scenario.rawValue)",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Dark fallback",
            timestamp: 1_780_000_000,
            bodyHTML: MailHTMLSanitizer.sanitize(scenario.html),
            bodyText: "Dark fallback"
        )
        let document = EmailHTMLDocument.makeRendered(
            messages: [message],
            remoteImages: false,
            darkMode: true
        )
        let fixture = try await mountEmail(document, presentationID: message.threadID)
        defer { Self.tearDownAndRetainWebKitLifetime(fixture) }

        let values = try await darkFallbackSnapshot(in: fixture.webView)

        #expect(!values.darkMode)
        #expect(values.forcedLight)
        #expect(values.frameReady)
        #expect(values.appearanceDurationMilliseconds < 30)
        #expect(values.canvasBackground == "rgb(255, 255, 255)")
        switch scenario {
        case .modernComputedColor:
            #expect(values.color.hasPrefix("color(display-p3"))
        case .compositedOpacity:
            #expect(values.opacity == "0.2")
        case .boxlessTextBackground:
            #expect(values.display == "contents")
        case .oversizedDocument:
            #expect(values.color == "rgb(17, 17, 17)")
        }
    }

    @MainActor
    private func applyDarkAuthorScenario(in webView: WKWebView) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            let ready = (try? await webView.evaluateJavaScript(darkAuthorScenarioScript) as? Bool) == true
            if ready { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DarkModeProbeTimeout(operation: "applying the dark author-style scenario")
    }

    @MainActor
    private func darkFallbackSnapshot(in webView: WKWebView) async throws -> DarkFallbackSnapshot {
        try await waitForSnapshot(
            in: webView,
            script: darkFallbackSnapshotScript
        ) { $0.forcedLight }
    }

    @MainActor
    private func waitForSnapshot<Snapshot: Decodable>(
        in webView: WKWebView,
        script: String,
        until ready: (Snapshot) -> Bool
    ) async throws -> Snapshot {
        let decoder = JSONDecoder()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            if let value = try? await webView.evaluateJavaScript(script),
               let json = value as? String,
               let data = json.data(using: .utf8),
               let snapshot = try? decoder.decode(Snapshot.self, from: data),
               ready(snapshot) {
                return snapshot
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DarkModeProbeTimeout(operation: "reading a typed dark-mode snapshot")
    }
}

private struct DarkAuthorStyleSnapshot: Decodable {
    let darkMode: Bool
    let forcedLight: Bool
    let frameReady: Bool
    let appearanceDurationMilliseconds: Double
    let lightAuthorMedia: String
    let darkAuthorCSS: String
    let lightAuthorCSS: String
    let canvasBackground: String
    let elements: [String: ElementAppearanceSnapshot]
}

private struct ClipboardAppearanceSnapshot: Decodable {
    let darkMode: Bool
    let forcedLight: Bool
    let color: String
    let background: String
    let darkAuthorMedia: String
    let lightAuthorMedia: String
}

private struct ElementAppearanceSnapshot: Decodable {
    let color: String
    let background: String
    let backgroundImage: String
    let maxWidth: String
    let textTransform: String
    let backgroundLayers: [String]
}

private struct DarkFallbackSnapshot: Decodable {
    let darkMode: Bool
    let forcedLight: Bool
    let frameReady: Bool
    let appearanceDurationMilliseconds: Double
    let color: String
    let backgroundImage: String
    let canvasBackground: String
    let canvasColor: String
    let display: String
    let opacity: String
}

private struct NativeCopyFrameSnapshot: Decodable {
    let darkMode: Bool
    let forcedLight: Bool
    let frameReady: Bool
    let color: String
    let background: String
}

private struct PasteboardContents {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restored = items.map { values in
            let item = NSPasteboardItem()
            for (type, data) in values {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restored.isEmpty {
            pasteboard.writeObjects(restored)
        }
    }
}

private struct DarkModeProbeTimeout: LocalizedError {
    let operation: String

    var errorDescription: String? {
        "Timed out while \(operation)."
    }
}

private struct CSSRGBA {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init?(css value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (value.hasPrefix("rgb(") || value.hasPrefix("rgba(")),
              let open = value.firstIndex(of: "("),
              value.hasSuffix(")")
        else { return nil }
        let components = value[value.index(after: open)..<value.index(before: value.endIndex)]
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .split(whereSeparator: \.isWhitespace)
        guard components.count == 3 || components.count == 4 else { return nil }

        func component(_ source: Substring, maximum: Double) -> Double? {
            let text = String(source)
            let isPercentage = text.hasSuffix("%")
            let numberText = isPercentage ? String(text.dropLast()) : text
            guard let number = Double(numberText) else { return nil }
            let scaled = isPercentage ? number * maximum / 100 : number
            return min(max(scaled, 0), maximum)
        }

        guard let red = component(components[0], maximum: 255),
              let green = component(components[1], maximum: 255),
              let blue = component(components[2], maximum: 255)
        else { return nil }
        self.red = red
        self.green = green
        self.blue = blue
        alpha = components.count == 4
            ? (component(components[3], maximum: 1) ?? 1)
            : 1
    }

    func composited(over background: CSSRGBA) -> CSSRGBA {
        let resultAlpha = alpha + background.alpha * (1 - alpha)
        guard resultAlpha > 0 else {
            return CSSRGBA(red: 0, green: 0, blue: 0, alpha: 0)
        }
        return CSSRGBA(
            red: (red * alpha + background.red * background.alpha * (1 - alpha)) / resultAlpha,
            green: (green * alpha + background.green * background.alpha * (1 - alpha)) / resultAlpha,
            blue: (blue * alpha + background.blue * background.alpha * (1 - alpha)) / resultAlpha,
            alpha: resultAlpha
        )
    }

    private init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    var relativeLuminance: Double {
        func linear(_ value: Double) -> Double {
            let normalized = value / 255
            return normalized <= 0.03928
                ? normalized / 12.92
                : pow((normalized + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

private func contrastRatio(
    for appearance: ElementAppearanceSnapshot,
    canvasBackground: String
) throws -> Double {
    var background = try #require(CSSRGBA(css: canvasBackground))
    for layerValue in appearance.backgroundLayers.reversed() {
        let layer = try #require(CSSRGBA(css: layerValue))
        background = layer.composited(over: background)
    }
    let foreground = try #require(CSSRGBA(css: appearance.color)).composited(over: background)
    let lighter = max(foreground.relativeLuminance, background.relativeLuminance)
    let darker = min(foreground.relativeLuminance, background.relativeLuminance)
    return (lighter + 0.05) / (darker + 0.05)
}

private let darkAuthorScenarioScript = """
(() => {
  const frame = document.querySelector('iframe');
  const doc = frame?.contentDocument;
  const target = doc?.getElementById('attribute-state');
  if (!frame || !target || !doc.querySelector('[data-swiftmail-filtered-author-style]')) return false;
  frame.style.width = '500px';
  target.setAttribute('open', '');
  return true;
})()
"""

private let darkAuthorStyleSnapshotScript = """
(() => {
  const doc = document.querySelector('iframe')?.contentDocument;
  const canvas = doc?.querySelector('.sm-email-canvas');
  if (!doc || !canvas || !doc.querySelector('[data-swiftmail-filtered-author-style]')) return '';
  const inspect = id => {
    const element = doc.getElementById(id);
    const style = getComputedStyle(element);
    const backgroundLayers = [];
    for (let current = element; current; current = current.parentElement) {
      backgroundLayers.push(getComputedStyle(current).backgroundColor);
    }
    return {
      color: style.color,
      background: style.backgroundColor,
      backgroundImage: style.backgroundImage,
      maxWidth: style.maxWidth,
      textTransform: style.textTransform,
      backgroundLayers
    };
  };
  return JSON.stringify({
    darkMode: doc.documentElement.dataset.swiftmailDarkMode === 'true',
    forcedLight: doc.documentElement.classList.contains('swiftmail-forced-light'),
    frameReady: document.querySelector('iframe')?.dataset.swiftmailAppearanceReady === 'true',
    appearanceDurationMilliseconds: Number(canvas.getAttribute('data-swiftmail-appearance-duration-ms')),
    lightAuthorMedia: doc.querySelector('[data-swiftmail-filtered-light-author-style]')?.media || '',
    darkAuthorCSS: doc.querySelector('[data-swiftmail-filtered-author-style]')?.textContent || '',
    lightAuthorCSS: doc.querySelector('[data-swiftmail-filtered-light-author-style]')?.textContent || '',
    canvasBackground: getComputedStyle(canvas).backgroundColor,
    elements: {
      inline: inspect('inline-light'),
      sheet: inspect('sheet-light'),
      hsl: inspect('sheet-hsl'),
      brand: inspect('brand'),
      sender: inspect('sender-dark'),
      senderResponsive: inspect('sender-responsive'),
      stateful: inspect('stateful'),
      attributeState: inspect('attribute-state'),
      blockedHero: inspect('blocked-hero')
    }
  });
})()
"""

private let clipboardAppearanceSnapshotScript = """
(() => {
  const doc = document.querySelector('iframe')?.contentDocument;
  const target = doc?.getElementById('inline-light');
  if (!doc || !target) return '';
  doc.dispatchEvent(new doc.defaultView.Event('copy', { bubbles: true }));
  const style = getComputedStyle(target);
  return JSON.stringify({
    darkMode: doc.documentElement.hasAttribute('data-swiftmail-dark-mode'),
    forcedLight: doc.documentElement.classList.contains('swiftmail-forced-light'),
    color: style.color,
    background: style.backgroundColor,
    darkAuthorMedia: doc.querySelector('[data-swiftmail-filtered-author-style]')?.media || '',
    lightAuthorMedia: doc.querySelector('[data-swiftmail-filtered-light-author-style]')?.media || ''
  });
})()
"""

private let selectNativeCopyTargetScript = """
(() => {
  const frame = document.querySelector('iframe');
  const doc = frame?.contentDocument;
  const target = doc?.getElementById('copy-target');
  if (!frame || !doc || !target) return '';
  const selection = frame.contentWindow.getSelection();
  const range = doc.createRange();
  range.selectNodeContents(target);
  selection.removeAllRanges();
  selection.addRange(range);
  frame.contentWindow.focus();
  return selection.toString();
})()
"""

private let nativeCopyFrameSnapshotScript = """
(() => {
  const frame = document.querySelector('iframe');
  const doc = frame?.contentDocument;
  const target = doc?.getElementById('copy-target');
  if (!frame || !doc || !target) return '';
  const style = getComputedStyle(target);
  return JSON.stringify({
    darkMode: doc.documentElement.hasAttribute('data-swiftmail-dark-mode'),
    forcedLight: doc.documentElement.classList.contains('swiftmail-forced-light'),
    frameReady: frame.dataset.swiftmailAppearanceReady === 'true',
    color: style.color,
    background: style.backgroundColor
  });
})()
"""

private let darkFallbackSnapshotScript = """
(() => {
  const doc = document.querySelector('iframe')?.contentDocument;
  const target = doc?.getElementById('hero') || doc?.getElementById('target');
  const canvas = doc?.querySelector('.sm-email-canvas');
  if (!target || !canvas || !doc.querySelector('[data-swiftmail-filtered-author-style]')) return '';
  const targetStyle = getComputedStyle(target);
  const canvasStyle = getComputedStyle(canvas);
  return JSON.stringify({
    darkMode: doc.documentElement.hasAttribute('data-swiftmail-dark-mode'),
    forcedLight: doc.documentElement.classList.contains('swiftmail-forced-light'),
    frameReady: document.querySelector('iframe')?.dataset.swiftmailAppearanceReady === 'true',
    appearanceDurationMilliseconds: Number(canvas.getAttribute('data-swiftmail-appearance-duration-ms')),
    color: targetStyle.color,
    backgroundImage: targetStyle.backgroundImage,
    canvasBackground: canvasStyle.backgroundColor,
    canvasColor: canvasStyle.color,
    display: targetStyle.display,
    opacity: targetStyle.opacity
  });
})()
"""
