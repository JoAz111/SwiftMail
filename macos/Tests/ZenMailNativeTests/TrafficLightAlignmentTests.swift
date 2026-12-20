// SPDX-License-Identifier: MIT
//
// This file contains executable tests for traffic-light alignment. The nudge must survive
// AppKit re-laying out the titlebar, without running on every event-loop pass: an
// `NSWindow.didUpdateNotification` observer fires for every event the app processes.

import AppKit
import Testing
@testable import ZenMailNative

@MainActor
@Suite("Traffic light alignment")
struct TrafficLightAlignmentTests {
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        return window
    }

    /// Drains the main-queue hops the aligner uses for its notifications.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    @Test func buttonsAreRealignedAfterAppKitResetsTheirFrames() async throws {
        let window = makeWindow()
        defer { window.close() }
        let close = try #require(window.standardWindowButton(.closeButton))
        let baseline = close.frame.origin
        let aligner = TrafficLightAligner(downOffset: 6)

        aligner.attach(to: window)
        try await settle()
        let aligned = close.frame.origin
        #expect(abs(aligned.y - baseline.y) == 6)
        #expect(aligned.x == baseline.x)

        // AppKit re-lays out the titlebar (key state, appearance, toolbar
        // changes) by resetting the button frames to its own layout.
        close.setFrameOrigin(baseline)
        try await settle()

        #expect(close.frame.origin == aligned)
    }

    @Test func eventLoopUpdatesDoNotRunAlignment() async throws {
        let window = makeWindow()
        defer { window.close() }
        let aligner = TrafficLightAligner(downOffset: 6)
        aligner.attach(to: window)
        try await settle()
        let settled = aligner.alignmentCount

        for _ in 0..<10 {
            NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        }
        try await settle()

        #expect(aligner.alignmentCount == settled)
    }

    @Test func resizeAndFullScreenTransitionsStillRealign() async throws {
        let window = makeWindow()
        defer { window.close() }
        let aligner = TrafficLightAligner(downOffset: 6)
        aligner.attach(to: window)
        try await settle()

        for name in [
            NSWindow.didResizeNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didBecomeKeyNotification,
        ] {
            let before = aligner.alignmentCount
            NotificationCenter.default.post(name: name, object: window)
            try await settle()
            #expect(aligner.alignmentCount > before, "\(name.rawValue) must realign")
        }
    }
}
