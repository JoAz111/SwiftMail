// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension WebKitWarmer {
    /// Loads an email body into a surface's web view, skipping redundant reloads.
    func loadEmail(_ document: EmailHTMLDocument.RenderedDocument, surface: Surface = .reading) {
        let webView = webView(for: surface)
        if requestedDocument[surface] == document,
           shouldDedupe(document, in: webView, surface: surface) {
            if surface.remeasuresCommittedDocumentOnDedupe,
               committedDocument[surface] == document,
               webView.url == document.entryURL,
               !webView.isLoading {
                measurePresentationHeight(document, in: webView, surface: surface)
            }
            return
        }
        // A same-thread resource refresh can patch the trusted host in place;
        // keep the readable committed body visible while it settles. Cross-
        // thread navigation is still masked synchronously so old pixels never
        // appear under a newly selected subject.
        if !Self.canPreserveCommittedPresentation(
            current: committedDocument[surface],
            next: document,
            currentURL: webView.url
        ) {
            mask(webView, surface: surface)
        }
        webView.stopLoading()
        activeNavigation[surface] = nil
        activeHostPatchTokens[surface] = nil
        presentationReconciliationTokens[surface] = nil
        terminalFailureNavigation[surface] = nil
        submittedDocument[surface] = nil
        pendingDocument[surface] = nil
        requestedDocument[surface] = document
        recoveryAttempts[surface] = 0
        prepareTrackerRules()
        guard shouldDeferEmailLoad else {
            performEmailLoad(document, surface: surface)
            return
        }
        pendingDocument[surface] = document
    }

    /// The reading body stays mounted while the next thread's document is
    /// built, so the web view still holds the previous email. Cover it and
    /// abandon that request so a late commit cannot reveal it under the new
    /// subject. The next `loadEmail` masks, navigates and reveals as usual.
    func suspendPresentation(for surface: Surface) {
        let webView = webView(for: surface)
        mask(webView, surface: surface)
        webView.stopLoading()
        activeNavigation[surface] = nil
        activeHostPatchTokens[surface] = nil
        presentationReconciliationTokens[surface] = nil
        terminalFailureNavigation[surface] = nil
        pendingDocument[surface] = nil
        submittedDocument[surface] = nil
        requestedDocument[surface] = nil
    }

    /// A reused web view keeps native `<details>` state when SwiftUI removes
    /// and later remounts the same document. Restore the authored collapsed
    /// history state on remount without reloading the email.
    func collapseThreadHistory(
        in document: EmailHTMLDocument.RenderedDocument,
        surface: Surface = .reading
    ) {
        let webView = webView(for: surface)
        guard requestedDocument[surface] == document,
              committedDocument[surface] == document,
              webView.url == document.entryURL,
              !webView.isLoading
        else { return }
        webView.evaluateJavaScript(
            """
            document.querySelectorAll('details.history-group[open]').forEach(function (group) {
              group.open = false;
            });
            """,
            completionHandler: nil
        )
    }

    func prepareTrackerRules() {
        guard trackerRulesTask == nil else { return }
        let trackerRulesLoader = trackerRulesLoader
        trackerRulesTask = Task { [weak self] in
            let rules = await trackerRulesLoader()
            await MainActor.run {
                guard let self else { return }
                self.trackerRules = rules
                self.trackerRulesResolved = true
                if let readingWebView = self.readingWebView {
                    self.installTrackerRulesIfNeeded(on: readingWebView)
                }
                if let zenWebView = self.zenWebView {
                    self.installTrackerRulesIfNeeded(on: zenWebView)
                }
                if let replyQuoteWebView = self.replyQuoteWebView {
                    self.installTrackerRulesIfNeeded(on: replyQuoteWebView)
                }
                self.drainPendingHTMLLoads()
            }
            return rules
        }
    }

    func performEmailLoad(_ document: EmailHTMLDocument.RenderedDocument, surface: Surface) {
        guard requestedDocument[surface] == document else { return }
#if DEBUG
        debugLoadSubmissionCounts[surface, default: 0] &+= 1
#endif
        pendingDocument[surface] = nil
        let webView = webView(for: surface)
        if !Self.canPreserveCommittedPresentation(
            current: committedDocument[surface],
            next: document,
            currentURL: webView.url
        ) {
            mask(webView, surface: surface)
        }
        terminalFailureNavigation[surface] = nil
        if surface == .reading { ZenSignposts.openSchemeRegistrationStarted() }
        schemeHandler.register(document, for: surface)
        if surface == .reading { ZenSignposts.openSchemeRegistrationCompleted() }
        submittedDocument[surface] = document
        prewarmedHTML[surface] = nil
        if Self.canPatchHost(
            current: committedDocument[surface],
            next: document,
            currentURL: webView.url
        ), let hostUpdate = document.hostUpdate {
            performHostPatch(
                hostUpdate,
                document: document,
                in: webView,
                surface: surface
            )
            return
        }
        committedDocument[surface] = nil
        // `WKWebView.load(_:)` may return no navigation when the same app-owned
        // URL is already current after a delegate-gap stop. An explicit reload
        // repairs that hidden surface and still re-reads the freshly registered
        // in-memory document bytes.
        if surface == .reading { ZenSignposts.openWebNavigationStarted() }
        if webView.url == document.entryURL {
            let navigation = webView.reloadFromOrigin()
            activeNavigation[surface] = navigation
            if navigation == nil, !webView.isLoading {
                // A detached WKWebView can decline a same-URL reload after it
                // already finished without a delegate. The content-addressed
                // URL proves the current app-owned document is the requested
                // one, so reconcile and reveal it instead of staying hidden.
                settlePresentation(document, in: webView, surface: surface)
            }
        } else {
            activeNavigation[surface] = webView.load(URLRequest(url: document.entryURL))
        }
        schedulePresentationReconciliation(document, in: webView, surface: surface)
    }

    static func canPatchHost(
        current: EmailHTMLDocument.RenderedDocument?,
        next: EmailHTMLDocument.RenderedDocument,
        currentURL: URL?
    ) -> Bool {
        guard let current,
              current.hostUpdate != nil,
              next.hostUpdate != nil,
              currentURL == current.entryURL
        else { return false }
        return current != next
    }

    static func canPreserveCommittedPresentation(
        current: EmailHTMLDocument.RenderedDocument?,
        next: EmailHTMLDocument.RenderedDocument,
        currentURL: URL?
    ) -> Bool {
        guard let threadID = current?.threadID,
              threadID == next.threadID else { return false }
        return canPatchHost(current: current, next: next, currentURL: currentURL)
    }

    private func performHostPatch(
        _ update: EmailHTMLDocument.HostUpdate,
        document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface
    ) {
        let token = UUID()
        activeHostPatchTokens[surface] = token
        if surface == .reading { ZenSignposts.openWebNavigationStarted() }
        webView.callAsyncJavaScript(
            Self.hostPatchScript,
            arguments: [
                "bodyHTML": update.bodyHTML,
                "cssText": update.css,
                "darkMode": update.darkMode,
                "entryURL": document.entryURL.absoluteString,
            ],
            in: nil,
            in: .defaultClient
        ) { [weak self, weak webView] result in
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                self.hostPatchDidComplete(
                    result,
                    token: token,
                    document: document,
                    in: webView,
                    surface: surface
                )
            }
        }
        schedulePresentationReconciliation(document, in: webView, surface: surface)
    }
}
