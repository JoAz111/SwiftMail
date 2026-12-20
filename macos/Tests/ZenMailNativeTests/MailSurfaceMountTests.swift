// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the mail surface's layer mounting. Opening a thread
// must hide the list, not destroy it: a destroyed list loses its scroll position, row views,
// and avatar state, so returning from a thread rebuilds everything from scratch.

import AppKit
import SwiftUI
import Testing
@testable import ZenMailNative

@MainActor
private final class MountProbe {
    var appearances = 0
    var disappearances = 0
}

private struct MountProbeView: View {
    let probe: MountProbe

    var body: some View {
        Color.clear
            .onAppear { probe.appearances += 1 }
            .onDisappear { probe.disappearances += 1 }
    }
}

@MainActor
@Suite("Mail surface mounting")
struct MailSurfaceMountTests {
    private func surface(threadIsOpen: Bool, probe: MountProbe) -> some View {
        MailSurfaceStack(threadIsOpen: threadIsOpen, tutorialMode: false) {
            Color.clear
        } threadList: {
            MountProbeView(probe: probe)
        }
    }

    /// Lets SwiftUI commit the pending graph update and run appearance callbacks.
    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
    }

    @Test func openingAndClosingAThreadKeepsTheSameThreadListMounted() async throws {
        let probe = MountProbe()
        let host = NSHostingView(rootView: AnyView(surface(threadIsOpen: false, probe: probe)))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settle(host)
        #expect(probe.appearances == 1)

        host.rootView = AnyView(surface(threadIsOpen: true, probe: probe))
        try await settle(host)
        host.rootView = AnyView(surface(threadIsOpen: false, probe: probe))
        try await settle(host)

        // The list view (and its @State scroll position) survived the round trip.
        #expect(probe.disappearances == 0)
        #expect(probe.appearances == 1)
    }
}
