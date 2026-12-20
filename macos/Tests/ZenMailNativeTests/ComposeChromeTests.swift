// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Compose Chrome Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import InfomaniakRichHTMLEditor
import Testing
@testable import ZenMailNative

@MainActor
@Test func composeEditorCannotPaintOutsideItsAssignedLayoutSlot() {
    let editorSurface = NSView()
    let webSurface = NSView()
    editorSurface.addSubview(webSurface)

    // The compose editor stays mounted while hidden so reopening is instant.
    // AppKit does not clip subviews by default, which lets a stale WebKit
    // frame paint through the Subject divider during an asynchronous relayout.
    ComposeChrome.containEditorSurface(editorSurface, webSurface: webSurface)

    #expect(editorSurface.clipsToBounds)
    #expect(webSurface.clipsToBounds)
}

@Test func composeEditorKeepsTheFirstLineClearOfItsClippedTopEdge() {
    // The editor is intentionally clipped to stop stale WebKit frames painting
    // over adjacent chrome. A small internal inset keeps the first glyph and
    // caret clear of that clip even during a fractional WebKit relayout.
    #expect(ComposeChrome.editorCSS.contains("padding-top: 2px"))
    #expect(ComposeChrome.editorCSS.contains("scroll-padding-top: 2px"))
}

@Test func normalizedURLDefaultsToHTTPSAndRejectsEmpty() {
    #expect(ComposeChrome.normalizedURL(from: "example.com")?.absoluteString == "https://example.com")
    #expect(ComposeChrome.normalizedURL(from: "http://example.com")?.absoluteString == "http://example.com")
    #expect(ComposeChrome.normalizedURL(from: "   ") == nil)
    #expect(ComposeChrome.normalizedURL(from: "") == nil)
}

@Test func composeEditorUsesSpareHeightWithoutGrowingPastTheScrollableCanvas() {
    // At a cramped height the body remains usable; larger windows give it
    // room, but optional fields still retain scroll space above the footer.
    #expect(ComposeChrome.adaptiveEditorHeight(for: 500) == 240)
    #expect(ComposeChrome.adaptiveEditorHeight(for: 680) == 315)
    #expect(ComposeChrome.adaptiveEditorHeight(for: 1_200) == 620)
}

@Test func composeKeepsAutomaticCorrectionsWithoutTheCrashingCompletionPanel() {
    // WebKit's prediction/completion UI is independent from spelling and
    // autocorrection. macOS 27 can abort when its remote completion list and
    // correction subpanel overlap, so suppress only predictions—not fixes.
    #expect(ComposeChrome.editorSpellCheckEnabled)
    #expect(ComposeChrome.editorAutoCorrectEnabled)
    #expect(ComposeChrome.editorInputPolicyScript.contains("writingsuggestions', 'false"))
    #expect(ComposeChrome.editorInputPolicyScript.contains("autocorrect', 'on"))
    #expect(ComposeChrome.editorInputPolicyScript.contains("spellcheck', 'true"))
}

@Test func recipientAutocompleteRejectsResultsForStaleTextOrFocus() {
    let request = RecipientAutocompleteRequest(text: "amy@example.com, jo")

    #expect(request.token == "jo")
    #expect(request.isCurrent(text: "amy@example.com, jo", isFocused: true))
    #expect(!request.isCurrent(text: "amy@example.com, john", isFocused: true))
    #expect(!request.isCurrent(text: "amy@example.com, jo", isFocused: false))
}

@Test func composeInitialContentAppendsOnlyTheSignature() {
    let content = ComposeChrome.composeInitialContent(
        signatureHTML: "<p>Jane Doe</p>"
    )
    #expect(content == "<p><br></p><div>-- </div><p>Jane Doe</p>")
}

@Test func composeInitialContentPlacesForwardedBodyBeforeSignature() {
    let content = ComposeChrome.composeInitialContent(
        bodyHTML: "<blockquote>fwd</blockquote>",
        signatureHTML: "<p>Sig</p>"
    )
    #expect(content == "<p><br></p><blockquote>fwd</blockquote><div>-- </div><p>Sig</p>")
}

@Test func composeInitialContentOmitsEmptyPieces() {
    #expect(ComposeChrome.composeInitialContent(signatureHTML: "") == "<p><br></p>")
    // Signature only.
    #expect(ComposeChrome.composeInitialContent(signatureHTML: "<p>Sig</p>")
        == "<p><br></p><div>-- </div><p>Sig</p>")
}

@Test func identitySwitchReplacesOnlyAnUnmodifiedInjectedSignatureFooter() {
    let oldFooter = ComposeChrome.signatureFooter(signatureHTML: "<p>Old</p>")
    let newFooter = ComposeChrome.signatureFooter(signatureHTML: "<p>New</p>")
    let typedAboveSignature = "<p>Typed</p>" + oldFooter
    let editedSignature = "<p>Typed</p><div>-- </div><p>Edited</p>"

    #expect(
        ComposeChrome.replacingSignatureFooter(
            in: typedAboveSignature,
            injectedFooter: oldFooter,
            replacementFooter: newFooter
        ) == "<p>Typed</p>" + newFooter
    )
    #expect(
        ComposeChrome.replacingSignatureFooter(
            in: editedSignature,
            injectedFooter: oldFooter,
            replacementFooter: newFooter
        ) == nil
    )
}

@Test func editorFocusReadinessHandlesEveryEventOrderingWithoutPolling() {
    var requestFirst = ComposeEditorFocusReadiness()
    let requestBeforeReadiness = requestFirst.requestFocus()
    let attachedCold = requestFirst.attach(editorLoaded: false, windowIsKey: false)
    let loadedBeforeKeyWindow = requestFirst.editorDidLoad(windowIsKey: false)
    let keyWindowAfterLoad = requestFirst.windowDidBecomeKey()
    #expect(!requestBeforeReadiness)
    #expect(!attachedCold)
    #expect(!loadedBeforeKeyWindow)
    #expect(keyWindowAfterLoad)

    var readinessFirst = ComposeEditorFocusReadiness()
    let readyWithoutRequest = readinessFirst.attach(editorLoaded: true, windowIsKey: true)
    let requestAfterReadiness = readinessFirst.requestFocus()
    #expect(!readyWithoutRequest)
    #expect(requestAfterReadiness)
    readinessFirst.completeFocus()
    let keyWindowAfterCompletion = readinessFirst.windowDidBecomeKey()
    #expect(!keyWindowAfterCompletion)

    var cancelled = ComposeEditorFocusReadiness()
    let pendingBeforeCancel = cancelled.requestFocus()
    #expect(!pendingBeforeCancel)
    cancelled.cancel()
    let readyAfterCancel = cancelled.attach(editorLoaded: true, windowIsKey: true)
    #expect(!readyAfterCancel)
}

@Test func composeFocusUsesTheWebSurfaceWithOneBoundedPresentationRetry() throws {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let source = try String(
        contentsOf: testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/ComposeChrome.swift"),
        encoding: .utf8
    )

    #expect(source.contains("func editorDidLoad("))
    #expect(source.contains("NSWindow.didBecomeKeyNotification"))
    #expect(source.contains("window.makeFirstResponder(editor.webView)"))
    #expect(source.contains("ComposeEditorFocus.ownsFirstResponder("))
    #expect(!source.contains("window.makeFirstResponder(editor)"))
    #expect(source.contains("Task.sleep(for: .milliseconds(16))"))
    #expect(!source.contains("for _ in 0..<250"))
    #expect(!source.contains("Task.sleep(for: .milliseconds(20))"))
}

@MainActor
@Test func appKitFocusInvokesTheAcceptingEditorWrapper() {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    let editor = TrackingEditorResponder(frame: window.contentView!.bounds)
    window.contentView = editor

    #expect(ComposeEditorFocus.restoreEditing(editor))
    #expect(window.firstResponder === editor)
    #expect(editor.becomeFirstResponderCalls == 1)
}

@MainActor
@Test func editorFocusOwnershipIncludesNestedWebContentResponders() {
    let webSurface = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    let contentResponder = TrackingEditorResponder(frame: webSurface.bounds)
    webSurface.addSubview(contentResponder)

    #expect(ComposeEditorFocus.ownsFirstResponder(contentResponder, inside: webSurface))
    #expect(ComposeEditorFocus.ownsFirstResponder(webSurface, inside: webSurface))
    #expect(!ComposeEditorFocus.ownsFirstResponder(NSView(), inside: webSurface))
}

@MainActor
private final class TrackingEditorResponder: NSView {
    private(set) var becomeFirstResponderCalls = 0

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        becomeFirstResponderCalls += 1
        return true
    }
}

/// The compose editor stays mounted at opacity 0 to keep WebKit warm, but an
/// opacity-0 WKWebView is still "visible" to WebKit, so its page keeps timers,
/// animation frames, and painting alive. Closing compose must hide the web view;
/// opening must unhide it before any focus attempt.
@MainActor
@Suite("Compose editor WebKit visibility")
struct ComposeEditorVisibilityTests {
    @Test func closedComposeHidesTheEditorWebViewAndOpeningShowsIt() {
        let editor = RichHTMLEditorView()
        #expect(!editor.webView.isHidden)

        ComposeChrome.applyEditorVisibility(to: editor, composeOpen: false)
        #expect(editor.webView.isHidden)
        // Idempotent across repeated overlay changes while closed.
        ComposeChrome.applyEditorVisibility(to: editor, composeOpen: false)
        #expect(editor.webView.isHidden)

        ComposeChrome.applyEditorVisibility(to: editor, composeOpen: true)
        #expect(!editor.webView.isHidden)
        #expect(!editor.webView.isHiddenOrHasHiddenAncestor)
    }

    @Test func missingEditorIsANoOp() {
        ComposeChrome.applyEditorVisibility(to: nil, composeOpen: false)
    }

    /// AppKit hands a hidden first responder's focus to its next valid key
    /// view, which could be a mail-surface control. Hiding must resign instead.
    @Test func hidingAFocusedEditorResignsFocusRatherThanPassingItOn() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let content = try #require(window.contentView)
        let editor = RichHTMLEditorView()
        let neighbor = NSTextField(frame: NSRect(x: 0, y: 240, width: 200, height: 24))
        content.addSubview(editor)
        content.addSubview(neighbor)
        editor.webView.nextKeyView = neighbor
        #expect(window.makeFirstResponder(editor.webView))

        ComposeChrome.applyEditorVisibility(to: editor, composeOpen: false)

        #expect(editor.webView.isHidden)
        #expect(!ComposeEditorFocus.ownsFirstResponder(window.firstResponder, inside: neighbor))
        #expect(!ComposeEditorFocus.ownsFirstResponder(window.firstResponder, inside: editor.webView))
    }
}

/// Autocomplete used to clear its list on every keystroke, then wait out the
/// 150 ms debounce plus the lookup, so the dropdown blinked shut while the
/// user was still typing a name it already showed.
@Suite("Recipient suggestions between keystrokes")
struct RecipientSuggestionRetentionTests {
    private let joe = Contact(email: "joe@example.com", name: "Joe Park")
    private let john = Contact(email: "john@example.com", name: "John Doe")
    private let ann = Contact(email: "ann@corp.example", name: "Annie Joels")

    @Test func narrowingTokenKeepsTheSuggestionsThatStillMatch() {
        #expect(RecipientSuggestionFilter.retained([joe, john, ann], matching: "joe") == [joe, ann])
        #expect(RecipientSuggestionFilter.retained([joe, john], matching: "JOH") == [john])
    }

    @Test func matchesNameOrEmailLikeTheContactIndex() {
        #expect(RecipientSuggestionFilter.retained([ann], matching: "corp") == [ann])
        #expect(RecipientSuggestionFilter.retained([ann], matching: "annie") == [ann])
        #expect(RecipientSuggestionFilter.retained([Contact(email: "x@y.z", name: nil)], matching: "zz").isEmpty)
    }

    @Test func tokensTooShortToQueryShowNothing() {
        // MailStore.contactSuggestions returns [] below two characters.
        #expect(RecipientSuggestionFilter.retained([joe], matching: "j").isEmpty)
        #expect(RecipientSuggestionFilter.retained([joe], matching: "").isEmpty)
    }
}
