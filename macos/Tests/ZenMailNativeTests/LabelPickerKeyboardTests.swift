// SPDX-License-Identifier: MIT

import Testing
@testable import ZenMailNative

@Test("Arrow keys navigate labels even while the search field owns AppKit focus")
func labelPickerArrowCommandsAreHandledBeforeTheFieldBeeps() {
    #expect(
        LabelPickerKeyboardCommand.command(for: KeyPress(chars: "", isUp: true))
            == .selectPrevious
    )
    #expect(
        LabelPickerKeyboardCommand.command(for: KeyPress(chars: "", isDown: true))
            == .selectNext
    )
}

@Test("Command-N creates a label without stealing ordinary search typing")
func labelPickerNewLabelShortcutIsScopedAndModified() {
    #expect(
        LabelPickerKeyboardCommand.command(for: KeyPress(chars: "n", command: true))
            == .beginCreatingLabel
    )
    #expect(LabelPickerKeyboardCommand.command(for: KeyPress(chars: "n")) == nil)
    #expect(
        LabelPickerKeyboardCommand.command(
            for: KeyPress(chars: "n", command: true, isRepeat: true)
        ) == nil
    )
}
