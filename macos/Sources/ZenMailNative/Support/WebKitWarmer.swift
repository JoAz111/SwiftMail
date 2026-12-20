// SPDX-License-Identifier: MIT

// Owns reusable WebKit instances, app-scheme document serving, tracker-rule installation,
// and document-height invalidation for email bodies. HTML construction and sanitization
// remain in the mail-rendering pipeline; SwiftUI only mounts the prepared web views.

import AppKit
import WebKit

typealias EmailInlineImageResourceLoader = @Sendable (EmailInlineImageResource) async throws -> Data

/// A web view that forwards scroll-wheel events to its enclosing scroll view. Without
/// this, a `WKWebView` traps the scroll gesture over its own area, so an email body
/// embedded in a SwiftUI `ScrollView` won't scroll the surrounding message when the
/// cursor is over the body — the whole message needs to scroll as one.
final class ScrollForwardingWebView: WKWebView {
    private let contentMaskView = EmailContentMaskView()
    private(set) var isContentMasked = false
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

/// Keeps WebKit warm so email bodies paint instantly. `WKWebView` runs its content
/// in a separate process that takes time to spawn the first time; this holds one
/// reusable, pre-warmed web view per simultaneously mountable surface and spins that
/// process up before use, so opening mail reuses warm views instead of instantiating
/// new ones for each presentation.
@MainActor
final class WebKitWarmer {
    static let shared = WebKitWarmer()
    static let heightInvalidationMessageName = "zenMailHeightInvalidated"
    static let messageActionMessageName = "zenMailMessageAction"
    static let messageActionContentWorld = WKContentWorld.world(name: "app.zenmail.message-actions")
    static let externalLinkMessageName = "zenMailExternalLink"
    static let externalLinkContentWorld = WKContentWorld.world(name: "app.zenmail.external-links")
    static let externalLinkScript = """
    (function () {
      document.addEventListener('click', function (event) {
        if (event.defaultPrevented || event.button !== 0) return;
        var element = event.target instanceof Element ? event.target : null;
        var anchor = element ? element.closest('a[href]') : null;
        if (!anchor) return;
        var destination;
        try {
          destination = new URL(anchor.getAttribute('href'), document.baseURI);
        } catch (_) {
          return;
        }
        if (destination.protocol !== 'https:' &&
            destination.protocol !== 'http:' &&
            destination.protocol !== 'mailto:') return;
        event.preventDefault();
        event.stopPropagation();
        try {
          window.webkit.messageHandlers.\(externalLinkMessageName).postMessage(destination.href);
        } catch (_) {}
      }, true);
    })();
    """
    static let terminalFailureHTML = """
    <!doctype html><html><head><meta name="color-scheme" content="light dark">
    <style>
      html,body{margin:0;background:transparent;color:#777;font:13px -apple-system,sans-serif}
      body{box-sizing:border-box;padding:28px 20px;text-align:center}
    </style></head><body>Email content couldn’t be displayed.</body></html>
    """
    static let appearanceReadyScript = """
    (() => {
      const root = document.documentElement;
      if (root?.dataset.zenmailAppearance === 'pending') {
        root.removeAttribute('data-zenmail-dark-mode');
        root.classList.add('zen-mail-forced-light');
        root.dataset.zenmailAppearance = 'light:policy-unavailable';
      }
      window.frameElement?.setAttribute('data-zenmail-appearance-ready', 'true');
    })();
    """
    /// Runs in WebKit's app-isolated client world. Only app-generated card
    /// chrome and CSS are replaced; untrusted bodies stay in CSP-constrained
    /// custom-scheme frames registered before this patch executes.
    static let hostPatchScript = """
    var style = document.querySelector('style[data-zenmail-dynamic-style]');
    if (!style || !document.body) throw new Error('SwiftMail host shell unavailable');
    style.textContent = cssText;
    for (const name of ['data-zenmail-requested-dark-mode', 'data-zenmail-dark-mode']) {
      if (darkMode) document.documentElement.setAttribute(name, 'true');
      else document.documentElement.removeAttribute(name);
    }
    document.body.innerHTML = bodyHTML;
    history.replaceState(null, '', entryURL);
    window.dispatchEvent(new Event('resize'));
    return window.location.href;
    """
    /// Confirms that the trusted, content-addressed parent DOM is installed.
    /// Child message frames can legitimately still be loading and must not
    /// keep the privacy mask over an otherwise complete thread shell.
    static let presentationProbeScript = """
    var body = document.body;
    var root = document.documentElement;
    return {
      location: window.location.href,
      ready: document.readyState !== 'loading' && !!body,
      height: Math.ceil(Math.max(
        body ? body.scrollHeight : 0,
        body ? body.offsetHeight : 0,
        root ? root.scrollHeight : 0
      ))
    };
    """
    static let heightInvalidationScript = """
    (function () {
      if (window.__zenMailHeightObserverInstalled) return;
      window.__zenMailHeightObserverInstalled = true;
      var measurementScheduled = false;
      var lastFrameHeight = 0;
      var lastHostHeight = 0;
      var lastInlineReplyGeometry = "";
      var isMainFrame = window.top === window;

      // The root scroll height includes the iframe's previous viewport.
      // Measure the content instead so a shorter reflow or closed quote can shrink it.
      function measuredFrameHeight(body) {
        return Math.max(72, body.scrollHeight, body.offsetHeight);
      }

      function measuredHostHeight() {
        var body = document.body;
        var height = 0;
        if (!body) return height;
        Array.prototype.forEach.call(body.children, function (child) {
          var style = window.getComputedStyle(child);
          var marginBottom = parseFloat(style.marginBottom) || 0;
          height = Math.max(height, child.offsetTop + child.offsetHeight + marginBottom);
        });
        var bodyStyle = window.getComputedStyle(body);
        return height + (parseFloat(bodyStyle.paddingBottom) || 0);
      }

      function measuredInlineReply() {
        var slot = document.querySelector('.zen-inline-reply-slot.is-active');
        if (!slot) return null;
        var message = slot.closest('.zen-msg');
        var messageID = message && message.dataset.messageId;
        if (!messageID) return null;
        var rect = slot.getBoundingClientRect();
        return {
          messageID: messageID,
          x: rect.left + window.scrollX,
          y: rect.top + window.scrollY,
          width: rect.width,
          height: rect.height
        };
      }

      function publishMeasurement() {
        measurementScheduled = false;
        if (!isMainFrame) {
          try {
            var frame = window.frameElement;
            if (!document.body) return;
            var frameHeight = measuredFrameHeight(document.body);
            if (frame && frameHeight > 0 && Math.abs(frameHeight - lastFrameHeight) > 1) {
              lastFrameHeight = frameHeight;
              frame.style.height = frameHeight + "px";
            }
          } catch (_) {}
          return;
        }

        var hostHeight = Math.ceil(measuredHostHeight());
        var inlineReply = measuredInlineReply();
        var inlineGeometry = inlineReply
          ? inlineReply.messageID + '|' +
              [inlineReply.x, inlineReply.y, inlineReply.width, inlineReply.height]
                .map(function (value) { return Math.round(Number(value) * 10) / 10; })
                .join('|')
          : "";
        var heightChanged = Math.abs(hostHeight - lastHostHeight) > 1;
        var inlineReplyChanged = inlineGeometry !== lastInlineReplyGeometry;
        if (hostHeight <= 0 || (!heightChanged && !inlineReplyChanged)) return;
        lastHostHeight = hostHeight;
        lastInlineReplyGeometry = inlineGeometry;
        try {
          window.webkit.messageHandlers.\(heightInvalidationMessageName).postMessage({
            location: window.location.href,
            height: hostHeight,
            inlineReply: inlineReply
          });
        } catch (_) {}
      }

      // The native side keeps the privacy mask until the latest message
      // frame has committed its final appearance. Report that moment once
      // per parent location, with the frame already sized and the host
      // height measured, so reveal and resize arrive in one message.
      var lastReadyLocation = "";
      function latestMessageFrame() {
        var latest = document.querySelector('.zen-msg-latest iframe.zen-msg-frame[src]');
        if (latest) return latest;
        var frames = document.querySelectorAll('iframe.zen-msg-frame[src]');
        return frames.length ? frames[frames.length - 1] : null;
      }
      function publishLatestFrameReady() {
        if (!isMainFrame) return;
        var frame = latestMessageFrame();
        if (!frame || frame.getAttribute('data-zenmail-appearance-ready') !== 'true') return;
        var location = window.location.href;
        if (lastReadyLocation === location) return;
        lastReadyLocation = location;
        try {
          var child = frame.contentDocument;
          var childBody = child && child.body;
          if (childBody) frame.style.height = measuredFrameHeight(childBody) + "px";
        } catch (_) {}
        var hostHeight = Math.ceil(measuredHostHeight());
        lastHostHeight = hostHeight;
        try {
          window.webkit.messageHandlers.\(heightInvalidationMessageName).postMessage({
            location: location,
            height: hostHeight,
            inlineReply: measuredInlineReply(),
            latestFrameReady: true
          });
        } catch (_) {}
      }

      function scheduleMeasurement() {
        if (measurementScheduled) return;
        measurementScheduled = true;
        // WebKit suspends animation frames in an occluded window. Keep
        // disclosures and reply placement measured if the tab is hidden.
        if (document.hidden) queueMicrotask(publishMeasurement);
        else window.requestAnimationFrame(publishMeasurement);
      }
      function activateDeferredMessageFrame(container) {
        if (!isMainFrame || !container || !container.matches('details.zen-msg') || !container.open) return;
        var frame = container.querySelector('iframe[data-src]');
        if (!frame) return;
        frame.src = frame.dataset.src;
        frame.removeAttribute('data-src');
      }
      document.addEventListener("toggle", function (event) {
        activateDeferredMessageFrame(event.target);
        scheduleMeasurement();
      }, true);
      document.addEventListener("load", scheduleMeasurement, true);
      if (isMainFrame) window.addEventListener("resize", scheduleMeasurement);
      if (window.ResizeObserver) {
        var observer = new ResizeObserver(scheduleMeasurement);
        var observe = function () {
          if (document.body) observer.observe(document.body);
          if (isMainFrame && document.documentElement) observer.observe(document.documentElement);
          if (isMainFrame) {
            document.querySelectorAll('details.zen-msg[open]').forEach(activateDeferredMessageFrame);
            if (window.MutationObserver && document.documentElement) {
              new MutationObserver(publishLatestFrameReady).observe(document.documentElement, {
                subtree: true,
                attributes: true,
                attributeFilter: ['data-zenmail-appearance-ready']
              });
            }
            publishLatestFrameReady();
          }
          scheduleMeasurement();
        };
        if (document.readyState === "loading") {
          document.addEventListener("DOMContentLoaded", observe, { once: true });
        } else {
          observe();
        }
      } else if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", scheduleMeasurement, { once: true });
      } else {
        scheduleMeasurement();
      }
    })();
    """
    static let messageActionScript = """
    (function () {
      if (window.__zenMailMessageActionsInstalled) return;
      window.__zenMailMessageActionsInstalled = true;
      var knownPendingMessageIDs = new Set();
      var pendingAnimationFrame = 0;
      var lastPendingTick = 0;

      function elementTarget(event) {
        return event.target && event.target.nodeType === Node.ELEMENT_NODE
          ? event.target
          : event.target && event.target.parentElement;
      }

      function closeMenus(except) {
        document.querySelectorAll('.zen-message-menu:not([hidden])').forEach(function (menu) {
          if (menu === except) return;
          menu.hidden = true;
          var toggle = menu.parentElement && menu.parentElement.querySelector('.zen-message-menu-toggle');
          if (toggle) toggle.setAttribute('aria-expanded', 'false');
        });
      }

      function updatePendingChrome(timestamp) {
        pendingAnimationFrame = 0;
        if (timestamp - lastPendingTick < 33) {
          pendingAnimationFrame = window.requestAnimationFrame(updatePendingChrome);
          return;
        }
        lastPendingTick = timestamp;
        var now = Date.now();
        var hasActiveCountdown = false;
        document.querySelectorAll('[data-zen-pending-send]').forEach(function (status) {
          if (status.dataset.phase !== 'undoable') return;
          var createdAt = Number(status.dataset.createdAtMs);
          var executeAfter = Number(status.dataset.executeAfterMs);
          if (!Number.isFinite(createdAt) || !Number.isFinite(executeAfter)) return;
          var remaining = Math.max(0, executeAfter - now);
          var duration = Math.max(1, executeAfter - createdAt);
          var fraction = Math.min(1, remaining / duration);
          var seconds = Math.ceil(remaining / 1000);
          status.style.setProperty('--zen-send-progress', String(fraction));
          var count = status.querySelector('[data-zen-pending-count]');
          var label = status.querySelector('[data-zen-pending-label]');
          if (count && count.textContent !== String(seconds)) count.textContent = String(seconds);
          var text = remaining > 0 ? 'Sending in ' + seconds + 's' : 'Sending…';
          if (label && label.textContent !== text) label.textContent = text;
          if (remaining > 0) hasActiveCountdown = true;
        });
        if (hasActiveCountdown) {
          pendingAnimationFrame = window.requestAnimationFrame(updatePendingChrome);
        }
      }

      function reconcilePendingChrome() {
        document.querySelectorAll('.zen-msg-pending').forEach(function (message) {
          var messageID = message.dataset.messageId;
          if (!messageID) return;
          if (knownPendingMessageIDs.has(messageID)) {
            message.classList.remove('zen-msg-arrival');
          } else {
            knownPendingMessageIDs.add(messageID);
          }
        });
        if (!pendingAnimationFrame && document.querySelector('[data-zen-pending-send]')) {
          pendingAnimationFrame = window.requestAnimationFrame(updatePendingChrome);
        }
      }

      document.addEventListener('click', function (event) {
        var target = elementTarget(event);
        if (!target || !target.closest) return;

        var recipientToggle = target.closest('.zen-recipient-toggle');
        if (recipientToggle) {
          event.preventDefault();
          event.stopPropagation();
          var card = recipientToggle.closest('.zen-msg');
          var details = card && card.querySelector('.zen-envelope-details');
          if (!details) return;
          details.hidden = !details.hidden;
          recipientToggle.setAttribute('aria-expanded', details.hidden ? 'false' : 'true');
          window.dispatchEvent(new Event('resize'));
          return;
        }

        var menuToggle = target.closest('.zen-message-menu-toggle');
        if (menuToggle) {
          event.preventDefault();
          event.stopPropagation();
          var menu = menuToggle.parentElement && menuToggle.parentElement.querySelector('.zen-message-menu');
          if (!menu) return;
          var willOpen = menu.hidden;
          closeMenus(menu);
          menu.hidden = !willOpen;
          menuToggle.setAttribute('aria-expanded', willOpen ? 'true' : 'false');
          if (willOpen) {
            var firstItem = menu.querySelector('[role="menuitem"]');
            if (firstItem) firstItem.focus();
          }
          return;
        }

        var action = target.closest('[data-zen-action]');
        if (action) {
          event.preventDefault();
          event.stopPropagation();
          var message = action.closest('.zen-msg');
          var messageID = message && message.dataset.messageId;
          var actionName = action.dataset.zenAction;
          closeMenus();
          if (!messageID || !actionName) return;
          try {
            window.webkit.messageHandlers.\(messageActionMessageName).postMessage({
              action: actionName,
              messageID: messageID,
              attachmentID: action.dataset.zenAttachmentId || null
            });
          } catch (_) {}
          return;
        }

        if (!target.closest('.zen-message-menu-wrap')) closeMenus();
      }, true);

      document.addEventListener('keydown', function (event) {
        if (event.key === 'Escape') closeMenus();
      }, true);

      window.addEventListener('resize', reconcilePendingChrome);
      reconcilePendingChrome();
    })();
    """
    /// Runs only in the trusted parent document. It reserves one native-editor
    /// slot beneath the selected message and turns other saved targets into
    /// compact draft continuations. User-authored email HTML remains isolated
    /// inside child frames and is never queried or mutated here.
    static let inlineReplyLayoutScript = """
    var activeID = typeof activeMessageID === 'string' ? activeMessageID : '';
    var requestedHeight = Math.max(0, Number(activeHeight) || 0);
    var markerMap = new Map();
    (draftMarkers || []).forEach(function (marker) {
      if (!marker || typeof marker.messageID !== 'string') return;
      markerMap.set(marker.messageID, marker);
    });

    document.querySelectorAll('.zen-inline-reply-slot[data-message-id]').forEach(function (slot) {
      var messageID = slot.dataset.messageId || '';
      var marker = markerMap.get(messageID);
      var title = slot.querySelector('.zen-inline-draft-title');
      var preview = slot.querySelector('.zen-inline-draft-preview');
      slot.classList.remove('is-active', 'has-draft');
      slot.style.height = '';
      if (title) title.textContent = '';
      if (preview) preview.textContent = '';

      if (messageID === activeID && requestedHeight > 0) {
        var message = slot.closest('.zen-msg');
        var history = message && message.closest('details.history-group');
        if (history) history.open = true;
        if (message && message.matches('details.zen-msg')) message.open = true;
        slot.classList.add('is-active');
        slot.style.height = requestedHeight + 'px';
        return;
      }

      if (marker) {
        var draftMessage = slot.closest('.zen-msg');
        var draftHistory = draftMessage && draftMessage.closest('details.history-group');
        if (draftHistory) draftHistory.open = true;
        if (draftMessage && draftMessage.matches('details.zen-msg')) draftMessage.open = true;
        slot.classList.add('has-draft');
        if (title) title.textContent = marker.title || 'Draft';
        if (preview) preview.textContent = marker.preview || '';
      }
    });
    window.dispatchEvent(new Event('resize'));
    """

    /// Which UI surface a body renders on. Each surface gets its own reusable
    /// web view so simultaneous presentations cannot steal or reparent one
    /// another.
    enum Surface: Hashable, CaseIterable {
        case reading
        case zen
        case replyQuote

        var collapsesThreadHistoryOnMount: Bool {
            switch self {
            case .reading, .zen:
                true
            case .replyQuote:
                false
            }
        }

        var remeasuresCommittedDocumentOnDedupe: Bool {
            switch self {
            case .reading, .zen:
                false
            case .replyQuote:
                true
            }
        }
    }

    struct MessageAction: Equatable, Sendable {
        enum Kind: String, Equatable, Sendable {
            case reply
            case replyAll = "reply-all"
            case forward
            case undoSend = "undo-send"
            case resumeDraft = "resume-draft"
            case openAttachment = "open-attachment"
            case saveAttachment = "save-attachment"
        }

        let kind: Kind
        let messageID: MailMessage.ID
        let attachmentID: MessageAttachment.ID?

        init(
            kind: Kind,
            messageID: MailMessage.ID,
            attachmentID: MessageAttachment.ID? = nil
        ) {
            self.kind = kind
            self.messageID = messageID
            self.attachmentID = attachmentID
        }
    }

    struct InlineReplyDraftMarker: Equatable, Sendable {
        let messageID: MailMessage.ID
        let title: String
        let preview: String
    }

    struct InlineReplyPresentation: Equatable, Sendable {
        static let empty = InlineReplyPresentation(
            activeMessageID: nil,
            activeHeight: 0,
            draftMarkers: []
        )

        let activeMessageID: MailMessage.ID?
        let activeHeight: CGFloat
        let draftMarkers: [InlineReplyDraftMarker]
    }

    struct InlineReplyAnchor: Equatable, Sendable {
        let messageID: MailMessage.ID
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    enum NavigationFailureDisposition: Equatable {
        case ignored
        case retrying
        case terminalPlaceholder
    }

    /// Reused for every reading-pane email body — created once, on first use
    /// (`prewarm()` or the first presentation), never re-instantiated.
    /// `shared` is first touched from `App.init` to register the inline-image
    /// loader, so construction must not build a `WKWebView` before a window.
    private var readingWebView: ScrollForwardingWebView?
    var emailWebView: ScrollForwardingWebView {
        if let readingWebView { return readingWebView }
        let webView = makeSurfaceWebView(for: .reading)
        readingWebView = webView
        return webView
    }
    /// Zen Mode's own instance, created lazily on first Zen entry.
    private var zenWebView: ScrollForwardingWebView?
    /// Expanded inline replies own a third instance so they can remain visible
    /// beside the reading document without reparenting either surface.
    private var replyQuoteWebView: ScrollForwardingWebView?

    private let heightInvalidationHandler = HeightInvalidationHandler()
    private let messageActionHandler = MessageActionHandler()
    private let schemeHandler = EmailDocumentSchemeHandler()
    private let trackerRulesLoader: () async -> WKContentRuleList?
    private let externalURLOpener: (URL) -> Void
    typealias IdleScheduler = (@escaping @MainActor () -> Void) -> Void
    private struct HeightInvalidationCallback {
        let owner: UUID
        let presented: (String) -> Void
        let callback: (_ location: String, _ height: CGFloat) -> Void
    }
    private var readableLocation: [Surface: String] = [:]
    private struct MessageActionCallback {
        let owner: UUID
        let callback: (MessageAction) -> Void
    }
    private struct InlineReplyAnchorCallback {
        let owner: UUID
        let callback: (_ location: String, _ anchor: InlineReplyAnchor?) -> Void
    }

    private var heightInvalidationCallbacks: [Surface: HeightInvalidationCallback] = [:]
    private var messageActionCallbacks: [Surface: MessageActionCallback] = [:]
    private var inlineReplyAnchorCallbacks: [Surface: InlineReplyAnchorCallback] = [:]
    private var inlineReplyPresentations: [Surface: InlineReplyPresentation] = [:]
    private var messageAvatars: [Surface: [String: String]] = [:]
    private var requestedDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    private var submittedDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    private var committedDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    private var pendingDocument: [Surface: EmailHTMLDocument.RenderedDocument] = [:]
    private var activeNavigation: [Surface: WKNavigation] = [:]
    private var activeHostPatchTokens: [Surface: UUID] = [:]
    private var presentationReconciliationTokens: [Surface: UUID] = [:]
    private var terminalFailureNavigation: [Surface: WKNavigation] = [:]
    private var recoveryAttempts: [Surface: Int] = [:]
    private var prewarmedHTML: [Surface: String] = [:]
    private var revealGates: [Surface: EmailPresentationRevealGate] = [:]
    private var trackerRulesTask: Task<WKContentRuleList?, Never>?
    private var trackerRules: WKContentRuleList?
    private var trackerRulesResolved = false
    private var trackerRulesInstalledWebViews: Set<ObjectIdentifier> = []
    private var warmed = false
#if DEBUG
    private var debugLoadSubmissionCounts: [Surface: UInt64] = [:]
#endif

    private init(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        externalURLOpener: @escaping (URL) -> Void
    ) {
        self.trackerRulesLoader = trackerRulesLoader
        self.externalURLOpener = externalURLOpener
        heightInvalidationHandler.warmer = self
        messageActionHandler.warmer = self
    }

    private convenience init(trackerRulesLoader: @escaping () async -> WKContentRuleList?) {
        self.init(
            trackerRulesLoader: trackerRulesLoader,
            externalURLOpener: Self.openExternalURL
        )
    }

    private convenience init() {
        self.init(trackerRulesLoader: Self.loadTrackerRules)
    }

    /// One ephemeral store for every mail surface. `nonPersistent()` returns
    /// a *new* store per call, so per-view stores gave the reading, Zen, and
    /// reply-quote views separate in-memory caches and network sessions for
    /// the same remote images. Nothing is written to disk either way.
    @MainActor static let sharedWebsiteDataStore = WKWebsiteDataStore.nonPersistent()

    private static func makeWebView(
        heightHandler: WKScriptMessageHandler,
        messageActionHandler: WKScriptMessageHandler,
        schemeHandler: WKURLSchemeHandler,
        externalURLOpener: @escaping (URL) -> Void,
        trackerRules: WKContentRuleList? = nil
    ) -> ScrollForwardingWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = sharedWebsiteDataStore
        // The reading and Zen surfaces are deliberately reused and may be
        // detached briefly while SwiftUI swaps presentations. Keep detached
        // views responsive without letting them run at full background speed;
        // the default suspend policy can pause JavaScript and layout before
        // the replacement view is mounted.
        configuration.preferences.inactiveSchedulingPolicy = .throttle
        let preferences = WKWebpagePreferences()
        // Email documents carry a CSP and no inline scripts/handlers. JavaScript
        // stays enabled for app-owned measurement/user scripts only.
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: EmailHTMLDocument.renderingScheme)
        configuration.userContentController.add(
            ExternalLinkHandler(openURL: externalURLOpener),
            contentWorld: externalLinkContentWorld,
            name: externalLinkMessageName
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: externalLinkScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: externalLinkContentWorld
            )
        )
        let appearanceResources = [
            "MailAuthorStylePolicy",
            "MailDarkAppearancePolicy",
            "MailClipboardRevert",
        ]
        if let appearanceScripts = try? appearanceResources.map({ resource in
            try MailRenderingResources.script(named: resource)
        }) {
            for source in appearanceScripts {
                configuration.userContentController.addUserScript(
                    WKUserScript(
                        source: source,
                        injectionTime: .atDocumentEnd,
                        forMainFrameOnly: false,
                        in: .world(name: "ZenMailAuthorStylePolicy")
                    )
                )
            }
        }
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.appearanceReadyScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false,
                in: .world(name: "ZenMailAuthorStylePolicy")
            )
        )
        configuration.userContentController.add(heightHandler, name: heightInvalidationMessageName)
        configuration.userContentController.addUserScript(
            WKUserScript(source: heightInvalidationScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        )
        configuration.userContentController.add(
            messageActionHandler,
            contentWorld: messageActionContentWorld,
            name: messageActionMessageName
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: messageActionScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: messageActionContentWorld
            )
        )
        if let trackerRules {
            configuration.userContentController.add(trackerRules)
        }

        let webView = ScrollForwardingWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = false
        // Native pinch/trackpad magnification is the macOS text-resizing path
        // for arbitrary HTML mail; SwiftUI Dynamic Type does not resize it.
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        // A reusable web view can still contain the prior email while a new
        // app-owned document is navigating. Cover its pixels without changing
        // WebKit's visibility: hidden or transparent web views can defer the
        // navigation whose commit callback is responsible for revealing them.
        mask(webView)
        return webView
    }

    #if DEBUG
    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?
    ) -> WebKitWarmer {
        WebKitWarmer(trackerRulesLoader: trackerRulesLoader)
    }

    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        externalURLOpener: @escaping (URL) -> Void
    ) -> WebKitWarmer {
        WebKitWarmer(
            trackerRulesLoader: trackerRulesLoader,
            externalURLOpener: externalURLOpener
        )
    }

    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        inlineImageResourceLoader: @escaping EmailInlineImageResourceLoader
    ) -> WebKitWarmer {
        let warmer = WebKitWarmer(trackerRulesLoader: trackerRulesLoader)
        warmer.setInlineImageResourceLoader(inlineImageResourceLoader)
        return warmer
    }

    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        idleScheduler _: @escaping IdleScheduler
    ) -> WebKitWarmer {
        WebKitWarmer(
            trackerRulesLoader: trackerRulesLoader,
            externalURLOpener: Self.openExternalURL
        )
    }

    static func makeTestWebView(trackerRules: WKContentRuleList? = nil) -> ScrollForwardingWebView {
        makeWebView(
            heightHandler: HeightInvalidationHandler(),
            messageActionHandler: MessageActionHandler(),
            schemeHandler: EmailDocumentSchemeHandler(),
            externalURLOpener: { _ in },
            trackerRules: trackerRules
        )
    }
    #endif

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

    private func makeSurfaceWebView(for surface: Surface) -> ScrollForwardingWebView {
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

    private func prepareTrackerRules() {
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

    private func performEmailLoad(_ document: EmailHTMLDocument.RenderedDocument, surface: Surface) {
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

    /// SwiftUI can rehost the shared WKWebView while WebKit is settling a
    /// custom-scheme navigation or an in-place host patch. In that narrow
    /// delegate gap WebKit has already installed the new content-addressed
    /// document, but its completion callback is lost and the safety mask would
    /// otherwise remain forever. The exact final URL is authoritative here:
    /// host patches update it only after replacing the trusted parent DOM, and
    /// full navigations expose it only for the registered document.
    private func schedulePresentationReconciliation(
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

    private func settlePresentation(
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

    private func apply(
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

    private func recordReadable(_ location: String, surface: Surface) {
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

    private func measurePresentationHeight(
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

    private func hostPatchDidComplete(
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

    private func installAttachmentRecovery(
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
        if surface == .reading { ZenSignposts.openWebNavigationCommitted() }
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
    private func shouldDedupe(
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
    private func mask(_ webView: WKWebView, surface: Surface) {
        readableLocation[surface] = nil
        revealGates[surface] = EmailPresentationRevealGate()
        Self.mask(webView)
    }

    private static func mask(_ webView: WKWebView) {
        guard let webView = webView as? ScrollForwardingWebView else { return }
        webView.maskContent()
    }

    private static func reveal(_ webView: WKWebView) {
        guard let webView = webView as? ScrollForwardingWebView else { return }
        webView.revealContent()
    }

    private func owns(_ webView: WKWebView, surface: Surface) -> Bool {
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

    private func drainPendingHTMLLoads() {
        guard trackerRulesResolved else { return }
        for surface in Surface.allCases {
            guard let document = pendingDocument.removeValue(forKey: surface) else { continue }
            performEmailLoad(document, surface: surface)
        }
    }

    private var shouldDeferEmailLoad: Bool {
        trackerRulesTask != nil && !trackerRulesResolved
    }

    private func installTrackerRulesIfNeeded(on webView: ScrollForwardingWebView) {
        guard let trackerRules else { return }
        let identifier = ObjectIdentifier(webView)
        guard trackerRulesInstalledWebViews.insert(identifier).inserted else { return }
        webView.configuration.userContentController.add(trackerRules)
    }

    private func applyMessageAvatars(to webView: WKWebView, surface: Surface) {
        let avatars = messageAvatars[surface] ?? [:]
        webView.callAsyncJavaScript(
            """
            var values = avatars || {};
            document.querySelectorAll('.zen-msg[data-sender-email]').forEach(function (message) {
              var avatar = message.querySelector('.zen-avatar');
              if (!avatar) return;
              var email = (message.dataset.senderEmail || '').toLowerCase();
              var uri = values[email];
              avatar.replaceChildren();
              if (uri) {
                avatar.classList.add('has-img');
                avatar.removeAttribute('style');
                var image = document.createElement('img');
                image.className = 'zen-avatar-img';
                image.alt = '';
                image.src = uri;
                avatar.appendChild(image);
              } else {
                avatar.classList.remove('has-img');
                avatar.style.background = avatar.dataset.fallbackColor || '#777';
                avatar.style.color = '#fff';
                avatar.textContent = avatar.dataset.initial || '';
              }
            });
            """,
            arguments: ["avatars": avatars],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    private func applyInlineReplyPresentation(for surface: Surface) {
        let presentation = inlineReplyPresentations[surface] ?? .empty
        let webView = webView(for: surface)
        guard let document = committedDocument[surface],
              webView.url == document.entryURL,
              !webView.isLoading
        else {
            return
        }

        let activeMessageID = presentation.activeMessageID.flatMap {
            document.messageIDs.contains($0) ? $0 : nil
        }
        let markers = presentation.draftMarkers
            .filter { document.messageIDs.contains($0.messageID) }
            .map {
                [
                    "messageID": $0.messageID,
                    "title": $0.title,
                    "preview": $0.preview,
                ]
            }
        webView.callAsyncJavaScript(
            Self.inlineReplyLayoutScript,
            arguments: [
                "activeMessageID": activeMessageID ?? "",
                "activeHeight": max(0, presentation.activeHeight),
                "draftMarkers": markers,
            ],
            in: nil,
            in: .defaultClient,
            completionHandler: nil
        )
    }

    private static func loadTrackerRules() async -> WKContentRuleList? {
        try? await MailRenderingResources.loadTrackerRules()
    }

    private static func openExternalURL(_ url: URL) {
        NSWorkspace.shared.open(url, configuration: .init()) { _, error in
            if let error {
                ZenLog.render.error(
                    "external mail link failed to open: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }

#if DEBUG
    func debugPendingEmailHTML(for surface: Surface) -> String? {
        pendingDocument[surface]?.parentHTML
    }

    func debugLoadedEmailHTML(for surface: Surface) -> String? {
        submittedDocument[surface]?.parentHTML ?? prewarmedHTML[surface]
    }

    func debugRequestedEmailHTML(for surface: Surface) -> String? {
        requestedDocument[surface]?.parentHTML
    }

    func debugCommittedEmailHTML(for surface: Surface) -> String? {
        committedDocument[surface]?.parentHTML
    }

    func debugActiveNavigation(for surface: Surface) -> WKNavigation? {
        activeNavigation[surface]
    }

    func debugTerminalFailureNavigation(for surface: Surface) -> WKNavigation? {
        terminalFailureNavigation[surface]
    }

    func debugRecoveryAttemptCount(for surface: Surface) -> Int {
        recoveryAttempts[surface, default: 0]
    }

    func debugLoadSubmissionCount(for surface: Surface) -> UInt64 {
        debugLoadSubmissionCounts[surface, default: 0]
    }

    func debugRegisteredDocumentPaths(for surface: Surface) -> Set<String> {
        schemeHandler.registeredPaths(for: surface)
    }

    func debugAvailableDocumentPaths() -> Set<String> {
        schemeHandler.availablePaths()
    }

    func debugRegisteredInlineImagePaths(for surface: Surface) -> Set<String> {
        schemeHandler.registeredInlineImagePaths(for: surface)
    }

    func debugInlineImageLoadCount() -> UInt64 {
        schemeHandler.inlineImageLoadCount()
    }

    /// Reports whether a surface's `WKWebView` exists without creating it.
    func debugHasWebView(for surface: Surface) -> Bool {
        switch surface {
        case .reading: readingWebView != nil
        case .zen: zenWebView != nil
        case .replyQuote: replyQuoteWebView != nil
        }
    }

    func debugLastReveal(for surface: Surface) -> EmailPresentationRevealGate.Reveal? {
        revealGates[surface]?.lastReveal
    }

    func debugTrackerRulesInstalled(for surface: Surface) -> Bool {
        trackerRulesInstalledWebViews.contains(ObjectIdentifier(webView(for: surface)))
    }
#endif

    fileprivate func publishHeight(
        from webView: WKWebView?,
        location: String,
        height: CGFloat,
        inlineReplyAnchor: InlineReplyAnchor?,
        latestFrameReady: Bool = false
    ) {
        let surface: Surface?
        if webView === readingWebView {
            surface = .reading
        } else if webView === zenWebView {
            surface = .zen
        } else if webView === replyQuoteWebView {
            surface = .replyQuote
        } else {
            surface = nil
        }
        guard let surface, let webView else { return }
        if latestFrameReady,
           case .reveal(let reveal) = revealGates[surface, default: EmailPresentationRevealGate()]
            .latestFrameReady(location: location, height: height) {
            // Height rides in the same message: the reveal and the resize land
            // in this main-actor turn (the callback below delivers the height).
            apply(
                .reveal(.init(location: reveal.location, trigger: reveal.trigger, height: nil)),
                in: webView,
                surface: surface
            )
        }
        // A slow frame may arrive after the cosmetic reveal timeout.
        if latestFrameReady, revealGates[surface]?.lastReveal?.location == location {
            recordReadable(location, surface: surface)
        }
        heightInvalidationCallbacks[surface]?.callback(location, height)
        inlineReplyAnchorCallbacks[surface]?.callback(location, inlineReplyAnchor)
    }

    fileprivate func publishMessageAction(
        from webView: WKWebView?,
        kind: MessageAction.Kind,
        messageID: MailMessage.ID,
        attachmentID: MessageAttachment.ID? = nil
    ) {
        let surface: Surface?
        if webView === readingWebView {
            surface = .reading
        } else if webView === zenWebView {
            surface = .zen
        } else if webView === replyQuoteWebView {
            surface = .replyQuote
        } else {
            surface = nil
        }
        guard let surface,
              let document = committedDocument[surface],
              webView?.url == document.entryURL,
              document.messageIDs.contains(messageID)
        else { return }
        switch kind {
        case .openAttachment, .saveAttachment:
            guard let attachmentID,
                  document.attachmentIDsByMessageID[messageID]?.contains(attachmentID) == true
            else { return }
        default:
            break
        }
        messageActionCallbacks[surface]?.callback(
            MessageAction(
                kind: kind,
                messageID: messageID,
                attachmentID: attachmentID
            )
        )
    }
}

private final class HeightInvalidationHandler: NSObject, WKScriptMessageHandler {
    weak var warmer: WebKitWarmer?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == WebKitWarmer.heightInvalidationMessageName,
              let payload = message.body as? [String: Any],
              let location = payload["location"] as? String,
              let number = payload["height"] as? NSNumber
        else { return }
        let inlineReplyAnchor: WebKitWarmer.InlineReplyAnchor?
        if let reply = payload["inlineReply"] as? [String: Any],
           let messageID = reply["messageID"] as? String,
           !messageID.isEmpty,
           let x = reply["x"] as? NSNumber,
           let y = reply["y"] as? NSNumber,
           let width = reply["width"] as? NSNumber,
           let height = reply["height"] as? NSNumber {
            inlineReplyAnchor = WebKitWarmer.InlineReplyAnchor(
                messageID: messageID,
                x: CGFloat(x.doubleValue),
                y: CGFloat(y.doubleValue),
                width: CGFloat(width.doubleValue),
                height: CGFloat(height.doubleValue)
            )
        } else {
            inlineReplyAnchor = nil
        }
        let latestFrameReady = payload["latestFrameReady"] as? Bool == true
        let webView = message.webView
        Task { @MainActor [weak warmer, weak webView] in
            warmer?.publishHeight(
                from: webView,
                location: location,
                height: CGFloat(number.doubleValue),
                inlineReplyAnchor: inlineReplyAnchor,
                latestFrameReady: latestFrameReady
            )
        }
    }
}

private final class MessageActionHandler: NSObject, WKScriptMessageHandler {
    weak var warmer: WebKitWarmer?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == WebKitWarmer.messageActionMessageName,
              message.frameInfo.isMainFrame,
              let payload = message.body as? [String: Any],
              let actionName = payload["action"] as? String,
              let kind = WebKitWarmer.MessageAction.Kind(rawValue: actionName),
              let messageID = payload["messageID"] as? String,
              !messageID.isEmpty
        else { return }
        let attachmentID = payload["attachmentID"] as? String
        let webView = message.webView
        Task { @MainActor [weak warmer, weak webView] in
            warmer?.publishMessageAction(
                from: webView,
                kind: kind,
                messageID: messageID,
                attachmentID: attachmentID
            )
        }
    }
}

private final class ExternalLinkHandler: NSObject, WKScriptMessageHandler {
    private let openURL: (URL) -> Void

    init(openURL: @escaping (URL) -> Void) {
        self.openURL = openURL
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == WebKitWarmer.externalLinkMessageName,
              message.frameInfo.request.url?.scheme == EmailHTMLDocument.renderingScheme,
              let value = message.body as? String,
              let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme)
        else { return }
        openURL(url)
    }
}

private final class EmailDocumentSchemeHandler: NSObject, WKURLSchemeHandler {
    private struct FrameFlight {
        let task: Task<Data, Never>
        var requestIDs: Set<ObjectIdentifier>
    }

    private struct ResourceFlight {
        let task: Task<Data, Error>
        var requestIDs: Set<ObjectIdentifier>
    }

    private let lock = NSLock()
    private var documents: [String: Data] = [:]
    private var deferredFrameDocuments: [String: EmailHTMLDocument.FrameDocumentInput] = [:]
    private var surfacePaths: [WebKitWarmer.Surface: Set<String>] = [:]
    private var frameFlights: [String: FrameFlight] = [:]
    private var requestFramePaths: [ObjectIdentifier: String] = [:]
    private var inlineImageResources: [String: EmailInlineImageResource] = [:]
    private var surfaceInlineImagePaths: [WebKitWarmer.Surface: Set<String>] = [:]
    private var inlineImageResourceLoader: EmailInlineImageResourceLoader?
    private var resourceFlights: [EmailInlineImageResource: ResourceFlight] = [:]
    private var requestResources: [ObjectIdentifier: EmailInlineImageResource] = [:]
    private var requestTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var resourceCache: [EmailInlineImageResource: Data] = [:]
    private var resourceCacheOrder: [EmailInlineImageResource] = []
    private var resourceCacheCost = 0
    private let resourceCacheCostLimit = 8 * 1_024 * 1_024
    private let singleResourceCacheLimit = 2 * 1_024 * 1_024
#if DEBUG
    private var debugInlineImageLoadCount: UInt64 = 0
#endif

    func setInlineImageResourceLoader(_ loader: @escaping EmailInlineImageResourceLoader) {
        lock.lock()
        inlineImageResourceLoader = loader
        let activeTasks = requestResources.keys.compactMap {
            requestTasks.removeValue(forKey: $0)
        }
        let activeLoads = resourceFlights.values.map(\.task)
        requestResources.removeAll()
        resourceFlights.removeAll()
        resourceCache.removeAll()
        resourceCacheOrder.removeAll()
        resourceCacheCost = 0
        lock.unlock()
        activeTasks.forEach { $0.cancel() }
        activeLoads.forEach { $0.cancel() }
    }

    func discardCachedImages() {
        lock.lock()
        resourceCache.removeAll()
        resourceCacheOrder.removeAll()
        resourceCacheCost = 0
        lock.unlock()
    }

    func register(_ document: EmailHTMLDocument.RenderedDocument?, for surface: WebKitWarmer.Surface) {
        let replacements = document?.encodedDocuments ?? [:]
        let deferredReplacements = document?.deferredFrameDocuments ?? [:]
        let paths = Set(replacements.keys).union(deferredReplacements.keys)
        let resourceReplacements = document?.inlineImageResources ?? [:]
        let resourcePaths = Set(resourceReplacements.keys)

        lock.lock()
        let previousPaths = surfacePaths[surface] ?? []
        surfacePaths[surface] = paths
        let previousResourcePaths = surfaceInlineImagePaths[surface] ?? []
        surfaceInlineImagePaths[surface] = resourcePaths
        let retainedPaths = surfacePaths.values.reduce(into: Set<String>()) {
            $0.formUnion($1)
        }
        let retainedResourcePaths = surfaceInlineImagePaths.values.reduce(into: Set<String>()) {
            $0.formUnion($1)
        }
        for path in previousPaths where !retainedPaths.contains(path) {
            documents.removeValue(forKey: path)
            deferredFrameDocuments.removeValue(forKey: path)
            frameFlights.removeValue(forKey: path)?.task.cancel()
        }
        for path in previousResourcePaths where !retainedResourcePaths.contains(path) {
            inlineImageResources.removeValue(forKey: path)
        }
        for (path, data) in replacements {
            documents[path] = data
            deferredFrameDocuments.removeValue(forKey: path)
        }
        for (path, input) in deferredReplacements {
            deferredFrameDocuments[path] = input
        }
        for (path, resource) in resourceReplacements {
            inlineImageResources[path] = resource
        }
        lock.unlock()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        if let data = document(for: url.path) {
            let response = URLResponse(
                url: url,
                mimeType: "text/html",
                expectedContentLength: data.count,
                textEncodingName: "utf-8"
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
            return
        }
        if let request = beginDeferredFrameRequest(for: url.path, task: urlSchemeTask) {
            let requestID = request.id
            let path = request.path
            let input = request.input
            let load = request.load
            let task = Task { @MainActor [weak self] in
                let data = await load.value
                do {
                    try Task.checkCancellation()
                    guard self?.completeDeferredFrameRequest(
                        requestID,
                        path: path,
                        input: input,
                        data: data
                    ) == true else { return }
                    let response = URLResponse(
                        url: url,
                        mimeType: "text/html",
                        expectedContentLength: data.count,
                        textEncodingName: "utf-8"
                    )
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                } catch {
                    _ = self?.failDeferredFrameRequest(requestID, path: path)
                }
            }

            lock.lock()
            if requestFramePaths[requestID] != nil {
                requestTasks[requestID] = task
                lock.unlock()
            } else {
                lock.unlock()
                task.cancel()
            }
            return
        }
        guard let request = beginInlineImageRequest(for: url.path, task: urlSchemeTask) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let requestID = request.id
        let resource = request.resource
        let load = request.load
        let cachedData = request.cachedData
        let task = Task { @MainActor [weak self] in
            do {
                let data: Data
                if let cachedData {
                    data = cachedData
                } else if let load {
                    data = try await load.value
                } else {
                    throw URLError(.resourceUnavailable)
                }
                try Task.checkCancellation()
                guard self?.completeInlineImageRequest(
                    requestID,
                    resource: resource,
                    data: data
                ) == true else { return }
                let response = URLResponse(
                    url: url,
                    mimeType: resource.mimeType,
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch {
                guard self?.failInlineImageRequest(requestID, resource: resource) == true else {
                    return
                }
                urlSchemeTask.didFailWithError(error)
            }
        }

        lock.lock()
        if requestResources[requestID] != nil {
            requestTasks[requestID] = task
            lock.unlock()
        } else {
            lock.unlock()
            task.cancel()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let requestID = ObjectIdentifier(urlSchemeTask as AnyObject)
        let frameCancellation = cancelDeferredFrameRequest(requestID)
        if frameCancellation.handled {
            frameCancellation.requestTask?.cancel()
            frameCancellation.sharedLoad?.cancel()
            return
        }
        let cancellation = cancelInlineImageRequest(requestID)
        cancellation.requestTask?.cancel()
        cancellation.sharedLoad?.cancel()
    }

    private func document(for path: String) -> Data? {
        lock.lock()
        let data = documents[path]
        lock.unlock()
        return data
    }

    private struct DeferredFrameRequest {
        let id: ObjectIdentifier
        let path: String
        let input: EmailHTMLDocument.FrameDocumentInput
        let load: Task<Data, Never>
    }

    private func beginDeferredFrameRequest(
        for path: String,
        task: any WKURLSchemeTask
    ) -> DeferredFrameRequest? {
        let requestID = ObjectIdentifier(task as AnyObject)
        lock.lock()
        guard let input = deferredFrameDocuments[path] else {
            lock.unlock()
            return nil
        }
        requestFramePaths[requestID] = path
        if var flight = frameFlights[path] {
            flight.requestIDs.insert(requestID)
            frameFlights[path] = flight
            lock.unlock()
            return DeferredFrameRequest(
                id: requestID,
                path: path,
                input: input,
                load: flight.task
            )
        }
        let load = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return Data() }
            return input.renderedData()
        }
        frameFlights[path] = FrameFlight(
            task: load,
            requestIDs: [requestID]
        )
        lock.unlock()
        return DeferredFrameRequest(
            id: requestID,
            path: path,
            input: input,
            load: load
        )
    }

    private func completeDeferredFrameRequest(
        _ requestID: ObjectIdentifier,
        path: String,
        input: EmailHTMLDocument.FrameDocumentInput,
        data: Data
    ) -> Bool {
        lock.lock()
        guard requestFramePaths.removeValue(forKey: requestID) == path else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        finishFrameFlight(requestID, path: path)
        guard deferredFrameDocuments[path] == input else {
            lock.unlock()
            return false
        }
        documents[path] = data
        lock.unlock()
        return true
    }

    private func failDeferredFrameRequest(
        _ requestID: ObjectIdentifier,
        path: String
    ) -> Bool {
        lock.lock()
        guard requestFramePaths.removeValue(forKey: requestID) == path else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        finishFrameFlight(requestID, path: path)
        lock.unlock()
        return true
    }

    private func cancelDeferredFrameRequest(
        _ requestID: ObjectIdentifier
    ) -> (
        handled: Bool,
        requestTask: Task<Void, Never>?,
        sharedLoad: Task<Data, Never>?
    ) {
        lock.lock()
        let requestTask = requestTasks.removeValue(forKey: requestID)
        guard let path = requestFramePaths.removeValue(forKey: requestID) else {
            lock.unlock()
            return (false, requestTask, nil)
        }
        guard var flight = frameFlights[path] else {
            lock.unlock()
            return (true, requestTask, nil)
        }
        flight.requestIDs.remove(requestID)
        if flight.requestIDs.isEmpty {
            frameFlights.removeValue(forKey: path)
            lock.unlock()
            return (true, requestTask, flight.task)
        }
        frameFlights[path] = flight
        lock.unlock()
        return (true, requestTask, nil)
    }

    /// Call only while `lock` is held.
    private func finishFrameFlight(_ requestID: ObjectIdentifier, path: String) {
        guard var flight = frameFlights[path] else { return }
        flight.requestIDs.remove(requestID)
        if flight.requestIDs.isEmpty {
            frameFlights.removeValue(forKey: path)
        } else {
            frameFlights[path] = flight
        }
    }

    private struct InlineImageRequest {
        let id: ObjectIdentifier
        let resource: EmailInlineImageResource
        let cachedData: Data?
        let load: Task<Data, Error>?
    }

    private func beginInlineImageRequest(
        for path: String,
        task: any WKURLSchemeTask
    ) -> InlineImageRequest? {
        let requestID = ObjectIdentifier(task as AnyObject)
        lock.lock()
        guard let resource = inlineImageResources[path],
              let loader = inlineImageResourceLoader else {
            lock.unlock()
            return nil
        }
        requestResources[requestID] = resource
        if let data = resourceCache[resource] {
            touchCachedResource(resource)
            lock.unlock()
            return InlineImageRequest(
                id: requestID,
                resource: resource,
                cachedData: data,
                load: nil
            )
        }
        if var flight = resourceFlights[resource] {
            flight.requestIDs.insert(requestID)
            resourceFlights[resource] = flight
            lock.unlock()
            return InlineImageRequest(
                id: requestID,
                resource: resource,
                cachedData: nil,
                load: flight.task
            )
        }
#if DEBUG
        debugInlineImageLoadCount &+= 1
#endif
        let load = Task<Data, Error> {
            try Task.checkCancellation()
            return try await loader(resource)
        }
        resourceFlights[resource] = ResourceFlight(
            task: load,
            requestIDs: [requestID]
        )
        lock.unlock()
        return InlineImageRequest(
            id: requestID,
            resource: resource,
            cachedData: nil,
            load: load
        )
    }

    private func completeInlineImageRequest(
        _ requestID: ObjectIdentifier,
        resource: EmailInlineImageResource,
        data: Data
    ) -> Bool {
        lock.lock()
        guard requestResources.removeValue(forKey: requestID) != nil else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        resourceFlights.removeValue(forKey: resource)
        cache(data, for: resource)
        lock.unlock()
        return true
    }

    private func failInlineImageRequest(
        _ requestID: ObjectIdentifier,
        resource: EmailInlineImageResource
    ) -> Bool {
        lock.lock()
        guard requestResources.removeValue(forKey: requestID) != nil else {
            lock.unlock()
            return false
        }
        requestTasks.removeValue(forKey: requestID)
        resourceFlights.removeValue(forKey: resource)
        lock.unlock()
        return true
    }

    private func cancelInlineImageRequest(
        _ requestID: ObjectIdentifier
    ) -> (requestTask: Task<Void, Never>?, sharedLoad: Task<Data, Error>?) {
        lock.lock()
        let requestTask = requestTasks.removeValue(forKey: requestID)
        guard let resource = requestResources.removeValue(forKey: requestID),
              var flight = resourceFlights[resource] else {
            lock.unlock()
            return (requestTask, nil)
        }
        flight.requestIDs.remove(requestID)
        if flight.requestIDs.isEmpty {
            resourceFlights.removeValue(forKey: resource)
            lock.unlock()
            return (requestTask, flight.task)
        }
        resourceFlights[resource] = flight
        lock.unlock()
        return (requestTask, nil)
    }

    private func cache(_ data: Data, for resource: EmailInlineImageResource) {
        guard data.count <= singleResourceCacheLimit else { return }
        if let previous = resourceCache.updateValue(data, forKey: resource) {
            resourceCacheCost -= previous.count
        }
        resourceCacheCost += data.count
        touchCachedResource(resource)
        while resourceCacheCost > resourceCacheCostLimit,
              let evicted = resourceCacheOrder.first {
            resourceCacheOrder.removeFirst()
            if let data = resourceCache.removeValue(forKey: evicted) {
                resourceCacheCost -= data.count
            }
        }
    }

    private func touchCachedResource(_ resource: EmailInlineImageResource) {
        resourceCacheOrder.removeAll { $0 == resource }
        resourceCacheOrder.append(resource)
    }

#if DEBUG
    func registeredPaths(for surface: WebKitWarmer.Surface) -> Set<String> {
        lock.lock()
        let paths = surfacePaths[surface] ?? []
        lock.unlock()
        return paths
    }

    func availablePaths() -> Set<String> {
        lock.lock()
        let paths = Set(documents.keys).union(deferredFrameDocuments.keys)
        lock.unlock()
        return paths
    }

    func registeredInlineImagePaths(for surface: WebKitWarmer.Surface) -> Set<String> {
        lock.lock()
        let paths = surfaceInlineImagePaths[surface] ?? []
        lock.unlock()
        return paths
    }

    func inlineImageLoadCount() -> UInt64 {
        lock.lock()
        let count = debugInlineImageLoadCount
        lock.unlock()
        return count
    }
#endif
}


/// Decides when a committed email document's privacy mask may lift.
///
/// Revealing at navigation commit exposed the thread shell before the latest
/// message frame loaded (hidden in dark mode until its appearance policy
/// commits), so the body appeared in a second pass. The mask now lifts when
/// the latest frame reports ready (carrying its measured height), or after
/// `fallbackDelay` so a stuck frame never leaves the pane blank. Locations
/// are the documents' content-addressed entry URLs; a fresh gate is installed
/// whenever the surface is re-masked, so late reports for a previous
/// presentation can never reveal the next one.
struct EmailPresentationRevealGate: Equatable {
    enum Trigger: Equatable { case immediate, latestFrameReady, timeout }

    struct Reveal: Equatable {
        let location: String
        let trigger: Trigger
        let height: CGFloat?
    }

    enum Decision: Equatable {
        /// Keep the mask; the caller schedules `timedOut` after `fallbackDelay`.
        case wait
        case reveal(Reveal)
        case ignore
    }

    static let fallbackDelay: Duration = .milliseconds(50)

    private(set) var awaitingLocation: String?
    private(set) var lastReveal: Reveal?
    /// A ready report can beat the commit callback; remember only the latest.
    private var earlyReady: (location: String, height: CGFloat)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.awaitingLocation == rhs.awaitingLocation
            && lhs.lastReveal == rhs.lastReveal
            && lhs.earlyReady?.location == rhs.earlyReady?.location
            && lhs.earlyReady?.height == rhs.earlyReady?.height
    }

    mutating func committed(location: String, awaitsLatestFrame: Bool) -> Decision {
        guard lastReveal?.location != location, awaitingLocation != location else {
            return .ignore
        }
        if let early = earlyReady, early.location == location {
            earlyReady = nil
            return reveal(location, .latestFrameReady, height: early.height)
        }
        guard awaitsLatestFrame else { return reveal(location, .immediate, height: nil) }
        awaitingLocation = location
        return .wait
    }

    mutating func latestFrameReady(location: String, height: CGFloat) -> Decision {
        guard awaitingLocation == location else {
            if lastReveal?.location != location { earlyReady = (location, height) }
            return .ignore
        }
        return reveal(location, .latestFrameReady, height: height)
    }

    mutating func timedOut(location: String) -> Decision {
        guard awaitingLocation == location else { return .ignore }
        return reveal(location, .timeout, height: nil)
    }

    private mutating func reveal(_ location: String, _ trigger: Trigger, height: CGFloat?) -> Decision {
        awaitingLocation = nil
        let reveal = Reveal(location: location, trigger: trigger, height: height)
        lastReveal = reveal
        return .reveal(reveal)
    }
}
