// SPDX-License-Identifier: MIT

// Adapts SwiftMail's prewarmed WebKit email renderer to SwiftUI and keeps the outer
// reading surface informed of document height. HTML construction, sanitization, and
// resource serving remain in `EmailHTMLDocument`, the mail renderer, and `WebKitWarmer`.

import AppKit
import SwiftUI
import WebKit

/// Renders an email body by hosting its surface-owned, pre-warmed web view from
/// `WebKitWarmer`. Reusing one warm `WKWebView` per surface (instead of creating one
/// per presentation) means the body paints instantly — no WebContent-process spawn
/// each time.
///
/// The view reports its document height via `contentHeight` so the reading pane can
/// size it to its content. That way the web view never scrolls internally — the
/// surrounding SwiftUI `ScrollView` owns scrolling, so the sender header and body
/// move together.
struct EmailBodyWebView: NSViewRepresentable {
    /// `nil` while the next thread's document is still being built. The view
    /// stays mounted (masked, previous height) instead of being swapped out, so
    /// a thread switch never dismantles and re-hosts the shared web view.
    let document: EmailHTMLDocument.RenderedDocument?
    @Binding var contentHeight: CGFloat
    var surface: WebKitWarmer.Surface = .reading
    /// The visible mail presentation, independent of document contents. Two
    /// threads may temporarily render the same fallback document while their
    /// messages load; changing presentations must still invalidate height.
    var presentationID: String = ""
    var onMessageAction: (WebKitWarmer.MessageAction) -> Void = { _ in }
    var inlineReplyPresentation: WebKitWarmer.InlineReplyPresentation = .empty
    var onInlineReplyAnchor: (WebKitWarmer.InlineReplyAnchor?) -> Void = { _ in }
    var onPresented: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    func makeWebView(coordinator: Coordinator) -> WKWebView {
        let webView = WebKitWarmer.shared.webView(for: surface)
        webView.removeFromSuperview() // each surface's view has a single host
        coordinator.isDismantled = false
        coordinator.activate(self)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        coordinator.installHeightInvalidationHandler(for: webView)
        coordinator.installMessageActionHandler()
        coordinator.installInlineReplyAnchorHandler()
        WebKitWarmer.shared.setInlineReplyPresentation(inlineReplyPresentation, for: surface)
        guard let document else {
            WebKitWarmer.shared.suspendPresentation(for: surface)
            return webView
        }
        WebKitWarmer.shared.loadEmail(document, surface: surface)
        coordinator.reportReadable()
        if surface.collapsesThreadHistoryOnMount {
            WebKitWarmer.shared.collapseThreadHistory(in: document, surface: surface)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let documentChanged = context.coordinator.activate(self)
        context.coordinator.isDismantled = false
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.installHeightInvalidationHandler(for: webView)
        context.coordinator.installMessageActionHandler()
        context.coordinator.installInlineReplyAnchorHandler()
        WebKitWarmer.shared.setInlineReplyPresentation(inlineReplyPresentation, for: surface)
        switch Self.presentationUpdate(changed: documentChanged, next: document) {
        case .load(let document):
            WebKitWarmer.shared.loadEmail(document, surface: surface)
        case .suspend:
            WebKitWarmer.shared.suspendPresentation(for: surface)
        case .none:
            break
        }
        context.coordinator.reportReadable()
    }

    enum PresentationUpdate: Equatable {
        case load(EmailHTMLDocument.RenderedDocument)
        /// Cover the previous document and abandon its request while the
        /// next one is built; the web view stays mounted.
        case suspend
        case none
    }

    /// What an update does to the mounted web view when its inputs changed.
    static func presentationUpdate(
        changed: Bool,
        next: EmailHTMLDocument.RenderedDocument?
    ) -> PresentationUpdate {
        guard changed else { return .none }
        guard let next else { return .suspend }
        return .load(next)
    }

    /// The body height to publish for a WebKit measurement, or `nil` to keep
    /// the current one. Only the presented document may resize the slot, so
    /// between threads the previous height is held (masked) until the next
    /// document measures itself.
    static func measuredHeight(
        location: String,
        height: CGFloat,
        document: EmailHTMLDocument.RenderedDocument?,
        current: CGFloat
    ) -> CGFloat? {
        guard let document, location == document.entryURL.absoluteString else { return nil }
        let resolvedHeight = max(120, height.rounded(.up))
        guard abs(resolvedHeight - current) > 1 else { return nil }
        return resolvedHeight
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.removeHeightInvalidationHandler()
        coordinator.removeMessageActionHandler()
        coordinator.removeInlineReplyAnchorHandler()
        if webView.navigationDelegate === coordinator {
            webView.navigationDelegate = nil
        }
        if webView.uiDelegate === coordinator {
            webView.uiDelegate = nil
        }
        WebKitWarmer.shared.retireIfUnused(webView, surface: coordinator.parent.surface)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: EmailBodyWebView
        var isDismantled = false
        private var heightInvalidationOwner: UUID?
        private var installedSurface: WebKitWarmer.Surface?
        private var messageActionOwner: UUID?
        private var installedMessageActionSurface: WebKitWarmer.Surface?
        private var inlineReplyAnchorOwner: UUID?
        private var installedInlineReplySurface: WebKitWarmer.Surface?

        init(_ parent: EmailBodyWebView) { self.parent = parent }

        @discardableResult
        func activate(_ parent: EmailBodyWebView) -> Bool {
            let changed = self.parent.document != parent.document
                || self.parent.surface != parent.surface
                || self.parent.presentationID != parent.presentationID
            self.parent = parent
            return changed
        }

        func installHeightInvalidationHandler(for webView: WKWebView) {
            guard heightInvalidationOwner == nil || installedSurface != parent.surface else { return }
            removeHeightInvalidationHandler()
            let surface = parent.surface
            let owner = UUID()
            heightInvalidationOwner = owner
            installedSurface = surface
            WebKitWarmer.shared.setHeightInvalidationHandler(for: surface, owner: owner, presented: { [weak self] _ in
                self?.reportReadable()
            }) { [weak self] location, height in
                guard let self, !self.isDismantled else { return }
                self.applyMeasuredHeight(location: location, height: height)
            }
        }

        func reportReadable() {
            guard !isDismantled, let document = parent.document, let notify = parent.onPresented,
                  WebKitWarmer.shared.isReadable(document, surface: parent.surface) else { return }
            // Leave updateNSView before mutating the observable store.
            Task { @MainActor [weak self] in
                guard let self, !self.isDismantled, self.parent.document == document,
                      WebKitWarmer.shared.isReadable(document, surface: self.parent.surface) else { return }
                notify()
            }
        }

        func removeHeightInvalidationHandler() {
            guard let owner = heightInvalidationOwner, let surface = installedSurface else { return }
            WebKitWarmer.shared.clearHeightInvalidationHandler(for: surface, owner: owner)
            heightInvalidationOwner = nil
            installedSurface = nil
        }

        func installMessageActionHandler() {
            guard messageActionOwner == nil || installedMessageActionSurface != parent.surface else {
                return
            }
            removeMessageActionHandler()
            let surface = parent.surface
            let owner = UUID()
            messageActionOwner = owner
            installedMessageActionSurface = surface
            WebKitWarmer.shared.setMessageActionHandler(for: surface, owner: owner) { [weak self] action in
                guard let self, !self.isDismantled else { return }
                self.parent.onMessageAction(action)
            }
        }

        func removeMessageActionHandler() {
            guard let owner = messageActionOwner,
                  let surface = installedMessageActionSurface
            else { return }
            WebKitWarmer.shared.clearMessageActionHandler(for: surface, owner: owner)
            messageActionOwner = nil
            installedMessageActionSurface = nil
        }

        func installInlineReplyAnchorHandler() {
            guard inlineReplyAnchorOwner == nil || installedInlineReplySurface != parent.surface else {
                return
            }
            removeInlineReplyAnchorHandler()
            let surface = parent.surface
            let owner = UUID()
            inlineReplyAnchorOwner = owner
            installedInlineReplySurface = surface
            WebKitWarmer.shared.setInlineReplyAnchorHandler(
                for: surface,
                owner: owner
            ) { [weak self] location, anchor in
                guard let self,
                      !self.isDismantled,
                      location == self.parent.document?.entryURL.absoluteString
                else { return }
                self.parent.onInlineReplyAnchor(anchor)
            }
        }

        func removeInlineReplyAnchorHandler() {
            guard let owner = inlineReplyAnchorOwner,
                  let surface = installedInlineReplySurface
            else { return }
            WebKitWarmer.shared.clearInlineReplyAnchorHandler(for: surface, owner: owner)
            inlineReplyAnchorOwner = nil
            installedInlineReplySurface = nil
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            WebKitWarmer.shared.navigationDidCommit(
                navigation,
                in: webView,
                surface: parent.surface
            )
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            WebKitWarmer.shared.navigationDidFinish(
                navigation,
                in: webView,
                surface: parent.surface
            )
            WebKitWarmer.shared.reapplyInlineReplyPresentation(for: parent.surface)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: any Error
        ) {
            let disposition = WebKitWarmer.shared.navigationDidFail(
                navigation,
                in: webView,
                surface: parent.surface
            )
            apply(disposition)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            let disposition = WebKitWarmer.shared.navigationDidFail(
                navigation,
                in: webView,
                surface: parent.surface
            )
            apply(disposition)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            WebKitWarmer.shared.webContentProcessDidTerminate(
                in: webView,
                surface: parent.surface
            )
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated else {
                decisionHandler(.allow)
                return
            }
            let url = navigationAction.request.url
            switch Self.linkNavigationDisposition(
                destination: url,
                source: navigationAction.sourceFrame.request.url
            ) {
            case .allow:
                decisionHandler(.allow)
            case .cancel:
                decisionHandler(.cancel)
            case .openExternally:
                if let url {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               Self.linkNavigationDisposition(
                   destination: url,
                   source: navigationAction.sourceFrame.request.url
               ) == .openExternally {
                NSWorkspace.shared.open(url)
            }
            return nil
        }

        private func apply(_ disposition: WebKitWarmer.NavigationFailureDisposition) {
            guard disposition == .terminalPlaceholder else { return }
            AppSignposts.openDocumentPresented()
            // The placeholder is intentionally tiny and does not use the
            // failed document URL, so normal measurement rejects it. Reset
            // synchronously instead of retaining a multi-thousand-point email
            // frame under a one-line error.
            if abs(parent.contentHeight - 120) > 1 {
                parent.contentHeight = 120
            }
        }

        private func applyMeasuredHeight(location: String, height: CGFloat) {
            // `open.document` ends when the warmer lifts the mask for the
            // latest frame, not at the first (shell) height report.
            guard let resolvedHeight = EmailBodyWebView.measuredHeight(
                location: location,
                height: height,
                document: parent.document,
                current: parent.contentHeight
            ) else { return }
            parent.contentHeight = resolvedHeight
        }

        enum LinkNavigationDisposition: Equatable {
            case allow
            case cancel
            case openExternally
        }

        static func linkNavigationDisposition(
            destination: URL?,
            source: URL?
        ) -> LinkNavigationDisposition {
            guard let destination,
                  let scheme = destination.scheme?.lowercased() else { return .cancel }
            if scheme == "https" || scheme == "http" || scheme == "mailto" {
                return .openExternally
            }
            guard scheme == EmailHTMLDocument.renderingScheme,
                  destination.fragment != nil,
                  let source,
                  removingFragment(from: destination) == removingFragment(from: source)
            else { return .cancel }
            return .allow
        }

        private static func removingFragment(from url: URL) -> URL? {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return nil
            }
            components.fragment = nil
            return components.url
        }
    }

}
