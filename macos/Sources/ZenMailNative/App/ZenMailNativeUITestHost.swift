// SPDX-License-Identifier: MIT
//
// This file implements the Zen Mail Native UI Test Host part of the active ZenMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

#if UI_TEST_PREVIEW
import SwiftUI

/// A deterministic executable harness for the XCUITest target. Production UI
/// structure and identifiers are covered by source/unit contracts; this host
/// exercises the macOS keyboard-to-accessibility path without duplicating the
/// Swift package's dependency graph in a second Xcode application target.
@main
struct ZenMailNativeUITestHost: App {
    var body: some Scene {
        WindowGroup {
            ZenMailNativeUITestSurface()
                .frame(minWidth: 800, minHeight: 600)
        }
    }
}

private struct ZenMailNativeUITestSurface: View {
    @State private var threadIDs = ["1", "2"]
    @State private var selectedID = "1"
    @State private var openedID: String?
    @FocusState private var acceptsKeyboardInput: Bool

    var body: some View {
        Group {
            if openedID != nil {
                Button("Reply") {}
                    .accessibilityIdentifier("reading-action.arrowshape.turn.up.left")
            } else {
                VStack(spacing: 12) {
                    ForEach(threadIDs, id: \.self) { id in
                        Button("Thread \(id)") {
                            selectedID = id
                            openedID = id
                        }
                        .accessibilityIdentifier("thread-row.\(id)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focused($acceptsKeyboardInput)
        .onAppear { acceptsKeyboardInput = true }
        .onKeyPress("j") {
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress("k") {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress("e") {
            threadIDs.removeAll { $0 == selectedID }
            selectedID = threadIDs.first ?? ""
            return .handled
        }
    }

    private func moveSelection(by offset: Int) {
        guard !threadIDs.isEmpty else { return }
        let current = threadIDs.firstIndex(of: selectedID) ?? 0
        selectedID = threadIDs[(current + offset + threadIDs.count) % threadIDs.count]
    }
}
#endif
