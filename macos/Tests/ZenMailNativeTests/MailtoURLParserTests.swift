// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mailto URL Parser Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func mailtoParsesRecipientsSubjectAndEscapedPlainTextBody() throws {
    let url = try #require(URL(string:
        "mailto:ada@example.com,grace@example.com?cc=team%40example.com&subject=Roadmap%20%26%20next&body=Hello%0A%3Cscript%3E"
    ))

    let prefill = try #require(MailtoURLParser.parse(url))

    #expect(prefill.to == ["ada@example.com", "grace@example.com"])
    #expect(prefill.cc == ["team@example.com"])
    #expect(prefill.subject == "Roadmap & next")
    #expect(prefill.bodyHTML == "<pre>Hello\n&lt;script&gt;</pre>")
}

@Test func mailtoMergesRepeatedToAndCcFieldsWithStableCaseInsensitiveDedupe() throws {
    let url = try #require(URL(string:
        "mailto:Ada@example.com?to=grace%40example.com&to=ADA%40example.com&cc=team%40example.com&cc=TEAM%40example.com"
    ))

    let prefill = try #require(MailtoURLParser.parse(url))

    #expect(prefill.to == ["Ada@example.com", "grace@example.com"])
    #expect(prefill.cc == ["team@example.com"])
}

@Test func malformedOrUnsafeMailtoFailsClosed() {
    #expect(MailtoURLParser.parse(URL(string: "https://example.com")!) == nil)
    #expect(MailtoURLParser.parse(URL(string: "mailto:not-an-email")!) == nil)
    #expect(MailtoURLParser.parse(URL(string: "mailto:a@example.com?subject=ok%0ABcc%3Aevil%40example.com")!) == nil)
    #expect(MailtoURLParser.parse(URL(string: "mailto:?body=missing-recipient")!) == nil)
}
