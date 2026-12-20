// SPDX-License-Identifier: MIT

import AppKit

extension WebKitWarmer {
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
}
