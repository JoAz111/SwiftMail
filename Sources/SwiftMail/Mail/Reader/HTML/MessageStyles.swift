// SPDX-License-Identifier: MIT

import Foundation

extension EmailHTMLDocument {
    /// Chrome for the message cards — follows the app appearance in both modes.
    static let cardChromeCSS = """
    :root[data-swiftmail-dark-mode="true"] { --sm-secondary-label-color: #acacb4; }
    html, body { background: var(--sm-email-bg); }
    .sm-msg { position: relative; }
    .sm-msg:not(.sm-msg-latest)::after {
      content: ""; position: absolute; left: 12px; right: 12px; bottom: 0;
      height: 1px; background: var(--sm-separator-color); pointer-events: none;
    }
    .sm-msg > summary { list-style: none; }
    .sm-msg > summary::-webkit-details-marker { display: none; }
    .sm-msg-header {
      display: flex; align-items: center; gap: 11px;
      position: relative;
      min-height: 66px; box-sizing: border-box;
      padding: 6px 12px; cursor: pointer; user-select: none;
    }
    .sm-msg-latest > .sm-msg-header { cursor: default; }
    .sm-avatar {
      flex: none; width: 36px; height: 36px; border-radius: 50%;
      display: inline-flex; align-items: center; justify-content: center;
      font-size: 12px; font-weight: 700;
      background: rgba(127,127,127,0.14);
      color: var(--sm-label-color);
    }
    .sm-avatar.has-img {
      overflow: hidden;
      box-sizing: border-box;
      background: Canvas;
    }
    .sm-avatar-img {
      width: 100%;
      height: 100%;
      object-fit: contain;
      display: block;
      background: Canvas;
    }
    .sm-msg-meta { min-width: 0; display: flex; flex-direction: column; flex: 1; }
    .sm-sender, .sm-snippet, .sm-recipient-toggle bdi {
      min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    }
    .sm-sender { font-size: 14px; font-weight: 600; color: var(--sm-label-color); }
    .sm-date, .sm-snippet, .sm-recipient-toggle {
      font-size: 12px; color: var(--sm-secondary-label-color);
    }
    .sm-recipient-toggle {
      align-self: flex-start; max-width: 100%; padding: 0; margin: 0; border: 0;
      display: inline-flex; align-items: center; gap: 4px;
      font-family: inherit; line-height: 1.5; background: transparent; cursor: pointer;
    }
    .sm-recipient-toggle:hover, .sm-recipient-toggle[aria-expanded="true"] { color: var(--sm-label-color); }
    .sm-disclosure { font-size: 10px; }
    .sm-recipient-toggle[aria-expanded="true"] .sm-disclosure { transform: rotate(180deg); }
    .sm-msg-trailing { flex: none; display: flex; align-items: center; gap: 9px; }
    .sm-date { white-space: nowrap; font-variant-numeric: tabular-nums; }
    .sm-has-file {
      fill: none; stroke: var(--sm-secondary-label-color); stroke-width: 1.6;
      stroke-linecap: round; width: 14px; height: 14px;
    }
    .sm-message-actions { display: inline-flex; align-items: center; gap: 2px; }
    details.sm-msg:not([open]) .sm-msg-header { min-height: 45px; border-radius: 7px; }
    details.sm-msg > summary:hover { background: rgba(127,127,127,0.06); }
    details.sm-msg:not([open]) .sm-avatar { width: 24px; height: 24px; font-size: 10px; }
    details.sm-msg:not([open]) .sm-msg-meta { flex-direction: row; align-items: center; gap: 14px; }
    details.sm-msg:not([open]) .sm-sender { flex: none; max-width: 50%; font-size: 13px; }
    details.sm-msg:not([open]) .sm-snippet { font-size: 13px; }
    details.sm-msg:not([open]) .sm-message-actions,
    .sm-msg[open] .sm-has-file, .sm-msg-latest .sm-has-file { display: none; }
    @media (max-width: 470px) {
      .sm-msg-trailing { flex-direction: column; align-items: flex-end; gap: 0; }
      details.sm-msg:not([open]) .sm-msg-trailing { flex-direction: row; gap: 4px; }
      details.sm-msg:not([open]) .sm-sender { max-width: 80%; }
    }
    .sm-pending-send {
      --sm-send-progress: 1;
      flex: none; align-self: flex-start;
      min-height: 30px; box-sizing: border-box; margin-top: -3px; padding: 3px 9px 3px 4px;
      display: inline-flex; align-items: center; gap: 7px;
      border: 1px solid var(--sm-separator-color); border-radius: 999px;
      color: var(--sm-secondary-label-color); background: rgba(127,127,127,0.065);
      font-size: 12px; font-weight: 600; line-height: 1; white-space: nowrap;
      cursor: default;
    }
    .sm-msg-latest .sm-pending-send { align-self: center; margin-top: 0; }
    .sm-pending-glyph {
      position: relative; width: 22px; height: 22px; flex: none;
      display: inline-flex; align-items: center; justify-content: center;
    }
    .sm-pending-ring {
      position: absolute; inset: 0; width: 22px; height: 22px;
      overflow: visible; transform: rotate(-90deg);
    }
    .sm-pending-ring circle {
      fill: none; stroke-width: 2; vector-effect: non-scaling-stroke;
    }
    .sm-pending-ring-track { stroke: var(--sm-separator-color); }
    .sm-pending-ring-progress {
      stroke: var(--sm-secondary-label-color); stroke-linecap: round;
      stroke-dasharray: 1; stroke-dashoffset: calc(1 - var(--sm-send-progress));
    }
    .sm-pending-count {
      position: relative; z-index: 1;
      color: var(--sm-secondary-label-color);
      font: 700 8px/1 ui-monospace, SFMono-Regular, Menlo, monospace;
      font-variant-numeric: tabular-nums;
    }
    .sm-pending-plane, .sm-pending-check {
      display: none; width: 14px; height: 14px;
      fill: none; stroke: currentColor; stroke-width: 1.7;
      stroke-linecap: round; stroke-linejoin: round;
    }
    .sm-pending-send[data-phase="scheduling"] .sm-pending-ring,
    .sm-pending-send[data-phase="scheduling"] .sm-pending-count,
    .sm-pending-send[data-phase="dispatching"] .sm-pending-ring,
    .sm-pending-send[data-phase="dispatching"] .sm-pending-count,
    .sm-pending-send[data-phase="awaiting-confirmation"] .sm-pending-ring,
    .sm-pending-send[data-phase="awaiting-confirmation"] .sm-pending-count { display: none; }
    .sm-pending-send[data-phase="scheduling"] .sm-pending-plane,
    .sm-pending-send[data-phase="dispatching"] .sm-pending-plane { display: block; }
    .sm-pending-send[data-phase="awaiting-confirmation"] .sm-pending-check { display: block; }
    .sm-pending-send[data-phase="dispatching"] .sm-pending-plane {
      animation: sm-send-plane 160ms cubic-bezier(.16,1,.3,1) both;
    }
    .sm-pending-send[data-phase="awaiting-confirmation"] .sm-pending-check {
      animation: sm-send-check 170ms cubic-bezier(.16,1,.3,1) both;
    }
    .sm-pending-undo {
      margin: 0 0 0 2px; padding: 3px 1px; border: 0;
      color: var(--sm-label-color); background: transparent;
      font: inherit; font-weight: 700; line-height: 1; cursor: pointer;
    }
    .sm-pending-undo:hover, .sm-pending-undo:focus-visible {
      text-decoration: underline; outline: none;
    }
    .sm-msg-pending.sm-msg-arrival {
      transform-origin: top right;
      animation: sm-msg-arrival 200ms cubic-bezier(.16,1,.3,1) both;
    }
    .sm-msg-pending.sm-msg-arrival > .sm-msg-header::after {
      content: ""; position: absolute; inset: 3px 0;
      border-radius: 10px; pointer-events: none;
      background: rgba(127,127,127,0.09);
      animation: sm-msg-wash 420ms ease-out both;
    }
    @keyframes sm-msg-arrival {
      from { opacity: .2; transform: translateY(10px) scale(.992); }
      to { opacity: 1; transform: translateY(0) scale(1); }
    }
    @keyframes sm-msg-wash {
      from { opacity: 1; }
      to { opacity: 0; }
    }
    @keyframes sm-send-plane {
      from { opacity: .45; transform: translate(-3px, 2px) scale(.86); }
      to { opacity: 1; transform: translate(0, 0) scale(1); }
    }
    @keyframes sm-send-check {
      from { opacity: .35; transform: scale(.72); }
      to { opacity: 1; transform: scale(1); }
    }
    @media (prefers-reduced-motion: reduce) {
      .sm-msg-pending.sm-msg-arrival {
        transform: none;
        animation: sm-msg-reduced-arrival 100ms ease-out both;
      }
      .sm-msg-pending.sm-msg-arrival > .sm-msg-header::after {
        animation: sm-msg-wash 100ms ease-out both;
      }
      .sm-pending-send[data-phase="dispatching"] .sm-pending-plane,
      .sm-pending-send[data-phase="awaiting-confirmation"] .sm-pending-check {
        animation: none;
      }
    }
    @keyframes sm-msg-reduced-arrival {
      from { opacity: .65; }
      to { opacity: 1; }
    }
    .sm-message-action {
      width: 28px; height: 28px; margin: 0; padding: 0; border: 0;
      display: inline-flex; align-items: center; justify-content: center;
      border-radius: 6px; font: inherit; font-size: 20px; line-height: 1;
      color: var(--sm-secondary-label-color); background: transparent; cursor: pointer;
    }
    .sm-message-action:hover, .sm-message-action:focus-visible {
      color: var(--sm-label-color); background: rgba(127,127,127,0.12); outline: none;
    }
    .sm-message-action svg {
      width: 18px; height: 18px; fill: none; stroke: currentColor;
      stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round;
    }
    .sm-message-menu-wrap { position: relative; display: inline-flex; }
    .sm-message-menu {
      position: absolute; z-index: 20; top: 26px; right: 0;
      min-width: 124px; box-sizing: border-box; padding: 5px;
      border: 1px solid var(--sm-separator-color); border-radius: 9px;
      background: var(--sm-email-bg);
      box-shadow: 0 8px 24px rgba(0,0,0,0.18);
    }
    .sm-message-menu button {
      width: 100%; padding: 7px 9px; border: 0; border-radius: 6px;
      display: block; box-sizing: border-box; text-align: left;
      color: var(--sm-label-color); background: transparent; font: inherit; font-size: 12px;
      cursor: pointer;
    }
    .sm-message-menu button:hover, .sm-message-menu button:focus-visible {
      background: rgba(127,127,127,0.12); outline: none;
    }
    .sm-envelope-details {
      margin: 0 12px 8px 59px; padding: 12px 16px;
      border: 1px solid var(--sm-separator-color); border-radius: 10px;
      color: var(--sm-label-color); background: rgba(127,127,127,0.06);
      font-size: 12px; line-height: 1.45;
    }
    .sm-envelope-row { display: grid; grid-template-columns: 54px minmax(0, 1fr); gap: 10px; }
    .sm-envelope-row + .sm-envelope-row { margin-top: 4px; }
    .sm-envelope-row dt {
      margin: 0; color: var(--sm-secondary-label-color); text-align: right; text-transform: lowercase;
    }
    .sm-envelope-row dd { min-width: 0; margin: 0; overflow-wrap: anywhere; }
    .sm-msg-attachments {
      display: flex; flex-wrap: wrap; align-items: center; gap: 6px;
      margin: 10px 12px 16px;
    }
    .sm-attachment-chip {
      max-width: min(320px, 100%);
      display: inline-flex; align-items: stretch;
      box-sizing: border-box; overflow: hidden;
      border: 1px solid var(--sm-separator-color); border-radius: 7px;
      color: var(--sm-label-color); background: rgba(127,127,127,0.055);
    }
    .sm-attachment-chip:hover, .sm-attachment-chip:focus-within {
      background: rgba(127,127,127,0.10);
    }
    .sm-attachment-open, .sm-attachment-save {
      margin: 0; border: 0; color: inherit; background: transparent;
      font: inherit; cursor: pointer;
    }
    .sm-attachment-open {
      min-width: 0; height: 50px; padding: 0 14px;
      display: inline-flex; align-items: center; gap: 6px;
    }
    .sm-file { min-width: 0; display: flex; flex-direction: column; gap: 2px; text-align: left; }
    .sm-file-size { font-size: 11px; color: var(--sm-secondary-label-color); }
    .sm-attachment-name {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      font-size: 12px;
    }
    .sm-attachment-open svg, .sm-attachment-save svg {
      flex: none; width: 15px; height: 15px;
      fill: none; stroke: currentColor; stroke-width: 1.65;
      stroke-linecap: round; stroke-linejoin: round;
      color: var(--sm-secondary-label-color);
    }
    .sm-attachment-save {
      flex: none; width: 36px; padding: 0;
      display: inline-flex; align-items: center; justify-content: center;
      border-left: 1px solid var(--sm-separator-color);
    }
    .sm-attachment-save:hover { background: rgba(127,127,127,0.10); }
    .sm-attachment-open:focus-visible, .sm-attachment-save:focus-visible {
      outline: 2px solid var(--sm-link-color); outline-offset: -2px;
    }
    .sm-inline-reply-slot {
      height: 0; box-sizing: border-box; margin: 0 12px;
      overflow: hidden; pointer-events: none;
    }
    .sm-inline-reply-slot.is-active {
      overflow: visible;
    }
    .sm-inline-reply-slot.has-draft {
      height: 42px !important; overflow: visible; pointer-events: auto;
    }
    .sm-inline-draft {
      display: none; width: 100%; height: 36px; box-sizing: border-box;
      margin: 0; padding: 0 8px; border: 0;
      align-items: center; gap: 5px; overflow: hidden;
      color: var(--sm-label-color); background: transparent;
      font: inherit; font-size: 12px; text-align: left; cursor: pointer;
      border-top: 1px solid var(--sm-separator-color);
    }
    .sm-inline-reply-slot.has-draft .sm-inline-draft { display: flex; }
    .sm-inline-draft:hover, .sm-inline-draft:focus-visible {
      background: rgba(127,127,127,0.08); outline: none;
    }
    .sm-inline-draft-title {
      flex: none; color: var(--sm-draft-color); font-weight: 700;
    }
    .sm-inline-draft-preview {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      color: var(--sm-secondary-label-color);
    }
    details.sm-msg:not([open]) .sm-msg-body { display: none; }
    details.sm-msg:not([open]) .sm-msg-attachments { display: none; }
    details.sm-msg:not([open]) .sm-inline-reply-slot { display: none; }
    details.sm-msg[open] .sm-msg-body,
    .sm-msg-latest .sm-msg-body { display: block; }
    details.sm-msg:not([open]) .sm-recipient-toggle,
    details.sm-msg:not([open]) .sm-envelope-details { display: none; }
    details.sm-msg[open] .sm-snippet,
    .sm-msg-latest .sm-snippet { display: none; }
    .sm-msg-frame {
      display: block;
      width: 100%;
      min-height: 72px;
      border: 0;
      background: transparent;
    }
    :root[data-swiftmail-dark-mode="true"] .sm-msg-frame:not([data-swiftmail-appearance-ready="true"]) {
      visibility: hidden;
    }
    .sm-msg:has(+ .history-group)::after { display: none; }
    .history-group { min-height: 38px; box-sizing: border-box; }
    .history-group > summary {
      display: flex; align-items: center; min-height: 38px; padding: 0 12px;
      box-sizing: border-box; list-style: none; cursor: pointer;
    }
    .history-group > summary::-webkit-details-marker { display: none; }
    .history-divider {
      flex: 1 1 0; height: 1px; background: var(--sm-separator-color);
    }
    .history-count-btn {
      display: inline-block; line-height: 26px;
      flex: 0 0 auto; margin: 0 12px;
      height: 26px; padding: 0 12px; border-radius: 999px;
      border: 1px solid var(--sm-separator-color);
      background: var(--sm-email-bg);
      color: var(--sm-secondary-label-color);
      font-size: 12px; font-weight: 500;
    }
    .history-disclosure:hover .history-count-btn { background: rgba(127,127,127,0.08); color: var(--sm-label-color); }
    .history-group:not([open]) .collapsed-history { display: none; }
    .history-group[open] .history-show, .history-group:not([open]) .history-hide { display: none; }
    """
}
