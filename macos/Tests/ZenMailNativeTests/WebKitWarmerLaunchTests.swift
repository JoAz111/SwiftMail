// SPDX-License-Identifier: MIT
//
// This file contains executable tests for WebKit Warmer launch cost. `App.init` touches the warmer to register the inline-image loader before any window exists, so that touch must not build a WKWebView (and spawn WebContent) on the launch path.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("WebKit warmer launch cost")
@MainActor
struct WebKitWarmerLaunchTests {
    @Test func registeringTheInlineImageLoaderBuildsNoWebView() {
        let warmer = WebKitWarmer.makeTestWarmer(
            trackerRulesLoader: { nil },
            inlineImageResourceLoader: { _ in Data() }
        )

        for surface in WebKitWarmer.Surface.allCases {
            #expect(!warmer.debugHasWebView(for: surface), "\(surface) web view was built before first use")
        }
    }

    @Test func prewarmBuildsOnlyTheReadingViewAndReplyQuoteWaitsForFirstUse() {
        let warmer = WebKitWarmer.makeTestWarmer(trackerRulesLoader: { nil })

        warmer.prewarm()

        #expect(warmer.debugHasWebView(for: .reading))
        #expect(warmer.debugLoadedEmailHTML(for: .reading) == "<html><body></body></html>")
        #expect(!warmer.debugHasWebView(for: .replyQuote))
        #expect(!warmer.debugHasWebView(for: .zen))

        let replyQuote = warmer.webView(for: .replyQuote)
        #expect(warmer.debugHasWebView(for: .replyQuote))
        #expect(replyQuote === warmer.webView(for: .replyQuote))
        #expect(replyQuote !== warmer.webView(for: .reading))
    }

    @Test func everyMailSurfaceSharesOneNonPersistentDataStore() throws {
        // `nonPersistent()` returns a new store per call, so per-view stores
        // split the in-memory cache (and network session) between the
        // reading, Zen, and reply-quote surfaces for the same message images.
        let warmer = WebKitWarmer.makeTestWarmer(trackerRulesLoader: { nil })
        let stores = WebKitWarmer.Surface.allCases.map {
            warmer.webView(for: $0).configuration.websiteDataStore
        }
        let first = try #require(stores.first)

        #expect(!first.isPersistent)
        for store in stores {
            #expect(store === first)
        }
        #expect(WebKitWarmer.makeTestWebView().configuration.websiteDataStore === first)
    }

    @Test func zenPrewarmWaitsForTheIdleHook() throws {
        var idleWork: [@MainActor () -> Void] = []
        let warmer = WebKitWarmer.makeTestWarmer(
            trackerRulesLoader: { nil },
            idleScheduler: { idleWork.append($0) }
        )
        #expect(idleWork.isEmpty, "shared init must not schedule Zen warm-up")
        #expect(!warmer.debugHasWebView(for: .zen))

        warmer.prewarm()
        warmer.prewarm()

        // Launch prewarm only schedules Zen; it is built once the run loop idles.
        #expect(idleWork.count == 1)
        #expect(!warmer.debugHasWebView(for: .zen))

        let runIdleWork = try #require(idleWork.first)
        runIdleWork()

        #expect(warmer.debugHasWebView(for: .zen))
        #expect(warmer.debugLoadedEmailHTML(for: .zen) == "<html><body></body></html>")
    }

    @Test func idleZenPrewarmNeverSupersedesARequestedZenDocument() throws {
        var idleWork: [@MainActor () -> Void] = []
        let warmer = WebKitWarmer.makeTestWarmer(
            trackerRulesLoader: { nil },
            idleScheduler: { idleWork.append($0) }
        )
        let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Zen</p>")
        warmer.prewarm()
        warmer.loadEmail(document, surface: .zen)

        let runIdleWork = try #require(idleWork.first)
        runIdleWork()

        #expect(warmer.debugRequestedEmailHTML(for: .zen) == document.parentHTML)
        #expect(warmer.debugLoadedEmailHTML(for: .zen) != "<html><body></body></html>")
    }
}
