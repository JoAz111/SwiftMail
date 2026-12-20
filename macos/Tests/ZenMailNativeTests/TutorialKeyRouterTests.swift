// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Tutorial Key Router Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

private func route(
    _ p: KeyPress, step: TutorialStepID,
    editing: Bool = false, flashing: Bool = false,
    snoozeOpen: Bool = false, editorOpen: Bool = false
) -> TutorialKeyAction {
    TutorialKeyRouter.action(
        for: p, step: step, isTextEditing: editing, isFlashing: flashing,
        snoozePickerOpen: snoozeOpen, editorOpen: editorOpen)
}

@Test func expectedKeyPerStepMapsToItsAction() {
    #expect(route(KeyPress(chars: "j"), step: .navDown) == .navigateDown)
    #expect(route(KeyPress(chars: "k"), step: .navUp) == .navigateUp)
    #expect(route(KeyPress(chars: "e"), step: .archive) == .archive)
    #expect(route(KeyPress(chars: "r"), step: .reply) == .openReply)
    #expect(route(KeyPress(chars: "", isReturn: true), step: .replyAll) == .requestReplyAll)
    #expect(route(KeyPress(chars: "h"), step: .snooze) == .openSnoozePicker)
    #expect(route(KeyPress(chars: "c"), step: .compose) == .openCompose)
    #expect(route(KeyPress(chars: "z"), step: .zenMode) == .enterZen)
}

@Test func wrongKeysAreSwallowedNotPassedToTheApp() {
    // C during nav-down must NOT reach the main KeyRouter (no real compose).
    #expect(route(KeyPress(chars: "c"), step: .navDown) == .swallow)
    #expect(route(KeyPress(chars: "j"), step: .archive) == .swallow)
    #expect(route(KeyPress(chars: "e"), step: .snooze) == .swallow)
}

@Test func inputDuringFlashIsIgnored() {
    // Double-tapping J during the green flash advanced selection twice.
    #expect(route(KeyPress(chars: "j"), step: .navDown, flashing: true) == .swallow)
}

@Test func typingPassesThroughToTextFields() {
    #expect(route(KeyPress(chars: "a"), step: .sendReply, editing: true) == .passthrough)
    #expect(route(KeyPress(chars: "a"), step: .sendCompose, editing: true) == .passthrough)
}

@Test func escapeClosesTheSnoozePickerOnly() {
    #expect(route(KeyPress(chars: "", isEscape: true), step: .snooze, snoozeOpen: true) == .closeSnoozePicker)
}

@Test func nonEscapeKeysPassThroughWhileSnoozePickerIsOpen() {
    // The picker owns its own keyboard interaction.
    #expect(route(KeyPress(chars: "1"), step: .snooze, snoozeOpen: true) == .passthrough)
}

@Test func escapeOnCloseStepsAdvancesTheFlow() {
    #expect(route(KeyPress(chars: "", isEscape: true), step: .closeReply, editing: true, editorOpen: true) == .completeCloseReplyStep)
    #expect(route(KeyPress(chars: "", isEscape: true), step: .closeReplyAll, editorOpen: true) == .completeCloseReplyStep)
}

@Test func escapeWithAnOpenEditorClosesItWithoutExitingTheTutorial() {
    // Bailing out of typing a reply must not tear down the whole tutorial.
    #expect(route(KeyPress(chars: "", isEscape: true), step: .sendReply, editing: true, editorOpen: true) == .closeEditor)
    #expect(route(KeyPress(chars: "", isEscape: true), step: .sendCompose, editorOpen: true) == .closeEditor)
}

@Test func nonEscapeKeysPassThroughToTheWKWebViewEditorOnSendSteps() {
    // The compose/reply body is a WKWebView-backed RichHTMLEditor, invisible
    // to the NSText/NSTextView firstResponder check (isTextEditing). Without
    // this, every keystroke and Cmd+Enter on .sendCompose/.sendReply falls
    // through to the step switch, matches nothing, and is swallowed — the
    // user can't type or send.
    #expect(route(KeyPress(chars: "x"), step: .sendCompose, editorOpen: true) == .passthrough)
    #expect(route(KeyPress(chars: "\r", isReturn: true, command: true), step: .sendCompose, editorOpen: true) == .passthrough)
    #expect(route(KeyPress(chars: "x"), step: .sendReply, editorOpen: true) == .passthrough)
    #expect(route(KeyPress(chars: "\r", isReturn: true, command: true), step: .sendReply, editorOpen: true) == .passthrough)
    // Esc on those steps still closes the editor rather than passing through.
    #expect(route(KeyPress(chars: "", isEscape: true), step: .sendCompose, editorOpen: true) == .closeEditor)
    #expect(route(KeyPress(chars: "", isEscape: true), step: .sendReply, editorOpen: true) == .closeEditor)
}

@Test func escapeOnDoneFinishesAndEscapeElsewhereSkips() {
    #expect(route(KeyPress(chars: "", isEscape: true), step: .done) == .finishTutorial)
    #expect(route(KeyPress(chars: "", isEscape: true), step: .navDown) == .finishTutorial)
}

@Test func commandChordsAlwaysPassThroughRegardlessOfStep() {
    // Command chords belong to the system/menus/editor, never to the
    // tutorial's single-key step matching. Without this, Cmd+Q/Cmd+W are
    // swallowed mid-tutorial, and Cmd+C at the compose step misfires as if
    // the user pressed the bare "c" (openCompose) instead of reaching the
    // system Copy command.
    #expect(route(KeyPress(chars: "q", command: true), step: .navDown) == .passthrough)
    #expect(route(KeyPress(chars: "c", command: true), step: .compose) == .passthrough)
}
