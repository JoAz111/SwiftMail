// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Rendering Formatter Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import SwiftUI
import Testing
import WebKit
@testable import ZenMailNative

@Test func frameFormatterBuildsIsolatedDocumentWithKnownCanvasNames() {
    let doc = MailFrameFormatter.document(bodyHTML: "<p>Hello</p>")

    #expect(doc.contains("<!doctype html>"))
    #expect(doc.contains("class=\"zen-email-canvas\""))
    #expect(doc.contains("--zen-email-bg"))
    #expect(doc.contains("color-scheme: light dark"))
    #expect(doc.contains("<p>Hello</p>"))
    #expect(doc.contains("Content-Security-Policy"))
    #expect(!doc.lowercased().contains("<script"))
    #expect(!doc.contains("table { max-width: 100% !important; }"))
    #expect(doc.contains(".zen-email-canvas {"))
    #expect(doc.contains("overflow-x: auto"))
}

@Test func frameFormatterCollapsesQuotedMessageHistoryByDefault() {
    let doc = MailFrameFormatter.document(
        bodyHTML: #"<p>Current reply</p><div class="gmail_quote"><p>Older reply</p></div>"#
    )

    // A thread card should show the current reply immediately without also
    // expanding the history already represented by the cards above it.
    #expect(doc.contains(#"<details class="zen-quoted-history">"#))
    #expect(!doc.contains(#"<details class="zen-quoted-history" open>"#))
    #expect(doc.contains("Show quoted history"))
    #expect(doc.contains("Current reply"))
    #expect(doc.contains("Older reply"))
}

@Test func quotedHistoryDisclosureMatchesTheCompactFilledControlInsideStyledMail() {
    let doc = MailFrameFormatter.document(
        bodyHTML: """
        <style>summary { width: 20px; height: 10px; background: #eee; border: 0; }</style>
        <p>Current reply</p>
        <div class="gmail_quote"><p>Older reply</p></div>
        """
    )

    // This app-owned control remains visually stable inside authored HTML.
    #expect(doc.contains("width: 44px !important;"))
    #expect(doc.contains("height: 23px !important;"))
    #expect(doc.contains("border: 0 !important;"))
    #expect(doc.contains("background: rgba(127,127,127,0.10) !important;"))
    #expect(doc.contains("gap: 5px !important;"))
    #expect(doc.components(separatedBy: #"class="zen-quoted-history-dot""#).count - 1 == 3)
    #expect(doc.contains("justify-content: center !important;"))
}

@Test func replyQuoteFormatterPreservesQuotedHistoryWhenExplicitlyRequested() {
    let doc = MailFrameFormatter.document(
        bodyHTML: """
        <div class="gmail_quote">
          <blockquote><strong>Original</strong> <a href="https://example.test">link</a></blockquote>
        </div>
        """,
        remoteImages: false,
        darkMode: true,
        quotedHistory: .preserve
    )

    #expect(doc.contains(#"class="gmail_quote""#))
    #expect(doc.contains("<blockquote>"))
    #expect(doc.contains("<strong>Original</strong>"))
    #expect(doc.contains(#"href="https://example.test""#))
    #expect(!doc.contains(#"<details class="zen-quoted-history""#))
    #expect(doc.contains(#"data-zenmail-dark-mode="true""#))
    #expect(doc.contains(#"data-zenmail-remote-images="false""#))
}

@Test func replyQuotePreserveOverridesThreadHistoryOptimization() {
    let doc = MailFrameFormatter.document(
        bodyHTML: """
        <p>Current reply</p>
        <div class="gmail_quote"><blockquote><strong>Original reply</strong></blockquote></div>
        """,
        optimizeThreadQuotedHistory: true,
        quotedHistory: .preserve
    )

    #expect(doc.contains(#"class="gmail_quote""#))
    #expect(doc.contains("<strong>Original reply</strong>"))
    #expect(!doc.contains(#"<details class="zen-quoted-history""#))
}

@Test func frameFormatterCollapsesCommonNonGmailQuoteMarkers() {
    let outlook = MailFrameFormatter.document(
        bodyHTML: #"<p>Current reply</p><div id="divRplyFwdMsg"><p>From: Ada</p></div>"#
    )
    let yahoo = MailFrameFormatter.document(
        bodyHTML: #"<p>Current reply</p><div class="yahoo_quoted"><p>Older reply</p></div>"#
    )

    // Provider-specific history should follow the same collapsed-by-default
    // contract instead of making behavior depend on who sent the message.
    #expect(outlook.contains(#"<details class="zen-quoted-history">"#))
    #expect(yahoo.contains(#"<details class="zen-quoted-history">"#))
}

@Test func messageDatesUseCalmContextLabelsInsteadOfAChangingRelativeSuffix() {
    let now = Date(timeIntervalSince1970: 1_783_004_400)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!

    #expect(EmailHTMLDocument.messageDate(
        now.addingTimeInterval(-60),
        now: now,
        calendar: calendar
    ).hasPrefix("Today at "))
    #expect(EmailHTMLDocument.messageDate(
        now.addingTimeInterval(-7_200),
        now: now,
        calendar: calendar
    ).hasPrefix("Today at "))
    #expect(!EmailHTMLDocument.messageDate(
        now.addingTimeInterval(-60),
        now: now,
        calendar: calendar
    ).contains("ago"))
}

@Test func styledThreadFramesDoNotDoubleTheAuthorsTopInset() {
    let html = #"<div style="padding:30px;color:#222">Receipt</div>"#
    let standalone = MailFrameFormatter.document(bodyHTML: html)
    let threadCard = MailFrameFormatter.document(bodyHTML: html, isThreadCard: true)

    #expect(standalone.contains("padding: 18px 22px 26px;"))
    #expect(threadCard.contains("padding: 0 22px 26px;"))
}

@Test func frameFormatterUsesAdaptiveCanvasForColorNeutralBody() {
    let doc = MailFrameFormatter.document(bodyHTML: "<p>Hello</p>")

    #expect(doc.contains("--zen-text-color: var(--NSColor_textColor, CanvasText)"))
    #expect(doc.contains("--zen-link-color: var(--NSColor_linkColor, LinkText)"))
    #expect(doc.contains("--zen-secondary-label-color: var(--NSColor_secondaryLabelColor, GrayText)"))
    #expect(doc.contains("--zen-separator-color: var(--NSColor_separatorColor, rgba(127,127,127,0.28))"))
    #expect(doc.contains("a { color: var(--zen-link-color); }"))
    #expect(!doc.contains("var(--zen-email-link)"))
}

@Test func frameFormatterKeepsAppOwnedMutedTextReadableOnWhite() {
    let doc = MailFrameFormatter.document(bodyHTML: "<blockquote>Quoted text</blockquote>")

    #expect(doc.contains(#":root:not([data-zenmail-dark-mode="true"]) {"#))
    #expect(doc.contains("--zen-secondary-label-color: #626267;"))
}

@Test func frameFormatterKeepsAuthorStyledBodyOnWhiteCardWithoutInlineScript() {
    let doc = MailFrameFormatter.document(bodyHTML: "<div style=\"background:#fff;color:#000\">Receipt</div>")

    #expect(!doc.lowercased().contains("<script"))
    #expect(doc.contains("class=\"zen-mail-forced-light\""))
    #expect(doc.contains(":root.zen-mail-forced-light"))
    #expect(doc.contains("color-scheme: light"))
    #expect(doc.contains("background: #ffffff"))
    #expect(doc.contains("color: var(--zen-email-force-light-fg)"))
    #expect(doc.contains("--zen-link-color: #0b66c3"))
    #expect(doc.contains("a { color: var(--zen-link-color); }"))
}

@Test func frameFormatterKeepsStyledDarkMailReadableUntilRuntimePolicyCommits() {
    let doc = MailFrameFormatter.document(
        bodyHTML: "<div style=\"background-color:#fff;color:#111\">Receipt</div>",
        darkMode: true
    )

    #expect(doc.contains(#"class="zen-mail-forced-light""#))
    #expect(doc.contains(#"data-zenmail-requested-dark-mode="true""#))
    #expect(doc.contains(#"data-zenmail-appearance="pending""#))
    #expect(doc.contains(#"<html class="zen-mail-forced-light" data-zenmail-requested-dark-mode="true" data-zenmail-appearance="pending" data-zenmail-remote-images="true">"#))
    #expect(doc.contains(##"style="background-color:#fff;color:#111""##))
    #expect(doc.contains(#":root[data-zenmail-appearance="pending"] .zen-email-canvas"#))
    #expect(doc.contains("visibility: hidden"))
}

@Test func frameFormatterLeavesOriginalAuthorColorsForRuntimePolicyAndClipboard() {
    let doc = MailFrameFormatter.document(
        bodyHTML: #"<div style="background-color:#ffffff;color:#111111">Receipt</div>"#,
        darkMode: true
    )

    #expect(doc.contains(##" style="background-color:#ffffff;color:#111111""##))
    #expect(!doc.contains("data-zenmail-light-style"))
    #expect(!doc.lowercased().contains("<script"))
}

@Test func frameFormatterLeavesAuthorColorsAloneInLightMode() {
    let doc = MailFrameFormatter.document(
        bodyHTML: #"<div style="background-color:#ffffff;color:#111111">Receipt</div>"#,
        darkMode: false
    )

    #expect(doc.contains(##" style="background-color:#ffffff;color:#111111""##))
    #expect(!doc.contains("data-zenmail-light-style"))
}

@Test func frameFormatterDoesNotDarkFilterSenderTemplateImages() {
    let doc = MailFrameFormatter.document(bodyHTML: "<img class=\"template\" src=\"cid:icon\">")

    #expect(doc.contains("<img class=\"template\" src=\"cid:icon\">"))
    #expect(!doc.contains("img.template { filter:"))
    #expect(!doc.contains("filter: brightness(0) invert(1)"))
}

@Test func frameFormatterCanBlockRemoteImagesWithoutDiscardingUrls() {
    let doc = MailFrameFormatter.document(bodyHTML: "<img src=\"https://cdn.example.test/a.png\">", remoteImages: false)

    #expect(doc.contains("https://cdn.example.test/a.png"))
    #expect(doc.contains("img-src data: cid: zenmail-render:;"))
}

@MainActor @Test func injectedHeightObserverPushesLayoutWithoutNativePolling() {
    let script = WebKitWarmer.heightInvalidationScript

    #expect(script.contains("window.frameElement"))
    #expect(script.contains("frame.style.height = frameHeight"))
    #expect(script.contains("child.offsetTop + child.offsetHeight"))
    #expect(!script.contains("documentElement.scrollHeight"))
    #expect(script.contains("requestAnimationFrame(publishMeasurement)"))
    #expect(script.contains("location: window.location.href"))
    #expect(script.contains("height: hostHeight"))
    #expect(script.contains("catch (_)"))
}

@MainActor @Test func presentationIdentityInvalidatesHeightForAnEqualDocument() {
    let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Same fallback</p>")
    let first = EmailBodyWebView(
        document: document,
        contentHeight: .constant(120),
        presentationID: "thread-a"
    )
    let coordinator = EmailBodyWebView.Coordinator(first)
    let samePresentation = EmailBodyWebView(
        document: document,
        contentHeight: .constant(120),
        presentationID: "thread-a"
    )
    let replacementPresentation = EmailBodyWebView(
        document: document,
        contentHeight: .constant(120),
        presentationID: "thread-b"
    )

    #expect(!coordinator.activate(samePresentation))
    #expect(coordinator.activate(replacementPresentation))
}

@Test func emailLinkNavigationAllowsOnlyExternalSchemesAndSafeFragments() throws {
    let source = try #require(URL(string: "zenmail-render://email/message/document/0"))
    let fragment = try #require(URL(string: "zenmail-render://email/message/document/0#details"))
    let otherDocument = try #require(URL(string: "zenmail-render://email/message/other/0#details"))

    #expect(EmailBodyWebView.Coordinator.linkNavigationDisposition(
        destination: fragment,
        source: source
    ) == .allow)
    #expect(EmailBodyWebView.Coordinator.linkNavigationDisposition(
        destination: otherDocument,
        source: source
    ) == .cancel)
    for value in ["ftp://example.test/file", "data:text/html,hello", "cid:part@example.test"] {
        #expect(EmailBodyWebView.Coordinator.linkNavigationDisposition(
            destination: URL(string: value),
            source: source
        ) == .cancel)
    }
    for value in ["https://example.test", "http://example.test", "mailto:hello@example.test"] {
        #expect(EmailBodyWebView.Coordinator.linkNavigationDisposition(
            destination: URL(string: value),
            source: source
        ) == .openExternally)
    }
}

@Suite(.serialized)
struct MailRenderingRuleListTests {
    // WebKit can finish tearing down child frames after a test returns. Retain
    // the smallest owners that keep the scheme handler and closed host window
    // alive; dropping either between cases crashes WebKit during autorelease.
    @MainActor private static var retainedWebKitWarmers: [WebKitWarmer] = []
    @MainActor private static var retainedWebKitWindows: [NSWindow] = []

    @MainActor @Test func dismantledWebViewCannotClearReplacementHeightCallback() {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let oldOwner = warmer.setHeightInvalidationHandler(for: .reading) { _, _ in }
        let replacementOwner = warmer.setHeightInvalidationHandler(for: .reading) { _, _ in }

        #expect(!warmer.clearHeightInvalidationHandler(for: .reading, owner: oldOwner))
        #expect(warmer.clearHeightInvalidationHandler(for: .reading, owner: replacementOwner))
    }

    @MainActor @Test func replyQuoteSurfaceIsDedicatedLazyAndReceivesTrackerRules() async throws {
        let json = try MailRenderingResources.trackerRuleListJSON()
        let rules = try await MailRenderingResources.compileTrackerRules(
            identifier: "WebKitWarmerReplyQuoteTrackerRulesTests",
            json: json
        )
        let warmer = WebKitWarmer.makeTestWarmer { rules }

        warmer.prewarm()
        for _ in 0..<100 {
            if warmer.debugTrackerRulesInstalled(for: .replyQuote) { break }
            await Task.yield()
        }

        let reading = warmer.webView(for: .reading)
        let replyQuote = warmer.webView(for: .replyQuote)
        #expect(reading !== replyQuote)
        #expect(warmer.debugLoadedEmailHTML(for: .zen) == nil)
        let zen = warmer.webView(for: .zen)
        #expect(replyQuote !== zen)
        // The reply-quote view is built on first use, not blank-loaded by prewarm.
        #expect(warmer.debugLoadedEmailHTML(for: .replyQuote) == nil)
        #expect(warmer.debugTrackerRulesInstalled(for: .replyQuote))
    }

    @MainActor @Test func replyQuoteSurfaceOwnsDocumentsAndHeightCallbacksIndependently() async throws {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let reading = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Reading</p>")
        let replyQuote = EmailHTMLDocument.makeRenderedQuote(
            bodyHTML: #"<div class="gmail_quote"><blockquote>Quoted</blockquote></div>"#,
            inlineImageResources: [:],
            darkMode: false
        )

        warmer.loadEmail(reading, surface: .reading)
        warmer.loadEmail(replyQuote, surface: .replyQuote)
        for _ in 0..<100 {
            if warmer.debugRegisteredDocumentPaths(for: .reading) == [reading.entryURL.path],
               warmer.debugRegisteredDocumentPaths(for: .replyQuote) == [replyQuote.entryURL.path] {
                break
            }
            await Task.yield()
        }

        let readingOwner = warmer.setHeightInvalidationHandler(for: .reading) { _, _ in }
        let quoteOwner = warmer.setHeightInvalidationHandler(for: .replyQuote) { _, _ in }

        #expect(warmer.debugRegisteredDocumentPaths(for: .reading) == [reading.entryURL.path])
        #expect(warmer.debugRegisteredDocumentPaths(for: .replyQuote) == [replyQuote.entryURL.path])
        #expect(!warmer.clearHeightInvalidationHandler(for: .reading, owner: quoteOwner))
        #expect(!warmer.clearHeightInvalidationHandler(for: .replyQuote, owner: readingOwner))
        #expect(warmer.clearHeightInvalidationHandler(for: .reading, owner: readingOwner))
        #expect(warmer.clearHeightInvalidationHandler(for: .replyQuote, owner: quoteOwner))
    }

    @MainActor @Test func replyQuoteDedupeRemeasurePolicyProtectsReadingAndZen() {
        #expect(WebKitWarmer.Surface.replyQuote.remeasuresCommittedDocumentOnDedupe)
        #expect(!WebKitWarmer.Surface.reading.remeasuresCommittedDocumentOnDedupe)
        #expect(!WebKitWarmer.Surface.zen.remeasuresCommittedDocumentOnDedupe)
    }

    @MainActor @Test func replyQuoteSurfaceRemountRepublishesItsCommittedHeight() async throws {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let document = EmailHTMLDocument.makeRenderedQuote(
            bodyHTML: "<blockquote>\(String(repeating: "<p>Quoted line</p>", count: 80))</blockquote>",
            inlineImageResources: [:],
            darkMode: false
        )
        let webView = warmer.webView(for: .replyQuote)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFront(nil)
        defer {
            webView.stopLoading()
            window.contentView = nil
            webView.removeFromSuperview()
            window.close()
            Self.retainWebKitLifetime(warmer: warmer, window: window)
        }

        var initialHeight: CGFloat = 0
        let initialOwner = warmer.setHeightInvalidationHandler(for: .replyQuote) { _, height in
            initialHeight = height
        }
        warmer.loadEmail(document, surface: .replyQuote)
        let initiallyMeasured = try await waitUntil(timeout: .seconds(3)) {
            warmer.debugCommittedEmailHTML(for: .replyQuote) == document.parentHTML
                && initialHeight > 120
        }
        try #require(initiallyMeasured)
        #expect(warmer.clearHeightInvalidationHandler(for: .replyQuote, owner: initialOwner))
        try await Task.sleep(for: .milliseconds(300))

        var remountedHeight: CGFloat = 0
        _ = warmer.setHeightInvalidationHandler(for: .replyQuote) { _, height in
            remountedHeight = height
        }
        warmer.loadEmail(document, surface: .replyQuote)
        let remountMeasured = try await waitUntil(timeout: .seconds(1)) {
            remountedHeight == initialHeight
        }

        #expect(remountMeasured)
    }

    @Test func replyQuoteRenderCancellationPropagatesAndSuppressesTheStaleResult() async {
        let document = EmailHTMLDocument.makeRenderedQuote(
            bodyHTML: "<blockquote>Cancelled quote</blockquote>",
            inlineImageResources: [:],
            darkMode: false
        )
        let gate = ReplyQuoteCancellationGate()
        let render = Task {
            await ReplyQuoteRenderWorker.render {
                await gate.render(document)
            }
        }

        await gate.waitUntilStarted()
        render.cancel()
        await gate.release()
        let result = await render.value
        let observedCancellation = await gate.observedCancellation

        #expect(result == nil)
        #expect(observedCancellation)
    }

    /// Cancelling a reply-quote render while its work is in flight (the user
    /// moved to another thread) must always suppress the stale quote. The
    /// detached worker only learned of cancellation once its handler was
    /// installed, so a cancel landing in that gap delivered a stale quote —
    /// rare in one run, near-certain across many.
    @Test func replyQuoteRenderCancellationNeverLeaksAStaleQuoteUnderRepetition() async {
        let document = EmailHTMLDocument.makeRenderedQuote(
            bodyHTML: "<blockquote>Stale quote</blockquote>",
            inlineImageResources: [:],
            darkMode: false
        )
        var leaked = 0
        for _ in 0..<500 {
            let gate = ReplyQuoteCancellationGate()
            let render = Task {
                await ReplyQuoteRenderWorker.render {
                    await gate.render(document)
                }
            }
            await gate.waitUntilStarted()
            render.cancel()
            await gate.release()
            if await render.value != nil { leaked += 1 }
        }

        #expect(leaked == 0)
    }

    @MainActor @Test func heightObserverLetsChildFramesResizeThemselves() {
        let script = WebKitWarmer.heightInvalidationScript

        #expect(script.contains("var isMainFrame = window.top === window"))
        #expect(script.contains("if (isMainFrame) window.addEventListener(\"resize\", scheduleMeasurement)"))
        #expect(script.contains("if (isMainFrame && document.documentElement)"))
        #expect(script.contains("if (!isMainFrame)"))
    }

    @MainActor @Test func presentationProbeDoesNotWaitForChildFramesToFinish() {
        let script = WebKitWarmer.presentationProbeScript

        #expect(script.contains("window.location.href"))
        #expect(script.contains("document.readyState !== 'loading'"))
        #expect(script.contains("body.scrollHeight"))
        #expect(!script.contains("iframe"))
    }

    @MainActor @Test func reusableWebViewsThrottleInsteadOfSuspendingWhenDetached() {
        let webView = WebKitWarmer.makeTestWebView()

        #expect(webView.configuration.preferences.inactiveSchedulingPolicy == .throttle)
    }

    @MainActor @Test func persistentHostPatchRequiresTwoTrustedThreadDocumentsAtTheCommittedURL() {
        let makeMessage: (String, String) -> MailMessage = { id, threadID in
            MailMessage(
                id: id,
                threadID: threadID,
                senderName: "Sender",
                senderEmail: "sender@example.com",
                subject: "Subject",
                timestamp: 1,
                bodyHTML: "<p>\(id)</p>",
                bodyText: id
            )
        }
        let first = EmailHTMLDocument.makeRendered(messages: [makeMessage("first", "thread-a")])
        let refreshed = EmailHTMLDocument.makeRendered(messages: [makeMessage("refreshed", "thread-a")])
        let second = EmailHTMLDocument.makeRendered(messages: [makeMessage("second", "thread-b")])
        let fallback = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Fallback</p>")

        #expect(WebKitWarmer.canPatchHost(
            current: first,
            next: second,
            currentURL: first.entryURL
        ))
        #expect(WebKitWarmer.canPreserveCommittedPresentation(
            current: first,
            next: refreshed,
            currentURL: first.entryURL
        ))
        #expect(!WebKitWarmer.canPreserveCommittedPresentation(
            current: first,
            next: second,
            currentURL: first.entryURL
        ))
        #expect(!WebKitWarmer.canPatchHost(
            current: first,
            next: second,
            currentURL: nil
        ))
        #expect(!WebKitWarmer.canPatchHost(
            current: fallback,
            next: second,
            currentURL: fallback.entryURL
        ))
        #expect(WebKitWarmer.hostPatchScript.contains("document.body.innerHTML = bodyHTML"))
        #expect(WebKitWarmer.hostPatchScript.contains("history.replaceState"))
    }

    @MainActor @Test func prewarmCannotReplaceARealDocumentWaitingForTrackerRules() async throws {
        var continuation: CheckedContinuation<WKContentRuleList?, Never>?
        let warmer = WebKitWarmer.makeTestWarmer {
            await withCheckedContinuation { continuation = $0 }
        }
        let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Requested first</p>")

        warmer.loadEmail(document)
        warmer.prewarm()

        #expect(warmer.debugRequestedEmailHTML(for: .reading) == document.parentHTML)
        #expect(warmer.debugPendingEmailHTML(for: .reading) == document.parentHTML)
        #expect(warmer.debugLoadedEmailHTML(for: .reading) == nil)
        #expect(warmer.debugCommittedEmailHTML(for: .reading) == nil)

        for _ in 0..<20 {
            if continuation != nil { break }
            await Task.yield()
        }
        let resolver = try #require(continuation)
        resolver.resume(returning: nil)
    }

    @MainActor @Test func replacementRequestMasksPreviouslyVisiblePixelsImmediately() {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let first = EmailHTMLDocument.makeRendered(bodyHTML: "<p>First</p>")
        let replacement = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Replacement</p>")

        warmer.emailWebView.revealContent()
        warmer.loadEmail(first)
        #expect(!warmer.emailWebView.isHidden)
        #expect(warmer.emailWebView.isContentMasked)

        // Model a committed first document. The replacement request must mask
        // it synchronously, before WebKit emits any navigation callback.
        warmer.emailWebView.revealContent()
        warmer.loadEmail(replacement)

        #expect(!warmer.emailWebView.isHidden)
        #expect(warmer.emailWebView.isContentMasked)
        #expect(warmer.debugRequestedEmailHTML(for: .reading) == replacement.parentHTML)
        #expect(warmer.debugCommittedEmailHTML(for: .reading) == nil)
    }

    @MainActor @Test func terminalFailureShowsPlaceholderAndProcessRecoveryRetries() async throws {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Recover me</p>")

        warmer.loadEmail(document)
        for _ in 0..<40 {
            if warmer.debugActiveNavigation(for: .reading) != nil { break }
            await Task.yield()
        }
        let first = try #require(warmer.debugActiveNavigation(for: .reading))

        #expect(
            warmer.navigationDidFail(first, in: warmer.emailWebView, surface: .reading)
                == .retrying
        )

        let retry = try #require(warmer.debugActiveNavigation(for: .reading))
        #expect(retry !== first)
        #expect(warmer.debugRecoveryAttemptCount(for: .reading) == 1)
        #expect(warmer.debugRequestedEmailHTML(for: .reading) == document.parentHTML)
        #expect(warmer.debugCommittedEmailHTML(for: .reading) == nil)

        #expect(
            warmer.navigationDidFail(retry, in: warmer.emailWebView, surface: .reading)
                == .terminalPlaceholder
        )
        #expect(warmer.debugActiveNavigation(for: .reading) == nil)
        #expect(warmer.debugRequestedEmailHTML(for: .reading) == document.parentHTML)
        #expect(warmer.debugLoadedEmailHTML(for: .reading) == nil)
        #expect(warmer.debugRecoveryAttemptCount(for: .reading) == 0)
        #expect(warmer.emailWebView.isContentMasked)

        let placeholder = try #require(warmer.debugTerminalFailureNavigation(for: .reading))
        warmer.navigationDidCommit(placeholder, in: warmer.emailWebView, surface: .reading)
        #expect(!warmer.emailWebView.isContentMasked)
        #expect(WebKitWarmer.terminalFailureHTML.contains("couldn’t be displayed"))

        // Once the app-owned placeholder settles, remounting the same email
        // is an explicit retry rather than a redundant render request.
        warmer.navigationDidFinish(placeholder, in: warmer.emailWebView, surface: .reading)
        warmer.loadEmail(document)
        let reopened = try #require(warmer.debugActiveNavigation(for: .reading))
        #expect(reopened !== retry)
        #expect(warmer.emailWebView.isContentMasked)

        // If WebKit itself terminates while the explicit reopen is in flight,
        // retry the still-requested document instead of preserving a dead surface.
        warmer.webContentProcessDidTerminate(in: warmer.emailWebView, surface: .reading)
        #expect(warmer.debugActiveNavigation(for: .reading) != nil)
        #expect(warmer.debugRecoveryAttemptCount(for: .reading) == 1)
        #expect(warmer.emailWebView.isContentMasked)
    }

    @MainActor @Test func sameDocumentReopenRepairsAStaleHiddenSurface() async throws {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Reopen me</p>")

        warmer.loadEmail(document)
        for _ in 0..<40 {
            if warmer.debugActiveNavigation(for: .reading) != nil { break }
            await Task.yield()
        }
        _ = try #require(warmer.debugActiveNavigation(for: .reading))
        let initialSubmissionCount = warmer.debugLoadSubmissionCount(for: .reading)
        warmer.emailWebView.stopLoading()
        for _ in 0..<40 where warmer.emailWebView.isLoading {
            await Task.yield()
        }

        warmer.loadEmail(document)

        #expect(warmer.debugLoadSubmissionCount(for: .reading) > initialSubmissionCount)
        let replacement = warmer.debugActiveNavigation(for: .reading)
        if let replacement {
            #expect(warmer.emailWebView.isContentMasked)
            warmer.navigationDidCommit(
                replacement,
                in: warmer.emailWebView,
                surface: .reading
            )
            #expect(warmer.debugCommittedEmailHTML(for: .reading) == document.parentHTML)
            #expect(!warmer.emailWebView.isContentMasked)
        } else {
            #expect(warmer.debugCommittedEmailHTML(for: .reading) == document.parentHTML)
            #expect(!warmer.emailWebView.isContentMasked)
        }
    }

    @MainActor @Test func hostPatchFromLargeThreadPresentsReplacementCards() async throws {
        func messages(count: Int, threadID: String) -> [MailMessage] {
            (0..<count).map { index in
                MailMessage(
                    id: "\(threadID)-\(index)",
                    threadID: threadID,
                    senderName: "Sender \(index)",
                    senderEmail: "sender\(index)@example.com",
                    subject: "Subject",
                    timestamp: 1_780_000_000 + Int64(index),
                    bodyHTML: "<p>Current reply \(index)</p><div class=\"gmail_quote\"><p>Older reply</p></div>",
                    bodyText: "Current reply \(index)",
                    recipients: [MessageRecipient(name: "Me", email: "me@example.com", kind: "to")]
                )
            }
        }

        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let first = EmailHTMLDocument.makeRendered(messages: messages(count: 25, threadID: "large"))
        let replacement = EmailHTMLDocument.makeRendered(messages: messages(count: 7, threadID: "replacement"))
        var height: CGFloat = 120
        let firstView = EmailBodyWebView(
            document: first,
            contentHeight: Binding(get: { height }, set: { height = $0 }),
            presentationID: "large"
        )
        let coordinator = EmailBodyWebView.Coordinator(firstView)
        let webView = warmer.emailWebView
        webView.navigationDelegate = coordinator
        coordinator.installHeightInvalidationHandler(for: webView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = webView
        window.orderFront(nil)
        defer {
            coordinator.removeHeightInvalidationHandler()
            webView.stopLoading()
            webView.navigationDelegate = nil
            window.contentView = nil
            webView.removeFromSuperview()
            window.close()
            Self.retainWebKitLifetime(warmer: warmer, window: window)
        }

        warmer.loadEmail(first)
        let firstPresented = try await waitUntil(timeout: .seconds(3)) {
            warmer.debugCommittedEmailHTML(for: .reading) == first.parentHTML
                && !webView.isContentMasked
        }
        try #require(
            firstPresented,
            "initial large thread did not commit; submitted=\(warmer.debugLoadedEmailHTML(for: .reading) == first.parentHTML), active=\(warmer.debugActiveNavigation(for: .reading) != nil), masked=\(webView.isContentMasked), url=\(String(describing: webView.url)), loading=\(webView.isLoading), window=\(webView.window != nil)"
        )

        _ = coordinator.activate(EmailBodyWebView(
            document: replacement,
            contentHeight: Binding(get: { height }, set: { height = $0 }),
            presentationID: "replacement"
        ))
        warmer.loadEmail(replacement)
        let replacementPresented = try await waitUntil(timeout: .seconds(3)) {
            warmer.debugCommittedEmailHTML(for: .reading) == replacement.parentHTML
                && !webView.isContentMasked
        }
        try #require(
            replacementPresented,
            "replacement did not commit; masked=\(webView.isContentMasked), url=\(String(describing: webView.url)), loading=\(webView.isLoading)"
        )

        let cardCount = try #require(await webView.evaluateJavaScript(
            "document.querySelectorAll('.zen-msg').length"
        ) as? Int)
        let latestMessageID = try #require(await webView.evaluateJavaScript(
            "document.querySelector('.zen-msg-latest')?.dataset.messageId || ''"
        ) as? String)

        // Replacing a large, already-committed thread must never reveal a
        // blank reusable surface: the replacement's app-owned message chrome
        // has to be in the live WebKit DOM before the mask is removed.
        #expect(cardCount == 7)
        #expect(latestMessageID == "replacement-6")
        #expect(webView.url == replacement.entryURL)

        var replacementBody = ""
        let bodyDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < bodyDeadline {
            replacementBody = await (try? webView.evaluateJavaScript(
                "document.querySelector('.zen-msg-latest iframe')?.contentDocument?.body?.innerText || ''"
            ) as? String) ?? ""
            if replacementBody.contains("Current reply 6") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(
            replacementBody.contains("Current reply 6"),
            "the replacement thread chrome rendered, but its open message body never loaded"
        )

    }

    @MainActor
    private func waitUntil(
        timeout: Duration,
        condition: @escaping @MainActor () -> Bool
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @MainActor
    func mountEmail(
        _ document: EmailHTMLDocument.RenderedDocument,
        presentationID: String
    ) async throws -> WebKitPresentationFixture {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        var height: CGFloat = 120
        let view = EmailBodyWebView(
            document: document,
            contentHeight: Binding(get: { height }, set: { height = $0 }),
            presentationID: presentationID
        )
        let coordinator = EmailBodyWebView.Coordinator(view)
        let webView = warmer.emailWebView
        webView.navigationDelegate = coordinator
        coordinator.installHeightInvalidationHandler(for: webView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFront(nil)

        let fixture = WebKitPresentationFixture(
            warmer: warmer,
            window: window,
            coordinator: coordinator
        )
        var mounted = false
        defer {
            if !mounted { fixture.tearDown() }
        }

        warmer.loadEmail(document)
        let ready = try await waitUntil(timeout: .seconds(3)) {
            warmer.debugCommittedEmailHTML(for: .reading) == document.parentHTML
                && !webView.isContentMasked
        }
        try #require(ready)
        mounted = true
        return fixture
    }

    @MainActor
    static func tearDownAndRetainWebKitLifetime(_ fixture: WebKitPresentationFixture) {
        fixture.tearDown()
        retainWebKitLifetime(warmer: fixture.warmer, window: fixture.window)
    }

    @MainActor
    private static func retainWebKitLifetime(warmer: WebKitWarmer, window: NSWindow) {
        retainedWebKitWarmers.append(warmer)
        retainedWebKitWindows.append(window)
    }

    @MainActor @Test func trackerRulesAreNarrowImageOnlyHTTPFilters() throws {
        let rules = try Self.rules()
        let tokens = ["pixel", "track", "tracking", "beacon", "analytics"]
        let expectedFilters = tokens.flatMap { token in
            [
                "^https?://.*[/._?=&-]\(token)[/._?=&-]",
                "^https?://.*[/._?=&-]\(token)$",
            ]
        } + [
            "^https?://([a-z0-9-]+[.])*sendgrid[.]net[:/]",
            "^https?://t[.]sidekickopen[0-9]+[.]com[:/]",
        ]

        let filters = try rules.map { rule -> String in
            let action = try #require(rule["action"] as? [String: Any])
            let trigger = try #require(rule["trigger"] as? [String: Any])

            #expect(action["type"] as? String == "block")
            #expect(trigger["resource-type"] as? [String] == ["image"])
            #expect(trigger["if-domain"] == nil)
            #expect(trigger["unless-domain"] == nil)
            let isCaseSensitive = trigger["url-filter-is-case-sensitive"] as? Bool
            #expect(isCaseSensitive == nil || isCaseSensitive == false)

            let filter = try #require(trigger["url-filter"] as? String)
            #expect(filter.hasPrefix("^https?://"))
            #expect(!filter.contains("|"))
            #expect(!filter.contains("{"))
            #expect(!filter.contains("}"))
            #expect(!filter.contains("(?"))
            #expect(!filter.contains("\\"))
            #expect(!filter.dropFirst().contains("^"))
            if let dollar = filter.firstIndex(of: "$") {
                #expect(dollar == filter.index(before: filter.endIndex))
            }
            return filter
        }

        #expect(filters.sorted() == expectedFilters.sorted())
    }

    @MainActor @Test func trackerRulesMatchOnlyBoundedTokensAndEvidencedHosts() throws {
        let mustMatch = [
            "https://images.example.test/pixel.gif",
            "https://images.example.test/pixel",
            "https://images.example.test/image.gif?kind=pixel&size=1",
            "https://images.example.test/image.gif?pixel=1",
            "https://images.example.test/track/open.gif",
            "https://images.example.test/track",
            "https://images.example.test/tracking.gif",
            "https://images.example.test/tracking",
            "https://images.example.test/beacon.gif",
            "https://images.example.test/beacon",
            "https://images.example.test/analytics.png",
            "https://images.example.test/analytics",
            "https://images.example.test/report?kind=analytics&size=1",
            "https://sendgrid.net/image.gif",
            "https://clicks.sendgrid.net/image.gif",
            "https://clicks.sendgrid.net:443/image.gif",
            "https://t.sidekickopen69.com/image.gif",
            "HTTPS://A.SENDGRID.NET:443/image.gif",
        ]
        let mustNotMatch = [
            "data:image/gif;base64,...open...pixel...track...",
            "cid:open-pixel@example.test",
            "zenmail-render://message/open/pixel",
            "file:///tmp/tracker-pixel.gif",
            "https://assets.example.test/fonts/open-sans.png",
            "https://assets.example.test/opengraph/card.png",
            "https://example.test/open/house.png",
            "https://assets.example.test/contract/image.png",
            "https://assets.example.test/pixelated-art.png",
            "https://assets.example.test/analyticsdashboard.png",
            "https://assets.example.test/hero.png?utm_source=newsletter",
            "https://sendgrid.net.evil.test/image.png",
            "https://notsendgrid.net/image.png",
            "https://sidekickopen69.com/image.png",
            "https://t.sidekickopen.com/image.png",
            "https://t.sidekickopen69.com.evil.test/image.png",
            "https://mailchimp.com/assets/logo.png",
            "https://mandrill.com/assets/logo.png",
            "https://postmarkapp.com/assets/logo.png",
            "https://cdn.hubspot.com/assets/logo.png",
            "https://marketo.com/assets/logo.png",
            "https://intercom.com/assets/logo.png",
        ]

        for url in mustMatch {
            #expect(try Self.matchesTrackerRule(url), "expected tracker URL to match: \(url)")
        }
        for url in mustNotMatch {
            #expect(try !Self.matchesTrackerRule(url), "expected benign URL not to match: \(url)")
        }
    }

    @MainActor @Test func trackerContentRuleListCompiles() async throws {
        let json = try MailRenderingResources.trackerRuleListJSON()
        _ = try await MailRenderingResources.compileTrackerRules(
            identifier: "MailRenderingRuleListTests",
            json: json
        )
    }

    @MainActor @Test func warmerWebViewInstallsClipboardRevertInEveryFrame() {
        let webView = WebKitWarmer.makeTestWebView()
        let clipboard = webView.configuration.userContentController.userScripts
            .first { $0.source.contains("MailClipboardRevert") }

        // Message bodies live in scheme-served iframes, so the script must
        // inject into subframes, not just the card document.
        #expect(clipboard != nil)
        #expect(clipboard?.isForMainFrameOnly == false)
    }

    @MainActor @Test func warmerUsesPrivateWebsiteDataAndIsolatedAuthorStylePolicy() {
        let webView = WebKitWarmer.makeTestWebView()
        let scripts = webView.configuration.userContentController.userScripts
        let authorStylePolicy = scripts.first {
            $0.source.contains("ZenMailAuthorStylePolicy")
        }
        let darkAppearancePolicyIndex = scripts.firstIndex {
            $0.source.contains("ZenMailDarkAppearancePolicy")
        }
        let appearanceReadyIndex = scripts.firstIndex {
            $0.source.contains("data-zenmail-appearance-ready")
        }
        let externalLinkBridge = scripts.first {
            $0.source.contains(WebKitWarmer.externalLinkMessageName)
        }

        #expect(webView.configuration.websiteDataStore.isPersistent == false)
        #expect(authorStylePolicy != nil)
        #expect(authorStylePolicy?.isForMainFrameOnly == false)
        #expect(darkAppearancePolicyIndex != nil)
        #expect(appearanceReadyIndex != nil)
        if let darkAppearancePolicyIndex, let appearanceReadyIndex {
            #expect(appearanceReadyIndex > darkAppearancePolicyIndex)
            #expect(scripts[appearanceReadyIndex].isForMainFrameOnly == false)
        }
        #expect(externalLinkBridge != nil)
        #expect(externalLinkBridge?.isForMainFrameOnly == false)
        #expect(externalLinkBridge?.injectionTime == .atDocumentStart)
    }

    @MainActor @Test func isolatedFrameAppliesGmailCSSAndBlocksDisallowedCapabilities() async throws {
        let sanitized = MailHTMLSanitizer.sanitize("""
        <style>
          .launch {
            max-width: 600px;
            text-transform: uppercase;
            position: fixed;
            color: #112233;
            background-color: #fefefe;
          }
        </style>
        <div class="launch" style="border-radius:12px;background-image:url(https://tracker.test/pixel.gif)">
          Launch
        </div>
        """)
        let message = MailMessage(
            id: "styled-message",
            threadID: "styled-thread",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Styled",
            timestamp: 1_780_000_000,
            bodyHTML: sanitized,
            bodyText: "Launch"
        )
        let document = EmailHTMLDocument.makeRendered(
            messages: [message],
            remoteImages: false
        )
        let fixture = try await mountEmail(document, presentationID: message.threadID)
        defer { Self.tearDownAndRetainWebKitLifetime(fixture) }
        let webView = fixture.webView

        var values: [String] = []
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            values = await (try? webView.evaluateJavaScript("""
            (() => {
              const frame = document.querySelector('iframe');
              const doc = frame?.contentDocument;
              const target = doc?.querySelector('.launch');
              if (!target || !doc.querySelector('[data-zenmail-filtered-author-style]')) return [];
              const style = getComputedStyle(target);
              return [
                style.maxWidth,
                style.textTransform,
                style.position,
                style.borderRadius,
                style.backgroundImage,
                style.color,
                style.backgroundColor
              ];
            })()
            """) as? [String]) ?? []
            if values.count == 7 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(values == [
            "600px",
            "uppercase",
            "static",
            "12px",
            "none",
            "rgb(17, 34, 51)",
            "rgb(254, 254, 254)",
        ])
    }

    @MainActor @Test func linkClickInsideSchemeBackedMessageUsesAppOwnedExternalOpener() async throws {
        let destination = "https://example.test/path?from=mail"
        let message = MailMessage(
            id: "linked-message",
            threadID: "linked-thread",
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Linked",
            timestamp: 1_780_000_000,
            bodyHTML: #"<a id="mail-link" href="\#(destination)">Open link</a>"#,
            bodyText: "Open link"
        )
        let document = EmailHTMLDocument.makeRendered(messages: [message])
        var openedURLs: [URL] = []
        let warmer = WebKitWarmer.makeTestWarmer(
            trackerRulesLoader: { nil },
            externalURLOpener: { openedURLs.append($0) }
        )
        var height: CGFloat = 120
        let view = EmailBodyWebView(
            document: document,
            contentHeight: Binding(get: { height }, set: { height = $0 }),
            presentationID: "linked-thread"
        )
        let coordinator = EmailBodyWebView.Coordinator(view)
        let webView = warmer.emailWebView
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        coordinator.installHeightInvalidationHandler(for: webView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFront(nil)
        defer {
            coordinator.removeHeightInvalidationHandler()
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            window.contentView = nil
            webView.removeFromSuperview()
            window.close()
            Self.retainWebKitLifetime(warmer: warmer, window: window)
        }

        warmer.loadEmail(document)
        let ready = try await waitUntil(timeout: .seconds(3)) {
            warmer.debugCommittedEmailHTML(for: .reading) == document.parentHTML
                && !webView.isContentMasked
        }
        try #require(ready)

        var linkReady = false
        let linkDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < linkDeadline {
            linkReady = (try? await webView.evaluateJavaScript("""
            Boolean(document.querySelector('iframe')?.contentDocument?.querySelector('#mail-link'))
            """) as? Bool) == true
            if linkReady { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(linkReady)

        _ = try await webView.evaluateJavaScript("""
        document.querySelector('iframe').contentDocument.querySelector('#mail-link').click()
        """)
        let received = try await waitUntil(timeout: .seconds(2)) {
            openedURLs.map(\.absoluteString) == [destination]
        }

        #expect(received)
    }

    @MainActor @Test func warmerWebViewInstallsCompiledTrackerRules() async throws {
        let json = try MailRenderingResources.trackerRuleListJSON()
        let rules = try await MailRenderingResources.compileTrackerRules(
            identifier: "WebKitWarmerTrackerRulesTests",
            json: json
        )
        let webView = WebKitWarmer.makeTestWebView(trackerRules: rules)

        #expect(webView.configuration.userContentController.userScripts.map(\.source).joined().contains(WebKitWarmer.heightInvalidationMessageName))
    }

    @MainActor @Test func warmerDefersRealEmailLoadUntilTrackerRulesResolve() async throws {
        let json = try MailRenderingResources.trackerRuleListJSON()
        let rules = try await MailRenderingResources.compileTrackerRules(
            identifier: "WebKitWarmerDeferralTests",
            json: json
        )

        var continuation: CheckedContinuation<WKContentRuleList?, Never>?
        let warmer = WebKitWarmer.makeTestWarmer {
            await withCheckedContinuation { continuation = $0 }
        }
        let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Deferred</p>")

        warmer.prewarm()
        warmer.loadEmail(document)

        #expect(warmer.debugPendingEmailHTML(for: .reading) == document.parentHTML)
        #expect(warmer.debugLoadedEmailHTML(for: .reading) == "<html><body></body></html>")

        for _ in 0..<20 {
            if continuation != nil { break }
            await Task.yield()
        }
        #expect(continuation != nil)

        continuation?.resume(returning: rules)

        for _ in 0..<20 {
            if warmer.debugPendingEmailHTML(for: .reading) == nil,
               warmer.debugLoadedEmailHTML(for: .reading) == document.parentHTML {
                break
            }
            await Task.yield()
        }

        #expect(warmer.debugPendingEmailHTML(for: .reading) == nil)
        #expect(warmer.debugLoadedEmailHTML(for: .reading) == document.parentHTML)
    }

    @MainActor @Test func warmerReplacesSchemeDocumentsPerSurface() async {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let first = EmailHTMLDocument.makeRendered(messages: [
            MailMessage(
                id: "m1",
                threadID: "t1",
                senderName: "Ada",
                senderEmail: "ada@example.com",
                subject: "",
                timestamp: 1_780_000_000,
                bodyHTML: "<p>First</p>",
                bodyText: "First",
                recipients: [MessageRecipient(name: "Me", email: "me@example.com", kind: "to")]
            ),
        ])
        let second = EmailHTMLDocument.makeRendered(messages: [
            MailMessage(
                id: "m2",
                threadID: "t2",
                senderName: "Bea",
                senderEmail: "bea@example.com",
                subject: "",
                timestamp: 1_780_000_100,
                bodyHTML: "<p>Second</p>",
                bodyText: "Second",
                recipients: [MessageRecipient(name: "Me", email: "me@example.com", kind: "to")]
            ),
            MailMessage(
                id: "m3",
                threadID: "t2",
                senderName: "Bea",
                senderEmail: "bea@example.com",
                subject: "",
                timestamp: 1_780_000_200,
                bodyHTML: "<p>Third</p>",
                bodyText: "Third",
                recipients: [MessageRecipient(name: "Me", email: "me@example.com", kind: "to")]
            ),
        ])

        warmer.loadEmail(first, surface: .reading)
        warmer.loadEmail(second, surface: .reading)
        warmer.loadEmail(first, surface: .zen)

        for _ in 0..<20 {
            if warmer.debugRegisteredDocumentPaths(for: .reading).count == 3,
               warmer.debugRegisteredDocumentPaths(for: .zen).count == 2 {
                break
            }
            await Task.yield()
        }

        let readingPaths = warmer.debugRegisteredDocumentPaths(for: .reading)
        let zenPaths = warmer.debugRegisteredDocumentPaths(for: .zen)

        #expect(readingPaths == second.framePaths.union([second.entryURL.path]))
        #expect(zenPaths == first.framePaths.union([first.entryURL.path]))
        #expect(!readingPaths.contains(first.entryURL.path))
        #expect(first.framePaths.isDisjoint(with: readingPaths))
    }

    @MainActor @Test func replacingOneSurfacePreservesDocumentsSharedWithTheOtherSurface() async {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let shared = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Shared</p>")
        let replacement = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Replacement</p>")

        warmer.loadEmail(shared, surface: .reading)
        for _ in 0 ..< 100 {
            if warmer.debugRegisteredDocumentPaths(for: .reading) == [shared.entryURL.path] {
                break
            }
            await Task.yield()
        }
        warmer.loadEmail(shared, surface: .zen)
        #expect(warmer.debugRegisteredDocumentPaths(for: .zen) == [shared.entryURL.path])
        warmer.loadEmail(replacement, surface: .reading)

        let zenPaths = warmer.debugRegisteredDocumentPaths(for: .zen)
        let availablePaths = warmer.debugAvailableDocumentPaths()
        #expect(zenPaths == [shared.entryURL.path])
        #expect(zenPaths.isSubset(of: availablePaths))
    }

    @MainActor private static func rules() throws -> [[String: Any]] {
        let json = try MailRenderingResources.trackerRuleListJSON()
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try #require(object as? [[String: Any]])
    }

    @MainActor private static func matchesTrackerRule(_ value: String) throws -> Bool {
        try rules().contains { rule in
            guard let trigger = rule["trigger"] as? [String: Any],
                  let filter = trigger["url-filter"] as? String,
                  let expression = try? NSRegularExpression(
                      pattern: filter,
                      options: [.caseInsensitive]
                  )
            else { return false }
            return expression.firstMatch(
                in: value,
                range: NSRange(value.startIndex..<value.endIndex, in: value)
            ) != nil
        }
    }

}

@MainActor
final class WebKitPresentationFixture {
    let warmer: WebKitWarmer
    let window: NSWindow
    let coordinator: EmailBodyWebView.Coordinator
    var webView: WKWebView { warmer.emailWebView }

    init(
        warmer: WebKitWarmer,
        window: NSWindow,
        coordinator: EmailBodyWebView.Coordinator
    ) {
        self.warmer = warmer
        self.window = window
        self.coordinator = coordinator
    }

    func tearDown() {
        coordinator.removeHeightInvalidationHandler()
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.contentView = nil
        webView.removeFromSuperview()
        window.close()
    }
}

private actor ReplyQuoteCancellationGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var observedCancellation = false

    func render(
        _ document: EmailHTMLDocument.RenderedDocument
    ) async -> EmailHTMLDocument.RenderedDocument {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        observedCancellation = Task.isCancelled
        return document
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
