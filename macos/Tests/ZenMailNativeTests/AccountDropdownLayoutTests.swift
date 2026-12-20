// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Account Dropdown Layout Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@Test func accountDropdownOnlyScrollsWhenAccountRowsWouldOtherwiseDominateTheMenu() {
    // A one-account menu must hug its content instead of reserving an empty
    // scroll viewport. Scrolling is only useful once the bounded row budget is
    // genuinely exceeded.
    #expect(!AccountDropdownLayout.needsScrolling(accountCount: 0))
    #expect(!AccountDropdownLayout.needsScrolling(accountCount: 1))
    #expect(!AccountDropdownLayout.needsScrolling(accountCount: 5))
    #expect(AccountDropdownLayout.needsScrolling(accountCount: 6))
}
