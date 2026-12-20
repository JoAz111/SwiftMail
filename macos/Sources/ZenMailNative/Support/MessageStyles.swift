// SPDX-License-Identifier: MIT

import Foundation

extension EmailHTMLDocument {
    /// Chrome for the message cards — follows the app appearance in both modes.
    static let cardChromeCSS = """
    :root[data-zenmail-dark-mode="true"] { --zen-secondary-label-color: #acacb4; }
    html, body { background: var(--zen-email-bg); }
    .zen-msg { position: relative; }
    .zen-msg:not(.zen-msg-latest)::after {
      content: ""; position: absolute; left: 12px; right: 12px; bottom: 0;
      height: 1px; background: var(--zen-separator-color); pointer-events: none;
    }
    .zen-msg > summary { list-style: none; }
    .zen-msg > summary::-webkit-details-marker { display: none; }
    .zen-msg-header {
      display: flex; align-items: center; gap: 11px;
      position: relative;
      min-height: 66px; box-sizing: border-box;
      padding: 6px 12px; cursor: pointer; user-select: none;
    }
    .zen-msg-latest > .zen-msg-header { cursor: default; }
    .zen-avatar {
      flex: none; width: 36px; height: 36px; border-radius: 50%;
      display: inline-flex; align-items: center; justify-content: center;
      font-size: 12px; font-weight: 700;
      background: rgba(127,127,127,0.14);
      color: var(--zen-label-color);
    }
    .zen-avatar.has-img {
      overflow: hidden;
      box-sizing: border-box;
      background: Canvas;
    }
    .zen-avatar-img {
      width: 100%;
      height: 100%;
      object-fit: contain;
      display: block;
      background: Canvas;
    }
    .zen-msg-meta { min-width: 0; display: flex; flex-direction: column; flex: 1; }
    .zen-sender, .zen-snippet, .zen-recipient-toggle bdi {
      min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    }
    .zen-sender { font-size: 14px; font-weight: 600; color: var(--zen-label-color); }
    .zen-date, .zen-snippet, .zen-recipient-toggle {
      font-size: 12px; color: var(--zen-secondary-label-color);
    }
    .zen-recipient-toggle {
      align-self: flex-start; max-width: 100%; padding: 0; margin: 0; border: 0;
      display: inline-flex; align-items: center; gap: 4px;
      font-family: inherit; line-height: 1.5; background: transparent; cursor: pointer;
    }
    .zen-recipient-toggle:hover, .zen-recipient-toggle[aria-expanded="true"] { color: var(--zen-label-color); }
    .zen-disclosure { font-size: 10px; }
    .zen-recipient-toggle[aria-expanded="true"] .zen-disclosure { transform: rotate(180deg); }
    .zen-msg-trailing { flex: none; display: flex; align-items: center; gap: 9px; }
    .zen-date { white-space: nowrap; font-variant-numeric: tabular-nums; }
    .zen-has-file {
      fill: none; stroke: var(--zen-secondary-label-color); stroke-width: 1.6;
      stroke-linecap: round; width: 14px; height: 14px;
    }
    .zen-message-actions { display: inline-flex; align-items: center; gap: 2px; }
    details.zen-msg:not([open]) .zen-msg-header { min-height: 45px; border-radius: 7px; }
    details.zen-msg > summary:hover { background: rgba(127,127,127,0.06); }
    details.zen-msg:not([open]) .zen-avatar { width: 24px; height: 24px; font-size: 10px; }
    details.zen-msg:not([open]) .zen-msg-meta { flex-direction: row; align-items: center; gap: 14px; }
    details.zen-msg:not([open]) .zen-sender { flex: none; max-width: 50%; font-size: 13px; }
    details.zen-msg:not([open]) .zen-snippet { font-size: 13px; }
    details.zen-msg:not([open]) .zen-message-actions,
    .zen-msg[open] .zen-has-file, .zen-msg-latest .zen-has-file { display: none; }
    @media (max-width: 470px) {
      .zen-msg-trailing { flex-direction: column; align-items: flex-end; gap: 0; }
      details.zen-msg:not([open]) .zen-msg-trailing { flex-direction: row; gap: 4px; }
      details.zen-msg:not([open]) .zen-sender { max-width: 80%; }
    }
    .zen-pending-send {
      --zen-send-progress: 1;
      flex: none; align-self: flex-start;
      min-height: 30px; box-sizing: border-box; margin-top: -3px; padding: 3px 9px 3px 4px;
      display: inline-flex; align-items: center; gap: 7px;
      border: 1px solid var(--zen-separator-color); border-radius: 999px;
      color: var(--zen-secondary-label-color); background: rgba(127,127,127,0.065);
      font-size: 12px; font-weight: 600; line-height: 1; white-space: nowrap;
      cursor: default;
    }
    .zen-msg-latest .zen-pending-send { align-self: center; margin-top: 0; }
    .zen-pending-glyph {
      position: relative; width: 22px; height: 22px; flex: none;
      display: inline-flex; align-items: center; justify-content: center;
    }
    .zen-pending-ring {
      position: absolute; inset: 0; width: 22px; height: 22px;
      overflow: visible; transform: rotate(-90deg);
    }
    .zen-pending-ring circle {
      fill: none; stroke-width: 2; vector-effect: non-scaling-stroke;
    }
    .zen-pending-ring-track { stroke: var(--zen-separator-color); }
    .zen-pending-ring-progress {
      stroke: var(--zen-secondary-label-color); stroke-linecap: round;
      stroke-dasharray: 1; stroke-dashoffset: calc(1 - var(--zen-send-progress));
    }
    .zen-pending-count {
      position: relative; z-index: 1;
      color: var(--zen-secondary-label-color);
      font: 700 8px/1 ui-monospace, SFMono-Regular, Menlo, monospace;
      font-variant-numeric: tabular-nums;
    }
    .zen-pending-plane, .zen-pending-check {
      display: none; width: 14px; height: 14px;
      fill: none; stroke: currentColor; stroke-width: 1.7;
      stroke-linecap: round; stroke-linejoin: round;
    }
    .zen-pending-send[data-phase="scheduling"] .zen-pending-ring,
    .zen-pending-send[data-phase="scheduling"] .zen-pending-count,
    .zen-pending-send[data-phase="dispatching"] .zen-pending-ring,
    .zen-pending-send[data-phase="dispatching"] .zen-pending-count,
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-ring,
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-count { display: none; }
    .zen-pending-send[data-phase="scheduling"] .zen-pending-plane,
    .zen-pending-send[data-phase="dispatching"] .zen-pending-plane { display: block; }
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-check { display: block; }
    .zen-pending-send[data-phase="dispatching"] .zen-pending-plane {
      animation: zen-send-plane 160ms cubic-bezier(.16,1,.3,1) both;
    }
    .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-check {
      animation: zen-send-check 170ms cubic-bezier(.16,1,.3,1) both;
    }
    .zen-pending-undo {
      margin: 0 0 0 2px; padding: 3px 1px; border: 0;
      color: var(--zen-label-color); background: transparent;
      font: inherit; font-weight: 700; line-height: 1; cursor: pointer;
    }
    .zen-pending-undo:hover, .zen-pending-undo:focus-visible {
      text-decoration: underline; outline: none;
    }
    .zen-msg-pending.zen-msg-arrival {
      transform-origin: top right;
      animation: zen-msg-arrival 200ms cubic-bezier(.16,1,.3,1) both;
    }
    .zen-msg-pending.zen-msg-arrival > .zen-msg-header::after {
      content: ""; position: absolute; inset: 3px 0;
      border-radius: 10px; pointer-events: none;
      background: rgba(127,127,127,0.09);
      animation: zen-msg-wash 420ms ease-out both;
    }
    @keyframes zen-msg-arrival {
      from { opacity: .2; transform: translateY(10px) scale(.992); }
      to { opacity: 1; transform: translateY(0) scale(1); }
    }
    @keyframes zen-msg-wash {
      from { opacity: 1; }
      to { opacity: 0; }
    }
    @keyframes zen-send-plane {
      from { opacity: .45; transform: translate(-3px, 2px) scale(.86); }
      to { opacity: 1; transform: translate(0, 0) scale(1); }
    }
    @keyframes zen-send-check {
      from { opacity: .35; transform: scale(.72); }
      to { opacity: 1; transform: scale(1); }
    }
    @media (prefers-reduced-motion: reduce) {
      .zen-msg-pending.zen-msg-arrival {
        transform: none;
        animation: zen-msg-reduced-arrival 100ms ease-out both;
      }
      .zen-msg-pending.zen-msg-arrival > .zen-msg-header::after {
        animation: zen-msg-wash 100ms ease-out both;
      }
      .zen-pending-send[data-phase="dispatching"] .zen-pending-plane,
      .zen-pending-send[data-phase="awaiting-confirmation"] .zen-pending-check {
        animation: none;
      }
    }
    @keyframes zen-msg-reduced-arrival {
      from { opacity: .65; }
      to { opacity: 1; }
    }
    .zen-message-action {
      width: 28px; height: 28px; margin: 0; padding: 0; border: 0;
      display: inline-flex; align-items: center; justify-content: center;
      border-radius: 6px; font: inherit; font-size: 20px; line-height: 1;
      color: var(--zen-secondary-label-color); background: transparent; cursor: pointer;
    }
    .zen-message-action:hover, .zen-message-action:focus-visible {
      color: var(--zen-label-color); background: rgba(127,127,127,0.12); outline: none;
    }
    .zen-message-action svg {
      width: 18px; height: 18px; fill: none; stroke: currentColor;
      stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round;
    }
    .zen-message-menu-wrap { position: relative; display: inline-flex; }
    .zen-message-menu {
      position: absolute; z-index: 20; top: 26px; right: 0;
      min-width: 124px; box-sizing: border-box; padding: 5px;
      border: 1px solid var(--zen-separator-color); border-radius: 9px;
      background: var(--zen-email-bg);
      box-shadow: 0 8px 24px rgba(0,0,0,0.18);
    }
    .zen-message-menu button {
      width: 100%; padding: 7px 9px; border: 0; border-radius: 6px;
      display: block; box-sizing: border-box; text-align: left;
      color: var(--zen-label-color); background: transparent; font: inherit; font-size: 12px;
      cursor: pointer;
    }
    .zen-message-menu button:hover, .zen-message-menu button:focus-visible {
      background: rgba(127,127,127,0.12); outline: none;
    }
    .zen-envelope-details {
      margin: 0 12px 8px 59px; padding: 12px 16px;
      border: 1px solid var(--zen-separator-color); border-radius: 10px;
      color: var(--zen-label-color); background: rgba(127,127,127,0.06);
      font-size: 12px; line-height: 1.45;
    }
    .zen-envelope-row { display: grid; grid-template-columns: 54px minmax(0, 1fr); gap: 10px; }
    .zen-envelope-row + .zen-envelope-row { margin-top: 4px; }
    .zen-envelope-row dt {
      margin: 0; color: var(--zen-secondary-label-color); text-align: right; text-transform: lowercase;
    }
    .zen-envelope-row dd { min-width: 0; margin: 0; overflow-wrap: anywhere; }
    .zen-msg-attachments {
      display: flex; flex-wrap: wrap; align-items: center; gap: 6px;
      margin: 10px 12px 16px;
    }
    .zen-attachment-chip {
      max-width: min(320px, 100%);
      display: inline-flex; align-items: stretch;
      box-sizing: border-box; overflow: hidden;
      border: 1px solid var(--zen-separator-color); border-radius: 7px;
      color: var(--zen-label-color); background: rgba(127,127,127,0.055);
    }
    .zen-attachment-chip:hover, .zen-attachment-chip:focus-within {
      background: rgba(127,127,127,0.10);
    }
    .zen-attachment-open, .zen-attachment-save {
      margin: 0; border: 0; color: inherit; background: transparent;
      font: inherit; cursor: pointer;
    }
    .zen-attachment-open {
      min-width: 0; height: 50px; padding: 0 14px;
      display: inline-flex; align-items: center; gap: 6px;
    }
    .zen-file { min-width: 0; display: flex; flex-direction: column; gap: 2px; text-align: left; }
    .zen-file-size { font-size: 11px; color: var(--zen-secondary-label-color); }
    .zen-attachment-name {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      font-size: 12px;
    }
    .zen-attachment-open svg, .zen-attachment-save svg {
      flex: none; width: 15px; height: 15px;
      fill: none; stroke: currentColor; stroke-width: 1.65;
      stroke-linecap: round; stroke-linejoin: round;
      color: var(--zen-secondary-label-color);
    }
    .zen-attachment-save {
      flex: none; width: 36px; padding: 0;
      display: inline-flex; align-items: center; justify-content: center;
      border-left: 1px solid var(--zen-separator-color);
    }
    .zen-attachment-save:hover { background: rgba(127,127,127,0.10); }
    .zen-attachment-open:focus-visible, .zen-attachment-save:focus-visible {
      outline: 2px solid var(--zen-link-color); outline-offset: -2px;
    }
    .zen-inline-reply-slot {
      height: 0; box-sizing: border-box; margin: 0 12px;
      overflow: hidden; pointer-events: none;
    }
    .zen-inline-reply-slot.is-active {
      overflow: visible;
    }
    .zen-inline-reply-slot.has-draft {
      height: 42px !important; overflow: visible; pointer-events: auto;
    }
    .zen-inline-draft {
      display: none; width: 100%; height: 36px; box-sizing: border-box;
      margin: 0; padding: 0 8px; border: 0;
      align-items: center; gap: 5px; overflow: hidden;
      color: var(--zen-label-color); background: transparent;
      font: inherit; font-size: 12px; text-align: left; cursor: pointer;
      border-top: 1px solid var(--zen-separator-color);
    }
    .zen-inline-reply-slot.has-draft .zen-inline-draft { display: flex; }
    .zen-inline-draft:hover, .zen-inline-draft:focus-visible {
      background: rgba(127,127,127,0.08); outline: none;
    }
    .zen-inline-draft-title {
      flex: none; color: var(--zen-draft-color); font-weight: 700;
    }
    .zen-inline-draft-preview {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      color: var(--zen-secondary-label-color);
    }
    details.zen-msg:not([open]) .zen-msg-body { display: none; }
    details.zen-msg:not([open]) .zen-msg-attachments { display: none; }
    details.zen-msg:not([open]) .zen-inline-reply-slot { display: none; }
    details.zen-msg[open] .zen-msg-body,
    .zen-msg-latest .zen-msg-body { display: block; }
    details.zen-msg:not([open]) .zen-recipient-toggle,
    details.zen-msg:not([open]) .zen-envelope-details { display: none; }
    details.zen-msg[open] .zen-snippet,
    .zen-msg-latest .zen-snippet { display: none; }
    .zen-msg-frame {
      display: block;
      width: 100%;
      min-height: 72px;
      border: 0;
      background: transparent;
    }
    :root[data-zenmail-dark-mode="true"] .zen-msg-frame:not([data-zenmail-appearance-ready="true"]) {
      visibility: hidden;
    }
    .zen-msg:has(+ .history-group)::after { display: none; }
    .history-group { min-height: 38px; box-sizing: border-box; }
    .history-group > summary {
      display: flex; align-items: center; min-height: 38px; padding: 0 12px;
      box-sizing: border-box; list-style: none; cursor: pointer;
    }
    .history-group > summary::-webkit-details-marker { display: none; }
    .history-divider {
      flex: 1 1 0; height: 1px; background: var(--zen-separator-color);
    }
    .history-count-btn {
      display: inline-block; line-height: 26px;
      flex: 0 0 auto; margin: 0 12px;
      height: 26px; padding: 0 12px; border-radius: 999px;
      border: 1px solid var(--zen-separator-color);
      background: var(--zen-email-bg);
      color: var(--zen-secondary-label-color);
      font-size: 12px; font-weight: 500;
    }
    .history-disclosure:hover .history-count-btn { background: rgba(127,127,127,0.08); color: var(--zen-label-color); }
    .history-group:not([open]) .collapsed-history { display: none; }
    .history-group[open] .history-show, .history-group:not([open]) .history-hide { display: none; }
    """
}
