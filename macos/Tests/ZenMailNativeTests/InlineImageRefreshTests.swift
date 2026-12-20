// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Inline Image Refresh Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import Foundation
import Testing
import WebKit
@testable import ZenMailNative

/// Inline CID images are registered as app-owned resources. Their bytes must
/// stay out of HTML and load only if WebKit requests the corresponding frame.
@Suite(.serialized)
struct InlineImageRefreshTests {
    private static let cidBody = #"<img src="cid:logo@example.test"><p style="color:#111111">Signed</p>"#

    private static func message() -> MailMessage {
        MailMessage(
            id: "m1", threadID: "t1", senderName: "Ada", senderEmail: "ada@example.com",
            subject: "", timestamp: 1_780_000_000, bodyHTML: cidBody, bodyText: "Signed",
            recipients: [MessageRecipient(name: "Me", email: "me@example.com", kind: "to")]
        )
    }

    private static func resource() throws -> EmailInlineImageResource {
        try #require(EmailInlineImageResource(
            accountID: "account-1",
            attachment: MessageAttachment(
                id: "image-1", messageID: "m1", filename: "logo.png",
                mimeType: "image/png", sizeBytes: 4,
                contentID: "logo@example.test", inline: true
            )
        ))
    }

    @Test func inlineImageMetadataMintsSchemePathsWithoutEmbeddingBytes() throws {
        let before = EmailHTMLDocument.makeRendered(messages: [Self.message()])
        let after = EmailHTMLDocument.makeRendered(
            messages: [Self.message()],
            inlineImageResources: ["m1": ["logo@example.test": try Self.resource()]]
        )

        #expect(before.entryPath != after.entryPath)
        #expect(Set(before.frameDocuments.keys) != Set(after.frameDocuments.keys))
        #expect(after.inlineImageResources.count == 1)
        #expect(after.frameDocuments.values.contains { $0.contains("zenmail-render://email/resource/") })
        #expect(!after.frameDocuments.values.contains { $0.contains("base64") })
    }

    @MainActor @Test func inlineImageMetadataReplacesRegisteredResourcePaths() async throws {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let before = EmailHTMLDocument.makeRendered(messages: [Self.message()])
        let after = EmailHTMLDocument.makeRendered(
            messages: [Self.message()],
            inlineImageResources: ["m1": ["logo@example.test": try Self.resource()]]
        )

        warmer.loadEmail(before)
        try await Self.waitUntilSubmitted(before, by: warmer)
        let beforePaths = warmer.debugRegisteredDocumentPaths(for: .reading)

        warmer.loadEmail(after)
        try await Self.waitUntilSubmitted(after, by: warmer)
        let afterPaths = warmer.debugRegisteredDocumentPaths(for: .reading)
        let resourcePaths = warmer.debugRegisteredInlineImagePaths(for: .reading)

        #expect(beforePaths != afterPaths)
        #expect(afterPaths == Set(after.frameDocuments.keys).union([after.entryURL.path]))
        #expect(warmer.debugAvailableDocumentPaths() == afterPaths)
        #expect(resourcePaths == Set(after.inlineImageResources.keys))
    }

    @MainActor @Test func onlyTheExpandedLatestMessageRequestsInlineBytesInitially() async throws {
        let olderAttachment = MessageAttachment(
            id: "older-image", messageID: "older", filename: "old.png",
            mimeType: "image/png", sizeBytes: 4, contentID: "old@legal.test", inline: true
        )
        let latestAttachment = MessageAttachment(
            id: "latest-image", messageID: "latest", filename: "new.png",
            mimeType: "image/png", sizeBytes: 4, contentID: "new@legal.test", inline: true
        )
        let olderResource = try #require(EmailInlineImageResource(
            accountID: "account-1", attachment: olderAttachment
        ))
        let latestResource = try #require(EmailInlineImageResource(
            accountID: "account-1", attachment: latestAttachment
        ))
        let messages = [
            MailMessage(
                id: "older", threadID: "thread", senderName: "Older",
                senderEmail: "older@legal.test", subject: "", timestamp: 1,
                bodyHTML: #"<img src="cid:old@legal.test">"#, bodyText: "Older"
            ),
            MailMessage(
                id: "latest", threadID: "thread", senderName: "Latest",
                senderEmail: "latest@legal.test", subject: "", timestamp: 2,
                bodyHTML: #"<img src="cid:new@legal.test"><img src="cid:new-alias@legal.test">"#,
                bodyText: "Latest"
            ),
        ]
        let document = EmailHTMLDocument.makeRendered(
            messages: messages,
            inlineImageResources: [
                "older": ["old@legal.test": olderResource],
                "latest": [
                    "new@legal.test": latestResource,
                    "new-alias@legal.test": latestResource,
                ],
            ]
        )
        let warmer = WebKitWarmer.makeTestWarmer(
            trackerRulesLoader: { nil },
            inlineImageResourceLoader: { _ in
                Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            }
        )
        let webView = warmer.emailWebView
        let delegate = InlineImageNavigationDelegate(warmer: warmer)
        webView.navigationDelegate = delegate
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFront(nil)
        // WKWebView may finish custom-scheme cleanup on a later run-loop turn.
        // Retain the isolated fixture for the test process lifetime; immediate
        // teardown between Swift Testing cases can deallocate its scheme task
        // while WebKit still owns it.
        InlineImageWebKitFixtureRetention.fixtures.append(
            InlineImageWebKitFixture(
                warmer: warmer,
                window: window,
                delegate: delegate
            )
        )

        warmer.loadEmail(document)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline, warmer.debugInlineImageLoadCount() < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(
            warmer.debugInlineImageLoadCount() == 1,
            "Two CID URLs backed by one attachment must share a single byte load"
        )
        #expect(document.parentHTML.components(separatedBy: " data-src=\"").count - 1 == 1)
        _ = try await webView.evaluateJavaScript(
            "document.querySelector('details.zen-msg:not([open])').open = true"
        )
        let deferredDeadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deferredDeadline, warmer.debugInlineImageLoadCount() < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(
            warmer.debugInlineImageLoadCount() == 2,
            "Opening a collapsed message must build its deferred frame and then request its CID"
        )
        // Let WebKit finish decoding the successfully served resource before
        // hiding the retained test window.
        try await Task.sleep(for: .milliseconds(250))
        window.orderOut(nil)
    }

    @Test func trackerRulesCannotMatchInlineDataURIImages() throws {
        // URL filters are substring matches over the complete resource URL.
        // A legitimate data URI must not disappear merely because its base64
        // payload happens to contain a tracker-like word.
        let dataURIs = [
            "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAAh/gQAopenADs=",
            "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAAh/gdYpixelAAAADs=",
            "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAAh/gdYtrackAAAADs=",
        ]
        let object = try JSONSerialization.jsonObject(
            with: Data(try MailRenderingResources.trackerRuleListJSON().utf8)
        )
        let rules = try #require(object as? [[String: Any]])

        for dataURI in dataURIs {
            for rule in rules {
                let trigger = try #require(rule["trigger"] as? [String: Any])
                let filter = try #require(trigger["url-filter"] as? String)
                let expression = try NSRegularExpression(
                    pattern: filter,
                    options: [.caseInsensitive]
                )
                #expect(
                    expression.firstMatch(
                        in: dataURI,
                        range: NSRange(dataURI.startIndex..<dataURI.endIndex, in: dataURI)
                    ) == nil
                )
            }
        }
    }

    @MainActor
    private static func waitUntilSubmitted(
        _ document: EmailHTMLDocument.RenderedDocument,
        by warmer: WebKitWarmer
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if warmer.debugLoadedEmailHTML(for: .reading) == document.parentHTML {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw SubmissionError.timedOut
    }
}

private enum SubmissionError: Error {
    case timedOut
}

@MainActor
private final class InlineImageNavigationDelegate: NSObject, WKNavigationDelegate {
    let warmer: WebKitWarmer

    init(warmer: WebKitWarmer) {
        self.warmer = warmer
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        warmer.navigationDidCommit(navigation, in: webView, surface: .reading)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        warmer.navigationDidFinish(navigation, in: webView, surface: .reading)
    }
}

@MainActor
private final class InlineImageWebKitFixture {
    let warmer: WebKitWarmer
    let window: NSWindow
    let delegate: InlineImageNavigationDelegate

    init(
        warmer: WebKitWarmer,
        window: NSWindow,
        delegate: InlineImageNavigationDelegate
    ) {
        self.warmer = warmer
        self.window = window
        self.delegate = delegate
    }
}

@MainActor
private enum InlineImageWebKitFixtureRetention {
    static var fixtures: [InlineImageWebKitFixture] = []
}
