// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension WebKitWarmer {
    /// SwiftUI can rehost the shared WKWebView while WebKit is settling a
    /// custom-scheme navigation or an in-place host patch. In that narrow
    /// delegate gap WebKit has already installed the new content-addressed
    /// document, but its completion callback is lost and the safety mask would
    /// otherwise remain forever. The exact final URL is authoritative here:
    /// host patches update it only after replacing the trusted parent DOM, and
    /// full navigations expose it only for the registered document.
    func schedulePresentationReconciliation(
        _ document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface,
        remainingAttempts: Int = 160
    ) {
        let token = presentationReconciliationTokens[surface] ?? UUID()
        presentationReconciliationTokens[surface] = token
        Task { @MainActor [weak self, weak webView] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, let webView,
                  self.presentationReconciliationTokens[surface] == token,
                  self.requestedDocument[surface] == document,
                  self.submittedDocument[surface] == document,
                  self.owns(webView, surface: surface)
            else { return }
            if self.reconcileSettledPresentation(document, in: webView, surface: surface) {
                self.presentationReconciliationTokens[surface] = nil
            } else {
                self.probeSettledPresentation(
                    document,
                    in: webView,
                    surface: surface,
                    token: token,
                    remainingAttempts: remainingAttempts
                )
            }
        }
    }

    private func probeSettledPresentation(
        _ document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface,
        token: UUID,
        remainingAttempts: Int
    ) {
        webView.callAsyncJavaScript(
            Self.presentationProbeScript,
            arguments: [:],
            in: nil,
            in: .defaultClient
        ) { [weak self, weak webView] result in
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView,
                      self.presentationReconciliationTokens[surface] == token,
                      self.requestedDocument[surface] == document,
                      self.submittedDocument[surface] == document,
                      self.owns(webView, surface: surface)
                else { return }

                if case .success(let value) = result,
                   let payload = value as? [String: Any],
                   payload["ready"] as? Bool == true,
                   let location = payload["location"] as? String,
                   location == document.entryURL.absoluteString {
                    self.settlePresentation(document, in: webView, surface: surface)
                    self.presentationReconciliationTokens[surface] = nil
                    if let number = payload["height"] as? NSNumber,
                       number.doubleValue > 0 {
                        self.heightInvalidationCallbacks[surface]?.callback(
                            location,
                            CGFloat(number.doubleValue)
                        )
                    }
                } else if remainingAttempts > 1 {
                    self.schedulePresentationReconciliation(
                        document,
                        in: webView,
                        surface: surface,
                        remainingAttempts: remainingAttempts - 1
                    )
                } else {
                    self.presentationReconciliationTokens[surface] = nil
                }
            }
        }
    }

    @discardableResult
    private func reconcileSettledPresentation(
        _ document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface
    ) -> Bool {
        guard terminalFailureNavigation[surface] == nil,
              !webView.isLoading,
              webView.url == document.entryURL
        else { return false }
        settlePresentation(document, in: webView, surface: surface)
        return true
    }

    func settlePresentation(
        _ document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface
    ) {
        activeNavigation[surface] = nil
        activeHostPatchTokens[surface] = nil
        presentationReconciliationTokens[surface] = nil
        committedDocument[surface] = document
        recoveryAttempts[surface] = 0
        applyMessageAvatars(to: webView, surface: surface)
        applyInlineReplyPresentation(for: surface)
        let location = document.entryURL.absoluteString
        let decision = revealGates[surface, default: EmailPresentationRevealGate()].committed(
            location: location,
            // A same-thread host patch keeps the readable body unmasked; only
            // a masked, framed document has a latest frame worth waiting for.
            awaitsLatestFrame: webView.isContentMasked && !document.frameDocuments.isEmpty
        )
        apply(decision, in: webView, surface: surface)
        measurePresentationHeight(document, in: webView, surface: surface)
        if surface == .reading { ZenSignposts.openWebNavigationCommitted() }
    }

    func apply(
        _ decision: EmailPresentationRevealGate.Decision,
        in webView: WKWebView,
        surface: Surface
    ) {
        switch decision {
        case .ignore:
            return
        case .wait:
            guard let location = revealGates[surface]?.awaitingLocation else { return }
            Task { @MainActor [weak self, weak webView] in
                try? await Task.sleep(for: EmailPresentationRevealGate.fallbackDelay)
                guard let self, let webView, self.owns(webView, surface: surface),
                      let decision = self.revealGates[surface]?.timedOut(location: location)
                else { return }
                self.apply(decision, in: webView, surface: surface)
            }
        case .reveal(let reveal):
            Self.reveal(webView)
            if reveal.trigger == .latestFrameReady ||
                (reveal.trigger == .immediate && committedDocument[surface]?.frameDocuments.isEmpty == true) {
                recordReadable(reveal.location, surface: surface)
            }
            if surface == .reading { ZenSignposts.openDocumentPresented() }
            if let height = reveal.height {
                heightInvalidationCallbacks[surface]?.callback(reveal.location, height)
            }
        }
    }

    func recordReadable(_ location: String, surface: Surface) {
        guard let document = committedDocument[surface], document == requestedDocument[surface],
              location == document.entryURL.absoluteString, readableLocation[surface] != location else { return }
        readableLocation[surface] = location
        heightInvalidationCallbacks[surface]?.presented(location)
    }

    func latestMessageY(in document: EmailHTMLDocument.RenderedDocument) async -> CGFloat? {
        guard isReadable(document, surface: .reading) else { return nil }
        let web = webView(for: .reading)
        let value = try? await web.evaluateJavaScript("document.querySelector('.zen-msg-latest')?.offsetTop")
        guard isReadable(document, surface: .reading), let y = value as? NSNumber else { return nil }
        return CGFloat(y.doubleValue)
    }

    func isReadable(_ document: EmailHTMLDocument.RenderedDocument, surface: Surface) -> Bool {
        readableLocation[surface] == document.entryURL.absoluteString
            && requestedDocument[surface] == document && committedDocument[surface] == document
    }

    func measurePresentationHeight(
        _ document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface
    ) {
        webView.callAsyncJavaScript(
            Self.presentationProbeScript,
            arguments: [:],
            in: nil,
            in: .defaultClient
        ) { [weak self, weak webView] result in
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView,
                      self.committedDocument[surface] == document,
                      self.owns(webView, surface: surface),
                      case .success(let value) = result,
                      let payload = value as? [String: Any],
                      payload["ready"] as? Bool == true,
                      let location = payload["location"] as? String,
                      location == document.entryURL.absoluteString,
                      let number = payload["height"] as? NSNumber,
                      number.doubleValue > 0
                else { return }
                self.heightInvalidationCallbacks[surface]?.callback(
                    location,
                    CGFloat(number.doubleValue)
                )
            }
        }
    }

    func hostPatchDidComplete(
        _ result: Result<Any, any Error>,
        token: UUID,
        document: EmailHTMLDocument.RenderedDocument,
        in webView: ScrollForwardingWebView,
        surface: Surface
    ) {
        guard activeHostPatchTokens[surface] == token,
              requestedDocument[surface] == document,
              submittedDocument[surface] == document,
              owns(webView, surface: surface)
        else { return }
        activeHostPatchTokens[surface] = nil
        presentationReconciliationTokens[surface] = nil
        switch result {
        case .success(let location):
            guard location as? String == document.entryURL.absoluteString else {
                committedDocument[surface] = nil
                performEmailLoad(document, surface: surface)
                return
            }
            settlePresentation(document, in: webView, surface: surface)
        case .failure:
            // The process may have suspended or discarded the old shell. The
            // existing content-addressed top-level navigation remains the
            // authoritative recovery path.
            committedDocument[surface] = nil
            performEmailLoad(document, surface: surface)
        }
    }
}
