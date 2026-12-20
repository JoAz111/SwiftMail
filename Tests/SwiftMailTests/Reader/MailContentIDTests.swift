// SPDX-License-Identifier: MIT

import MailFormats

import Testing
@testable import SwiftMail

@Suite struct MailContentIDTests {
    @Test(arguments: [nil, "", " \n "])
    func emptyIdentifiersNormalizeToNil(value: String?) {
        #expect(MailContentID.normalizedIdentifier(value) == nil)
    }

    @Test func identifierNormalizationHandlesPrefixEncodingAnglesAndCase() {
        #expect(MailContentID.normalizedIdentifier(" CID:%3CFoo%40Bar%3E ") == "foo@bar")
        #expect(MailContentID.normalizedIdentifier(" <Foo@Bar> ") == "foo@bar")
        #expect(MailContentID.normalizedIdentifier("CID:  <Foo@Bar>  ") == "foo@bar")
    }

    @Test func malformedPercentEncodingFallsBackToUndecodedInput() {
        #expect(MailContentID.normalizedIdentifier("cid:<bad%2>") == "bad%2")
    }

    @Test func referencesRequireAnActualCIDPrefix() {
        #expect(MailContentID.normalizedReference(" CiD:%3CFoo%40Bar%3E ") == "foo@bar")
        #expect(MailContentID.normalizedReference("foo@bar") == nil)
        #expect(MailContentID.normalizedReference("https:foo@bar") == nil)
    }

    @Test(arguments: ["https://example.test/a", "http://example.test/a", "data:image/png;base64,AAAA", "custom:logo"])
    func rendererLeavesNonCIDImageSourcesUntouched(source: String) {
        let html = #"<img src="\#(source)">"#
        #expect(MailCIDImageRewriter.rewrite(html, cidDataURIs: ["logo": "data:image/png;base64,BBBB"]) == html)
    }

    @Test func rendererUsesSharedCIDNormalization() {
        let rewritten = MailCIDImageRewriter.rewrite(
            #"<img src=" CID:%3CFoo%40Bar%3E ">"#,
            cidDataURIs: ["<foo@bar>": "data:image/png;base64,BBBB"]
        )
        #expect(rewritten.contains("data:image/png;base64,BBBB"))
    }
}
