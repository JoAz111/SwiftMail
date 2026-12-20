// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the Zen action bar's layout. The bar sits in Zen's
// 680pt reading column; when its buttons outgrew that column, SwiftUI wrapped labels mid-word
// ("Forwar/d", "Spac/e"). These tests measure the real buttons, so adding an action or widening
// a label fails here instead of on screen.

import AppKit
import SwiftUI
import Testing
@testable import ZenMailNative

@MainActor
private func fittingSize(key: String, label: String) -> CGSize {
    NSHostingView(rootView: ZenActionButton(key: key, label: label, isFlashing: false) {}).fittingSize
}

@MainActor
@Test func zenActionBarFitsItsReadingColumnOnOneLine() {
    let items = ZenActionBarLayout.primary + [ZenActionBarLayout.trailing]
    let buttons = items.map { fittingSize(key: $0.key, label: $0.label) }
    let total = buttons.reduce(0) { $0 + $1.width }
        + ZenActionBarLayout.spacing * CGFloat(items.count)
        + ZenActionBarLayout.separatorWidth
    #expect(total <= ZenActionBarLayout.columnWidth, "bar needs \(total)pt in a \(ZenActionBarLayout.columnWidth)pt column")
}

@MainActor
@Test func everyZenActionLabelStaysOnOneLine() {
    // A one-character label sets the single-line height; no label may be taller than it.
    let singleLine = fittingSize(key: "E", label: "A").height
    for item in ZenActionBarLayout.primary + [ZenActionBarLayout.trailing] {
        #expect(fittingSize(key: item.key, label: item.label).height <= singleLine + 0.5, "\(item.label) wrapped")
    }
}
