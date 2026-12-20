// SPDX-License-Identifier: MIT

// Gives the interactive tutorial exclusive, step-aware keyboard routing while allowing
// system command chords and focused editors to keep their native behavior. It returns
// intent only; `ContentView` owns all navigation and presentation side effects.

import Foundation

/// What the tutorial should do in response to one keypress. Pure data —
/// ContentView performs the effects. Mirrors the Svelte TutorialOverlay
/// keydown handler: only the current step's expected key does anything,
/// everything else is swallowed so the real app never sees it.
enum TutorialKeyAction: Equatable {
    case navigateDown, navigateUp, archive, openReply, requestReplyAll
    case openSnoozePicker, openCompose, enterZen
    case closeSnoozePicker      // Esc while the snooze picker is open
    case closeEditor            // Esc with reply card / compose open on a non-close step
    case completeCloseReplyStep // Esc on close-reply / close-reply-all: advances the flow
    case finishTutorial         // Esc on done, or Esc anywhere else (= skip)
    case swallow                // consumed, no effect (wrong key for the step)
    case passthrough            // let the event reach the focused control
}

enum TutorialKeyRouter {
    static func action(
        for p: KeyPress,
        step: TutorialStepID,
        isTextEditing: Bool,
        isFlashing: Bool,
        snoozePickerOpen: Bool,
        editorOpen: Bool
    ) -> TutorialKeyAction {
        // Command chords belong to the system/menus/editor, not to the
        // tutorial's single-key step matching. KeyPress.chars ignores
        // modifiers, so without this a chord like Cmd+C at the compose step
        // would misfire as the bare "c" (openCompose), and Cmd+Q/Cmd+W would
        // be swallowed instead of reaching the app menu.
        if p.command { return .passthrough }
        if snoozePickerOpen {
            // The picker owns its own keys; we only intercept Esc so it
            // can't fall through to "skip tutorial".
            return p.isEscape ? .closeSnoozePicker : .passthrough
        }
        if p.isEscape {
            switch step {
            case .closeReply, .closeReplyAll: return .completeCloseReplyStep
            case .done: return .finishTutorial
            default: return editorOpen ? .closeEditor : .finishTutorial
            }
        }
        // The compose/reply body is a WKWebView-backed RichHTMLEditor, which
        // is invisible to isTextEditing (it only checks NSText/NSTextView).
        // Without this, every keystroke and Cmd+Enter on these steps falls
        // through to the step switch below, matches nothing, and is
        // swallowed — the user can't type or send. The open editor owns
        // input on these steps; Esc is handled above and keeps its own
        // semantics (closeEditor), unaffected by this check.
        if editorOpen, step == .sendReply || step == .sendCompose { return .passthrough }
        if isTextEditing { return .passthrough }
        if isFlashing { return .swallow }
        switch step {
        case .navDown where p.chars == "j": return .navigateDown
        case .navUp where p.chars == "k": return .navigateUp
        case .archive where p.chars == "e": return .archive
        case .reply where p.chars == "r": return .openReply
        case .replyAll where p.isReturn: return .requestReplyAll
        case .snooze where p.chars == "h": return .openSnoozePicker
        case .compose where p.chars == "c": return .openCompose
        case .zenMode where p.chars == "z": return .enterZen
        default: return .swallow
        }
    }
}
