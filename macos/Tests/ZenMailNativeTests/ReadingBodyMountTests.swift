// SPDX-License-Identifier: MIT
//
// This file contains executable tests for keeping the reading-pane body web view mounted across thread switches. Between threads the pane has no document yet; the representable must stay mounted (no dismantle/remount of the shared WKWebView), keep its previous height until the next document measures, and never let the previous thread's pixels or late callbacks leak under the new subject.

import CoreGraphics
import Foundation
import Testing
@testable import ZenMailNative

@Suite("Reading body stays mounted across thread switches")
@MainActor
struct ReadingBodyMountTests {
    @Test func missingDocumentSuspendsInsteadOfLoadingAndUnchangedInputsDoNothing() {
        let document = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Next</p>")

        #expect(EmailBodyWebView.presentationUpdate(changed: true, next: nil) == .suspend)
        #expect(EmailBodyWebView.presentationUpdate(changed: true, next: document) == .load(document))
        #expect(EmailBodyWebView.presentationUpdate(changed: false, next: document) == .none)
        #expect(EmailBodyWebView.presentationUpdate(changed: false, next: nil) == .none)
    }

    /// The body keeps the previous thread's height (masked) until the next
    /// document reports its own. A late measurement from the previous
    /// document must not resize the slot, and there is no reset to 120.
    @Test func heightIsKeptUntilTheNextDocumentMeasures() {
        let previous = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Previous</p>")
        let next = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Next</p>")
        let previousLocation = previous.entryURL.absoluteString

        #expect(EmailBodyWebView.measuredHeight(
            location: previousLocation, height: 900, document: nil, current: 640
        ) == nil)
        #expect(EmailBodyWebView.measuredHeight(
            location: previousLocation, height: 900, document: next, current: 640
        ) == nil)
        #expect(EmailBodyWebView.measuredHeight(
            location: next.entryURL.absoluteString, height: 300.2, document: next, current: 640
        ) == 301)
        #expect(EmailBodyWebView.measuredHeight(
            location: next.entryURL.absoluteString, height: 40, document: next, current: 640
        ) == 120)
        #expect(EmailBodyWebView.measuredHeight(
            location: next.entryURL.absoluteString, height: 640.5, document: next, current: 640
        ) == nil)
    }

    /// While the next thread's document is being built the mounted web view
    /// still holds the previous email. Suspending covers those pixels and
    /// abandons the previous request so a late commit cannot reveal it.
    @Test func suspendingMasksPreviousPixelsAndAbandonsItsRequest() async {
        let warmer = WebKitWarmer.makeTestWarmer { nil }
        let previous = EmailHTMLDocument.makeRendered(bodyHTML: "<p>Previous</p>")
        warmer.loadEmail(previous)
        for _ in 0..<40 {
            if warmer.debugActiveNavigation(for: .reading) != nil { break }
            await Task.yield()
        }
        warmer.emailWebView.revealContent()

        warmer.suspendPresentation(for: .reading)

        #expect(warmer.emailWebView.isContentMasked)
        #expect(warmer.debugRequestedEmailHTML(for: .reading) == nil)
        #expect(warmer.debugPendingEmailHTML(for: .reading) == nil)
        #expect(warmer.debugActiveNavigation(for: .reading) == nil)

        // Returning to the same thread must load again rather than dedupe
        // against the abandoned request and stay masked forever.
        warmer.loadEmail(previous)
        #expect(warmer.debugRequestedEmailHTML(for: .reading) == previous.parentHTML)
    }
}
