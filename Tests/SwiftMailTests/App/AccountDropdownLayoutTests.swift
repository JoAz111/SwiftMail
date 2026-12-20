// SPDX-License-Identifier: MIT

import Testing
@testable import SwiftMail

@Test func accountDropdownOnlyScrollsWhenAccountRowsWouldOtherwiseDominateTheMenu() {
    // A one-account menu must hug its content instead of reserving an empty
    // scroll viewport. Scrolling is only useful once the bounded row budget is
    // genuinely exceeded.
    #expect(!AccountDropdownLayout.needsScrolling(accountCount: 0))
    #expect(!AccountDropdownLayout.needsScrolling(accountCount: 1))
    #expect(!AccountDropdownLayout.needsScrolling(accountCount: 5))
    #expect(AccountDropdownLayout.needsScrolling(accountCount: 6))
}
