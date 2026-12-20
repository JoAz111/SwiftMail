// SPDX-License-Identifier: MIT

import AppKit
import WebKit

/// A web view that forwards scroll-wheel events to its enclosing scroll view. Without
/// this, a `WKWebView` traps the scroll gesture over its own area, so an email body
/// embedded in a SwiftUI `ScrollView` won't scroll the surrounding message when the
/// cursor is over the body — the whole message needs to scroll as one.
final class ScrollForwardingWebView: WKWebView {
    private let contentMaskView = EmailContentMaskView()
    var isContentMasked = false
    var didAttachToWindow: (@MainActor () -> Void)?

    override func scrollWheel(with event: NSEvent) {
        if let scrollView = enclosingScrollView {
            scrollView.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }

    override func layout() {
        super.layout()
        contentMaskView.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            didAttachToWindow?()
        }
    }

    func maskContent() {
        isHidden = false
        alphaValue = 1
        isContentMasked = true
        contentMaskView.frame = bounds
        if contentMaskView.superview !== self {
            addSubview(contentMaskView, positioned: .above, relativeTo: nil)
        }
    }

    func revealContent() {
        isHidden = false
        alphaValue = 1
        isContentMasked = false
        contentMaskView.removeFromSuperview()
    }
}

private final class EmailContentMaskView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        ZenPalette.bgPrimaryNS.setFill()
        NSBezierPath(rect: dirtyRect).fill()
    }
}

extension WebKitWarmer {
    func webView(for surface: Surface) -> ScrollForwardingWebView {
        switch surface {
        case .reading:
            installTrackerRulesIfNeeded(on: emailWebView)
            return emailWebView
        case .zen:
            if let zenWebView {
                installTrackerRulesIfNeeded(on: zenWebView)
                return zenWebView
            }
            let webView = makeSurfaceWebView(for: .zen)
            zenWebView = webView
            return webView
        case .replyQuote:
            if let replyQuoteWebView {
                installTrackerRulesIfNeeded(on: replyQuoteWebView)
                return replyQuoteWebView
            }
            let webView = makeSurfaceWebView(for: .replyQuote)
            replyQuoteWebView = webView
            return webView
        }
    }

    func makeSurfaceWebView(for surface: Surface) -> ScrollForwardingWebView {
        let webView = Self.makeWebView(
            heightHandler: heightInvalidationHandler,
            messageActionHandler: messageActionHandler,
            schemeHandler: schemeHandler,
            externalURLOpener: externalURLOpener,
            trackerRules: trackerRules
        )
        if trackerRules != nil {
            trackerRulesInstalledWebViews.insert(ObjectIdentifier(webView))
        }
        installAttachmentRecovery(on: webView, surface: surface)
        return webView
    }

    /// Avatar lookups complete independently from the body render. Patch the
    /// app-owned parent DOM in place so a late avatar never causes a second
    /// top-level email navigation.
    func setMessageAvatars(_ avatars: [String: String], for surface: Surface) {
        messageAvatars[surface] = avatars
        applyMessageAvatars(to: webView(for: surface), surface: surface)
    }

    /// Installs the engine-backed byte loader at the composition root. Email
    /// views only register safe descriptors; the scheme handler performs the
    /// account-scoped read if WebKit actually requests that image.
    func setInlineImageResourceLoader(_ loader: @escaping EmailInlineImageResourceLoader) {
        schemeHandler.setInlineImageResourceLoader(loader)
    }

    @discardableResult
    func setHeightInvalidationHandler(
        for surface: Surface,
        owner: UUID = UUID(),
        presented: @escaping (String) -> Void = { _ in },
        _ handler: @escaping (_ location: String, _ height: CGFloat) -> Void
    ) -> UUID {
        heightInvalidationCallbacks[surface] = HeightInvalidationCallback(
            owner: owner,
            presented: presented,
            callback: handler
        )
        return owner
    }

    /// A representable can be dismantled after its replacement has already
    /// mounted the surface's reusable web view. Only the coordinator that installed the
    /// current callback may remove it.
    @discardableResult
    func clearHeightInvalidationHandler(for surface: Surface, owner: UUID) -> Bool {
        guard heightInvalidationCallbacks[surface]?.owner == owner else { return false }
        heightInvalidationCallbacks[surface] = nil
        return true
    }

    @discardableResult
    func setMessageActionHandler(
        for surface: Surface,
        owner: UUID = UUID(),
        _ handler: @escaping (MessageAction) -> Void
    ) -> UUID {
        messageActionCallbacks[surface] = MessageActionCallback(
            owner: owner,
            callback: handler
        )
        return owner
    }

    /// The warm web view may move to a replacement representable before the
    /// old coordinator dismantles. Ownership prevents stale teardown from
    /// clearing the replacement's live action callback.
    @discardableResult
    func clearMessageActionHandler(for surface: Surface, owner: UUID) -> Bool {
        guard messageActionCallbacks[surface]?.owner == owner else { return false }
        messageActionCallbacks[surface] = nil
        return true
    }

    @discardableResult
    func setInlineReplyAnchorHandler(
        for surface: Surface,
        owner: UUID = UUID(),
        _ handler: @escaping (_ location: String, _ anchor: InlineReplyAnchor?) -> Void
    ) -> UUID {
        inlineReplyAnchorCallbacks[surface] = InlineReplyAnchorCallback(
            owner: owner,
            callback: handler
        )
        return owner
    }

    @discardableResult
    func clearInlineReplyAnchorHandler(for surface: Surface, owner: UUID) -> Bool {
        guard inlineReplyAnchorCallbacks[surface]?.owner == owner else { return false }
        inlineReplyAnchorCallbacks[surface] = nil
        return true
    }

    /// Retains desired native-editor placement independently from the current
    /// parent DOM. Same-thread host patches replace `document.body`, so the
    /// layout is reapplied whenever that trusted shell settles.
    func setInlineReplyPresentation(
        _ presentation: InlineReplyPresentation,
        for surface: Surface
    ) {
        guard inlineReplyPresentations[surface] != presentation else { return }
        inlineReplyPresentations[surface] = presentation
        applyInlineReplyPresentation(for: surface)
    }

    func reapplyInlineReplyPresentation(for surface: Surface) {
        applyInlineReplyPresentation(for: surface)
    }

    /// Keep one reader ready. Zen and reply quotes are created on demand.
    func prewarm() {
        guard !warmed else { return }
        warmed = true
        prepareTrackerRules()
        prewarmBlankDocument(on: .reading)
    }

    func handleMemoryPressure() {
        schemeHandler.discardCachedImages()
    }

    /// A newly attached coordinator may already own this surface when an
    /// older view is dismantled. Only retire an unowned secondary web view.
    func retireIfUnused(_ view: WKWebView, surface: Surface) {
        guard surface != .reading, owns(view, surface: surface),
              view.navigationDelegate == nil, heightInvalidationCallbacks[surface] == nil
        else { return }
        if surface == .zen { zenWebView = nil } else { replyQuoteWebView = nil }
        view.stopLoading()
        trackerRulesInstalledWebViews.remove(ObjectIdentifier(view))
        schemeHandler.register(nil, for: surface)
        messageActionCallbacks[surface] = nil
        inlineReplyAnchorCallbacks[surface] = nil
        inlineReplyPresentations[surface] = nil
        messageAvatars[surface] = nil
        requestedDocument[surface] = nil
        submittedDocument[surface] = nil
        committedDocument[surface] = nil
        pendingDocument[surface] = nil
        activeNavigation[surface] = nil
        activeHostPatchTokens[surface] = nil
        presentationReconciliationTokens[surface] = nil
        terminalFailureNavigation[surface] = nil
        recoveryAttempts[surface] = nil
        prewarmedHTML[surface] = nil
        revealGates[surface] = nil
        readableLocation[surface] = nil
    }

    /// `prewarm()` can race the first real presentation during launch. A
    /// blank load must never supersede an email that is already requested,
    /// deferred behind tracker rules, or navigating.
    private func prewarmBlankDocument(on surface: Surface) {
        let blankHTML = "<html><body></body></html>"
        guard requestedDocument[surface] == nil,
              pendingDocument[surface] == nil,
              activeNavigation[surface] == nil else { return }
        webView(for: surface).loadHTMLString(blankHTML, baseURL: nil)
        prewarmedHTML[surface] = blankHTML
    }
}
