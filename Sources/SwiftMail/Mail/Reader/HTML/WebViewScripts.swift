// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension WebKitWarmer {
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
      if (root?.dataset.swiftmailAppearance === 'pending') {
        root.removeAttribute('data-swiftmail-dark-mode');
        root.classList.add('swiftmail-forced-light');
        root.dataset.swiftmailAppearance = 'light:policy-unavailable';
      }
      window.frameElement?.setAttribute('data-swiftmail-appearance-ready', 'true');
    })();
    """
    /// Runs in WebKit's app-isolated client world. Only app-generated card
    /// chrome and CSS are replaced; untrusted bodies stay in CSP-constrained
    /// custom-scheme frames registered before this patch executes.
    static let hostPatchScript = """
    var style = document.querySelector('style[data-swiftmail-dynamic-style]');
    if (!style || !document.body) throw new Error('SwiftMail host shell unavailable');
    style.textContent = cssText;
    for (const name of ['data-swiftmail-requested-dark-mode', 'data-swiftmail-dark-mode']) {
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
      if (window.__swiftMailHeightObserverInstalled) return;
      window.__swiftMailHeightObserverInstalled = true;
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
        var slot = document.querySelector('.sm-inline-reply-slot.is-active');
        if (!slot) return null;
        var message = slot.closest('.sm-msg');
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
        var latest = document.querySelector('.sm-msg-latest iframe.sm-msg-frame[src]');
        if (latest) return latest;
        var frames = document.querySelectorAll('iframe.sm-msg-frame[src]');
        return frames.length ? frames[frames.length - 1] : null;
      }
      function publishLatestFrameReady() {
        if (!isMainFrame) return;
        var frame = latestMessageFrame();
        if (!frame || frame.getAttribute('data-swiftmail-appearance-ready') !== 'true') return;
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
        if (!isMainFrame || !container || !container.matches('details.sm-msg') || !container.open) return;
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
            document.querySelectorAll('details.sm-msg[open]').forEach(activateDeferredMessageFrame);
            if (window.MutationObserver && document.documentElement) {
              new MutationObserver(publishLatestFrameReady).observe(document.documentElement, {
                subtree: true,
                attributes: true,
                attributeFilter: ['data-swiftmail-appearance-ready']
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
}
