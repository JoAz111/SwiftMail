// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Key Router Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@Test func listShortcutsMapToActions() {
    #expect(KeyRouter.action(KeyPress(chars: "j"), context: .list) == .selectNext)
    #expect(KeyRouter.action(KeyPress(chars: "k"), context: .list) == .selectPrevious)
    #expect(KeyRouter.action(KeyPress(chars: "e"), context: .list) == .archive)
    #expect(KeyRouter.action(KeyPress(chars: "u"), context: .list) == .markUnread)
    #expect(KeyRouter.action(KeyPress(chars: "s"), context: .list) == .toggleStarred)
    #expect(KeyRouter.action(KeyPress(chars: "s"), context: .reading) == .toggleStarred)
    #expect(KeyRouter.action(KeyPress(chars: "l"), context: .list) == .labels)
    #expect(KeyRouter.action(KeyPress(chars: "l"), context: .reading) == .labels)
    #expect(KeyRouter.action(KeyPress(chars: "c"), context: .list) == .compose)
    #expect(KeyRouter.action(KeyPress(chars: "z"), context: .list) == .zen)
    #expect(KeyRouter.action(KeyPress(chars: "k", command: true), context: .list) == .commandPalette)
    #expect(KeyRouter.action(KeyPress(chars: "s", command: true), context: .list) == .toggleSidebar)
    #expect(KeyRouter.action(KeyPress(chars: "", isReturn: true), context: .list) == .openSelected)
    #expect(KeyRouter.action(KeyPress(chars: "", isTab: true), context: .list) == .cycleCategory(1))
    #expect(KeyRouter.action(KeyPress(chars: "", isTab: true, shift: true), context: .reading) == .cycleCategory(-1))
    #expect(KeyRouter.action(KeyPress(chars: "", isTab: true, option: true), context: .list) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "", isTab: true, control: true), context: .list) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "]"), context: .list) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "["), context: .list) == nil)
}

@Test func mailboxPrefixMapsOnlySupportedNavigationDestinations() {
    #expect(KeyRouter.action(KeyPress(chars: "g"), context: .list) == .beginMailboxShortcut)
    #expect(KeyRouter.action(KeyPress(chars: "g"), context: .reading) == .beginMailboxShortcut)
    #expect(KeyRouter.action(KeyPress(chars: "g"), context: .zen) == .beginMailboxShortcut)
    #expect(KeyRouter.action(KeyPress(chars: "g"), context: .replyCard) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "g"), context: .textOverlay) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "g", isRepeat: true), context: .list) == nil)
    #expect(KeyRouter.supportsMailboxShortcuts(in: .reading))
    #expect(!KeyRouter.supportsMailboxShortcuts(in: .replyCard))
    #expect(!KeyRouter.supportsMailboxShortcuts(in: .settings))

    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "i")) == .selectMailbox(.inbox))
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "s")) == .selectMailbox(.starred))
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "d")) == .selectMailbox(.drafts))
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "t")) == .selectMailbox(.sent))
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "h")) == .selectMailbox(.snoozed))
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "a")) == .selectMailbox(.allMail))
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "!", shift: true)) == .selectMailbox(.spam))

    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "#", shift: true)) == nil)
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "i", command: true)) == nil)
    #expect(KeyRouter.mailboxAction(afterPrefix: KeyPress(chars: "d", isRepeat: true)) == nil)
    #expect(KeyRouter.consumesUnmappedMailboxKey(KeyPress(chars: "x")))
    #expect(!KeyRouter.consumesUnmappedMailboxKey(KeyPress(chars: "k", command: true)))
    #expect(!KeyRouter.consumesUnmappedMailboxKey(KeyPress(chars: "x", option: true)))
}

@Test func destructiveMailboxShortcutsAreStrictlyScopedAndNonRepeating() {
    #expect(KeyRouter.action(KeyPress(chars: "#"), context: .list) == .trash)
    #expect(KeyRouter.action(KeyPress(chars: "#"), context: .reading) == .trash)
    #expect(KeyRouter.action(KeyPress(chars: "!"), context: .reading) == .spam)
    #expect(KeyRouter.action(KeyPress(chars: "#", command: true), context: .list) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "#", isRepeat: true), context: .reading) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "!", isRepeat: true), context: .reading) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "d"), context: .list) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "!"), context: .replyCard) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "d"), context: .textOverlay) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "#"), context: .textOverlay) == nil)
}

@Test func readingZenAndTextOverlayContexts() {
    #expect(KeyRouter.action(KeyPress(chars: "", isReturn: true), context: .reading) == .replyAll)
    #expect(KeyRouter.action(KeyPress(chars: "", isEscape: true), context: .reading) == .back)
    #expect(KeyRouter.action(KeyPress(chars: "j"), context: .textOverlay) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "", isEscape: true), context: .textOverlay) == .closeOverlay)
    #expect(KeyRouter.action(KeyPress(chars: "e"), context: .zen) == .archive)
    #expect(KeyRouter.action(KeyPress(chars: "z"), context: .zen) == .closeOverlay)
}

@Test func readingArrowKeysNeverNavigateToAnotherThread() {
    #expect(KeyRouter.action(
        KeyPress(chars: "", isDown: true),
        context: .reading
    ) == .scrollReadingPane(.down))
    #expect(KeyRouter.action(
        KeyPress(chars: "", isUp: true),
        context: .reading
    ) == .scrollReadingPane(.up))
    #expect(KeyRouter.action(KeyPress(chars: "j"), context: .reading) == .selectNext)
    #expect(KeyRouter.action(KeyPress(chars: "k"), context: .reading) == .selectPrevious)
    #expect(KeyRouter.action(KeyPress(chars: "", isDown: true), context: .list) == .selectNext)
    #expect(KeyRouter.action(KeyPress(chars: "", isUp: true), context: .list) == .selectPrevious)
}

@Test func replyCardContextDoesNotTriggerReadingShortcuts() {
    #expect(KeyRouter.action(KeyPress(chars: "", isEscape: true), context: .replyCard) == .closeReplyCard)
    #expect(KeyRouter.action(KeyPress(chars: "f"), context: .replyCard) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "h"), context: .replyCard) == nil)
}

@Test func settingsShortcut() {
    #expect(KeyRouter.action(KeyPress(chars: ",", command: true), context: .list) == .toggleSettings)
    #expect(KeyRouter.action(KeyPress(chars: "", isEscape: true), context: .settings) == .toggleSettings)
}

@Test func controlDigitsSwitchAccountsOnlyOutsideTextEditingContexts() {
    for context: KeyContext in [.list, .reading, .zen, .settings] {
        #expect(KeyRouter.action(KeyPress(chars: "1", control: true), context: context) == .selectAccount(0))
        #expect(KeyRouter.action(KeyPress(chars: "9", control: true), context: context) == .selectAccount(8))
    }
    #expect(KeyRouter.action(KeyPress(chars: "1", control: true), context: .replyCard) == nil)
    #expect(KeyRouter.action(KeyPress(chars: "1", control: true), context: .textOverlay) == nil)
}

@Test func commandZTargetsPendingSendOutsideEditorsButPreservesNativeTextUndo() {
    let commandZ = KeyPress(chars: "z", command: true)
    #expect(KeyRouter.action(commandZ, context: .list) == .undoSend)
    #expect(KeyRouter.action(commandZ, context: .reading) == .undoSend)
    #expect(KeyRouter.action(commandZ, context: .zen) == .undoSend)
    #expect(KeyRouter.action(commandZ, context: .textOverlay) == nil)
    #expect(KeyRouter.action(commandZ, context: .replyCard) == nil)
}

@Test func commandKOpensThePaletteOutsideEditorsAndPreservesEditorKeyHandling() {
    let commandK = KeyPress(chars: "k", command: true)
    #expect(KeyRouter.action(commandK, context: .list) == .commandPalette)
    #expect(KeyRouter.action(commandK, context: .reading) == .commandPalette)
    #expect(KeyRouter.action(commandK, context: .replyCard) == nil)
    #expect(KeyRouter.action(commandK, context: .textOverlay) == nil)
}

@Test func commandPaletteRoutesOnlySelectionExecutionAndDismissalKeys() {
    #expect(KeyRouter.action(KeyPress(chars: "", isDown: true), context: .commandPalette) == .selectNext)
    #expect(KeyRouter.action(KeyPress(chars: "", isUp: true), context: .commandPalette) == .selectPrevious)
    #expect(KeyRouter.action(KeyPress(chars: "", isReturn: true), context: .commandPalette) == .openSelected)
    #expect(KeyRouter.action(KeyPress(chars: "", isEscape: true), context: .commandPalette) == .closeOverlay)
    #expect(KeyRouter.action(KeyPress(chars: "k", command: true), context: .commandPalette) == .closeOverlay)
    #expect(KeyRouter.action(KeyPress(chars: "e"), context: .commandPalette) == nil)
}

@Test func hiddenPrewarmedEditorCannotDisableMailboxShortcuts() {
    let navigation = KeyPress(chars: "j")
    let archive = KeyPress(chars: "e")
    let compose = KeyPress(chars: "c")

    #expect(!KeyRouter.defersToTextEditor(navigation, context: .list))
    #expect(!KeyRouter.defersToTextEditor(archive, context: .reading))
    #expect(!KeyRouter.defersToTextEditor(compose, context: .zen))
}

@Test func visibleEditorsKeepNativeTypingAndGlobalDismissalBehavior() {
    #expect(KeyRouter.defersToTextEditor(KeyPress(chars: "j"), context: .textOverlay))
    #expect(KeyRouter.defersToTextEditor(KeyPress(chars: "f"), context: .replyCard))
    #expect(KeyRouter.defersToTextEditor(KeyPress(chars: "x"), context: .settings))
    #expect(!KeyRouter.defersToTextEditor(
        KeyPress(chars: ",", command: true),
        context: .settings
    ))
    #expect(!KeyRouter.defersToTextEditor(
        KeyPress(chars: "", isEscape: true),
        context: .textOverlay
    ))
}
