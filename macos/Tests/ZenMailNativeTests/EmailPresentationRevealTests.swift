// SPDX-License-Identifier: MIT
//
// This file contains executable tests for when a reused email web view lifts its privacy mask. Revealing on navigation commit showed the thread shell before the latest message's frame had loaded (and, in dark mode, while that frame was still hidden pending its appearance policy), then the body grew in a second pass. The mask must lift when the latest frame is ready, carrying that frame's height, with a short fallback so a stuck frame never leaves the pane blank.

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ZenMailNative

@Suite("Email presentation reveal gate")
struct EmailPresentationRevealGateTests {
    typealias Gate = EmailPresentationRevealGate

    @Test func framedCommitWaitsThenRevealsOnceWithTheReadyFrameHeight() {
        var gate = Gate()

        #expect(gate.committed(location: "a", awaitsLatestFrame: true) == .wait)
        #expect(gate.awaitingLocation == "a")

        let reveal = Gate.Reveal(location: "a", trigger: .latestFrameReady, height: 812)
        #expect(gate.latestFrameReady(location: "a", height: 812) == .reveal(reveal))
        #expect(gate.lastReveal == reveal)

        // didFinish / reconciliation settle the same document again, and the
        // frame can report again after a resize: none of it re-reveals.
        #expect(gate.latestFrameReady(location: "a", height: 900) == .ignore)
        #expect(gate.committed(location: "a", awaitsLatestFrame: true) == .ignore)
        #expect(gate.timedOut(location: "a") == .ignore)
    }

    @Test func repeatedCommitWhileWaitingDoesNotRestartTheWait() {
        var gate = Gate()
        #expect(gate.committed(location: "a", awaitsLatestFrame: true) == .wait)

        #expect(gate.committed(location: "a", awaitsLatestFrame: true) == .ignore)
        #expect(gate.awaitingLocation == "a")
    }

    @Test func documentWithoutFramesRevealsAtCommit() {
        var gate = Gate()

        #expect(
            gate.committed(location: "single", awaitsLatestFrame: false)
                == .reveal(.init(location: "single", trigger: .immediate, height: nil))
        )
        #expect(gate.awaitingLocation == nil)
    }

    @Test func fallbackTimeoutRevealsAStuckFrame() {
        var gate = Gate()
        _ = gate.committed(location: "a", awaitsLatestFrame: true)

        #expect(
            gate.timedOut(location: "a")
                == .reveal(.init(location: "a", trigger: .timeout, height: nil))
        )
        // The frame arriving late only resizes through the normal height path.
        #expect(gate.latestFrameReady(location: "a", height: 400) == .ignore)
        #expect(Gate.fallbackDelay == .milliseconds(50))
    }

    @Test func staleLocationsAreIgnoredWhileTheCurrentDocumentWaits() {
        var gate = Gate()
        _ = gate.committed(location: "current", awaitsLatestFrame: true)

        #expect(gate.latestFrameReady(location: "previous", height: 300) == .ignore)
        #expect(gate.timedOut(location: "previous") == .ignore)
        #expect(gate.awaitingLocation == "current")
        #expect(gate.lastReveal == nil)
    }

    @Test func readyFrameThatBeatsTheCommitCallbackRevealsAtCommit() {
        var gate = Gate()

        #expect(gate.latestFrameReady(location: "a", height: 640) == .ignore)

        #expect(
            gate.committed(location: "a", awaitsLatestFrame: true)
                == .reveal(.init(location: "a", trigger: .latestFrameReady, height: 640))
        )
    }

    @Test func earlyReadyForAnotherDocumentDoesNotRevealTheNextOne() {
        var gate = Gate()
        _ = gate.latestFrameReady(location: "old", height: 640)

        #expect(gate.committed(location: "new", awaitsLatestFrame: true) == .wait)
    }
}

@Suite(.serialized)
@MainActor
struct EmailPresentationRevealWebKitTests {
    // WebKit may finish tearing down child frames after a test returns; keep
    // the scheme-handler owner and host window alive (see MailRenderingRuleListTests).
    private static var retained: [AnyObject] = []

    private static func message(_ index: Int) -> MailMessage {
        MailMessage(
            id: "reveal-\(index)",
            threadID: "reveal-thread",
            senderName: "Sender \(index)",
            senderEmail: "sender\(index)@example.com",
            subject: "Newsletter",
            timestamp: 1_780_000_000 + Int64(index),
            // Author-declared colors make the latest frame wait on the dark
            // appearance policy (`data-zenmail-appearance="pending"`).
            bodyHTML: """
            <table bgcolor="#ffffff" style="color:#222222"><tr><td>\
            \(String(repeating: "<p style=\"color:#333333\">Line of newsletter copy</p>", count: 40))\
            </td></tr></table>
            """,
            bodyText: "Line of newsletter copy"
        )
    }

    @Test func darkThreadRevealsWhenTheLatestFrameIsReadyWithItsHeight() async throws {
        let warmer = WebKitWarmer.makeTestWarmer(trackerRulesLoader: { nil })
        let document = EmailHTMLDocument.makeRendered(
            messages: [Self.message(0), Self.message(1)],
            darkMode: true
        )
        #expect(!document.frameDocuments.isEmpty)
        let webView = warmer.emailWebView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFront(nil)
        defer {
            webView.stopLoading()
            window.contentView = nil
            webView.removeFromSuperview()
            window.close()
            Self.retained.append(warmer)
            Self.retained.append(window)
        }
        var heights: [CGFloat] = []
        _ = warmer.setHeightInvalidationHandler(for: .reading) { _, height in
            heights.append(height)
        }

        let clock = ContinuousClock()
        // Production prewarms the WebContent process at launch; warm this one
        // with a previous thread so the measurement is not a cold spawn.
        let previous = EmailHTMLDocument.makeRendered(
            messages: [MailMessage(
                id: "warm-up", threadID: "warm-up-thread", senderName: "Warm", senderEmail: "warm@example.com",
                subject: "Warm", timestamp: 1, bodyHTML: "<p>Warm-up</p>", bodyText: "Warm-up"
            )],
            darkMode: true
        )
        warmer.loadEmail(previous)
        var deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline,
              warmer.debugLastReveal(for: .reading)?.location != previous.entryURL.absoluteString {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(200))

        warmer.loadEmail(document)
        #expect(webView.isContentMasked)
        deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline, webView.isContentMasked {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!webView.isContentMasked, "thread never revealed")

        let reveal = try #require(warmer.debugLastReveal(for: .reading))
        #expect(reveal.location == document.entryURL.absoluteString)
        #expect(reveal.trigger == .latestFrameReady)
        let latestFrameReady = try await webView.evaluateJavaScript("""
        (function () {
          var frame = document.querySelector('.zen-msg-latest iframe.zen-msg-frame');
          return !!frame && frame.getAttribute('data-zenmail-appearance-ready') === 'true';
        })()
        """) as? Bool
        #expect(latestFrameReady == true)
        // The reveal message carried the measured thread height, so the slot
        // is sized for the real body, not the 72 px unloaded frame minimum.
        #expect((reveal.height ?? 0) > 400)
        #expect(heights.contains(reveal.height ?? -1))
    }
}
