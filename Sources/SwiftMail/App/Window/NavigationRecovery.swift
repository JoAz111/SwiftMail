// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension WebKitWarmer {
    func installAttachmentRecovery(
        on webView: ScrollForwardingWebView,
        surface: Surface
    ) {
        webView.didAttachToWindow = { [weak self, weak webView] in
            guard let self, let webView else { return }
            self.recoverNavigationAfterAttachment(in: webView, surface: surface)
        }
    }

    /// `NSViewRepresentable.makeNSView` asks the warmer to load before SwiftUI
    /// has attached the returned view. WebKit can decline that detached custom-
    /// scheme navigation without a failure callback. Re-submit the still-current
    /// request as soon as AppKit gives the reusable view a window.
    private func recoverNavigationAfterAttachment(
        in webView: ScrollForwardingWebView,
        surface: Surface
    ) {
        guard owns(webView, surface: surface),
              terminalFailureNavigation[surface] == nil,
              activeHostPatchTokens[surface] == nil,
              let document = requestedDocument[surface]
        else { return }
        if pendingDocument[surface] == document {
            guard trackerRulesResolved else { return }
            performEmailLoad(document, surface: surface)
            return
        }
        guard submittedDocument[surface] == document,
              committedDocument[surface] != document,
              !webView.isLoading,
              webView.url != document.entryURL
        else { return }
        activeNavigation[surface] = nil
        performEmailLoad(document, surface: surface)
    }

    func navigationDidCommit(
        _ navigation: WKNavigation?,
        in webView: WKWebView,
        surface: Surface
    ) {
        guard owns(webView, surface: surface), let navigation else { return }
        if terminalFailureNavigation[surface] === navigation {
            Self.reveal(webView)
            return
        }
        guard isActive(navigation, surface: surface),
              let document = requestedDocument[surface],
              submittedDocument[surface] == document,
              webView.url == document.entryURL,
              let webView = webView as? ScrollForwardingWebView
        else { return }
        settlePresentation(document, in: webView, surface: surface)
    }

    func navigationDidFinish(
        _ navigation: WKNavigation?,
        in webView: WKWebView,
        surface: Surface
    ) {
        if let navigation,
           terminalFailureNavigation[surface] === navigation,
           owns(webView, surface: surface) {
            terminalFailureNavigation[surface] = nil
            Self.reveal(webView)
            return
        }
        guard owns(webView, surface: surface),
              isActive(navigation, surface: surface),
              let document = requestedDocument[surface],
              webView.url == document.entryURL,
              let webView = webView as? ScrollForwardingWebView else { return }
        settlePresentation(document, in: webView, surface: surface)
    }

    @discardableResult
    func navigationDidFail(
        _ navigation: WKNavigation?,
        in webView: WKWebView,
        surface: Surface
    ) -> NavigationFailureDisposition {
        if let navigation,
           terminalFailureNavigation[surface] === navigation,
           owns(webView, surface: surface) {
            terminalFailureNavigation[surface] = nil
            mask(webView, surface: surface)
            return .ignored
        }
        guard owns(webView, surface: surface),
              isActive(navigation, surface: surface) else { return .ignored }
        activeNavigation[surface] = nil
        presentationReconciliationTokens[surface] = nil
        if surface == .reading { AppSignposts.openWebNavigationCommitted() }
        return recoverRequestedDocument(in: webView, surface: surface)
    }

    func webContentProcessDidTerminate(in webView: WKWebView, surface: Surface) {
        guard owns(webView, surface: surface) else { return }
        mask(webView, surface: surface)
        activeNavigation[surface] = nil
        activeHostPatchTokens[surface] = nil
        presentationReconciliationTokens[surface] = nil
        terminalFailureNavigation[surface] = nil
        committedDocument[surface] = nil
        recoveryAttempts[surface] = 0
        _ = recoverRequestedDocument(in: webView, surface: surface)
    }

    private func recoverRequestedDocument(
        in webView: WKWebView,
        surface: Surface
    ) -> NavigationFailureDisposition {
        guard owns(webView, surface: surface),
              let document = requestedDocument[surface] else { return .ignored }
        let attempts = recoveryAttempts[surface, default: 0]
        guard attempts < 1 else {
            // One automatic retry is enough. Replace the masked document with
            // a terminal app-owned placeholder; never reveal the previous
            // email merely because both attempts failed.
            pendingDocument[surface] = nil
            submittedDocument[surface] = nil
            committedDocument[surface] = nil
            recoveryAttempts[surface] = nil
            mask(webView, surface: surface)
            terminalFailureNavigation[surface] = webView.loadHTMLString(
                Self.terminalFailureHTML,
                baseURL: nil
            )
            return .terminalPlaceholder
        }
        recoveryAttempts[surface] = attempts + 1
        prepareTrackerRules()
        guard !shouldDeferEmailLoad else {
            pendingDocument[surface] = document
            return .retrying
        }
        performEmailLoad(document, surface: surface)
        return .retrying
    }

    /// A requested document is redundant only while WebKit is demonstrably
    /// presenting or progressing that exact document. Requested identity by
    /// itself is insufficient: the reusable view can finish without a
    /// delegate while dismantled, or can be showing the terminal placeholder.
    func shouldDedupe(
        _ document: EmailHTMLDocument.RenderedDocument,
        in webView: WKWebView,
        surface: Surface
    ) -> Bool {
        if pendingDocument[surface] == document { return true }
        if terminalFailureNavigation[surface] != nil { return true }
        if submittedDocument[surface] == document,
           activeHostPatchTokens[surface] != nil {
            return true
        }
        if submittedDocument[surface] == document,
           activeNavigation[surface] != nil,
           webView.isLoading,
           webView.window != nil {
            return true
        }
        return committedDocument[surface] == document
            && webView.url == document.entryURL
            && ((webView as? ScrollForwardingWebView)?.isContentMasked == false
                || revealGates[surface]?.awaitingLocation == document.entryURL.absoluteString)
    }

    /// Masks the surface and forgets its reveal state: whatever is presented
    /// next must earn its own reveal.
    func mask(_ webView: WKWebView, surface: Surface) {
        readableLocation[surface] = nil
        revealGates[surface] = EmailPresentationRevealGate()
        Self.mask(webView)
    }

    static func mask(_ webView: WKWebView) {
        guard let webView = webView as? ScrollForwardingWebView else { return }
        webView.maskContent()
    }

    static func reveal(_ webView: WKWebView) {
        guard let webView = webView as? ScrollForwardingWebView else { return }
        webView.revealContent()
    }

    func owns(_ webView: WKWebView, surface: Surface) -> Bool {
        switch surface {
        case .reading:
            webView === readingWebView
        case .zen:
            webView === zenWebView
        case .replyQuote:
            webView === replyQuoteWebView
        }
    }

    private func isActive(_ navigation: WKNavigation?, surface: Surface) -> Bool {
        guard let navigation, let active = activeNavigation[surface] else { return false }
        return active === navigation
    }

    func drainPendingHTMLLoads() {
        guard trackerRulesResolved else { return }
        for surface in Surface.allCases {
            guard let document = pendingDocument.removeValue(forKey: surface) else { continue }
            performEmailLoad(document, surface: surface)
        }
    }

    var shouldDeferEmailLoad: Bool {
        trackerRulesTask != nil && !trackerRulesResolved
    }
}
