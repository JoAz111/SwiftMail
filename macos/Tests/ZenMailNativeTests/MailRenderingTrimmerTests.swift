// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Rendering Trimmer Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@Test func trimmerSplitsAtGmailQuoteAndKeepsVisibleHTML() {
    let result = MailContentTrimmer.trim("""
    <p>Yes, ship it.</p><div class="gmail_quote"><p>old mail</p></div>
    """)

    #expect(result.visibleHTML.contains("Yes, ship it."))
    #expect(!result.visibleHTML.contains("old mail"))
    #expect(result.collapsedHTML?.contains("gmail_quote") == true)
}

@Test func trimmerIncludesWroteLineWithFollowingBlockquoteInCollapsedHTML() {
    let result = MailContentTrimmer.trim("""
    <p>Thanks.</p><div>On Jul 6, Ada wrote:</div><blockquote type="cite"><p>quoted</p></blockquote>
    """)

    #expect(result.visibleHTML.contains("Thanks."))
    #expect(!result.visibleHTML.contains("Ada wrote"))
    #expect(result.collapsedHTML?.contains("Ada wrote") == true)
    #expect(result.collapsedHTML?.contains("blockquote") == true)
}

@Test func trimmerTreatsSignatureDelimiterAsCollapsedBoundary() {
    let result = MailContentTrimmer.trim("<p>Regards</p><br>-- <br><p>Ada</p>")

    #expect(result.visibleHTML.contains("Regards"))
    #expect(!result.visibleHTML.contains("Ada"))
    #expect(result.collapsedHTML?.contains("--") == true)
}

@Test func trimmerLeavesUnquotedMailUncollapsed() {
    let result = MailContentTrimmer.trim("<p>No history here.</p>")

    #expect(result.visibleHTML == "<p>No history here.</p>")
    #expect(result.collapsedHTML == nil)
}

@Test func trimmerBalancesProviderWrappersOnBothSidesOfTheCollapsedBoundary() throws {
    let result = MailContentTrimmer.trim("""
    <div dir="ltr"><p>Current reply</p><div class="gmail_quote"><p>Older reply</p></div></div>
    """)
    let collapsed = try #require(result.collapsedHTML)

    // Gmail commonly nests its quote inside the current reply's outer div.
    // Both fragments must remain independently valid when the quote is moved
    // into a native disclosure element.
    #expect(result.visibleHTML.components(separatedBy: "<div").count == result.visibleHTML.components(separatedBy: "</div>").count)
    #expect(collapsed.components(separatedBy: "<div").count == collapsed.components(separatedBy: "</div>").count)
}
