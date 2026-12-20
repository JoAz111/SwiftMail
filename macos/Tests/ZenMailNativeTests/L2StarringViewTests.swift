// SPDX-License-Identifier: MIT
//
// This file contains executable tests for L2 Starring View Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@Test func starringStaysAvailableWithoutAColumnOfPermanentEmptyStars() throws {
    let testURL = URL(fileURLWithPath: #filePath)
    let views = testURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Views")
    let list = try String(
        contentsOf: views.appendingPathComponent("ThreadListView.swift"),
        encoding: .utf8
    )
    let reading = try String(
        contentsOf: views.appendingPathComponent("ReadingPaneView.swift"),
        encoding: .utf8
    )
    let star = try String(
        contentsOf: views.appendingPathComponent("StarSymbol.swift"),
        encoding: .utf8
    )
    let palette = try String(
        contentsOf: views
            .deletingLastPathComponent()
            .appendingPathComponent("Support/ZenPalette.swift"),
        encoding: .utf8
    )

    #expect(list.contains("StarSymbol(isStarred: thread.isStarred)"))
    #expect(list.contains("store.toggleStarred"))
    #expect(list.contains("let showsStar = thread.isStarred"))
    #expect(list.contains("thread.isStarred || isHovered || input.isSelected"))
    #expect(list.contains(".opacity(showsStar ?"))
    #expect(list.contains(".allowsHitTesting(showsStar)"))
    #expect(reading.contains("StarToolbarIcon("))
    #expect(reading.contains("isStarred: thread.isStarred"))
    #expect(reading.contains("store.toggleStarred"))
    #expect(palette.contains("NSColor(hexRGB: 0xFECA32)"))
    #expect(star.contains(".foregroundStyle(ZenPalette.starred)"))
    #expect(star.contains(".symbolEffect(.bounce, options: .speed(1.8), value: activation)"))
    #expect(star.contains(".symbolEffectsRemoved(reduceMotion)"))
    #expect(star.contains(".spring(duration: 0.18, bounce: 0.35)"))
    #expect(star.contains("if !oldValue, newValue"))
}

@Test func selectedThreadSurfaceIncludesItsStarAndMovesWithoutRecenteringVisibleRows() throws {
    let testURL = URL(fileURLWithPath: #filePath)
    let sourceURL = testURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Views/ThreadListView.swift")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    let rowStart = try #require(source.range(of: "private struct ThreadListRowContainer"))
    let actionsStart = try #require(
        source.range(of: "private var threadActions", range: rowStart.upperBound..<source.endIndex)
    )
    let row = String(source[rowStart.lowerBound..<actionsStart.lowerBound])
    let star = try #require(row.range(of: "StarSymbol(isStarred: thread.isStarred)"))
    let selectionSurface = try #require(row.range(of: ".background {", range: star.upperBound..<row.endIndex))

    // The selection surface belongs to the complete row container, after the
    // independent star button, so the highlight cannot stop before that control.
    #expect(star.lowerBound < selectionSurface.lowerBound)
    #expect(row.contains(".frame(maxWidth: .infinity)"))
    #expect(row.contains(".matchedGeometryEffect("))
    #expect(row.contains(".animation(selectionMotion, value: input.isSelected)"))
    #expect(source.contains("guard !visibleThreadIDs.contains(id) else { return }"))
    #expect(source.contains("withAnimation(selectionMotion)"))
    #expect(source.contains("reduceMotion ? nil : .smooth(duration: 0.08)"))
}

@Test func bulkSelectionUsesShiftRangesWithoutAddingRowControls() throws {
    let testURL = URL(fileURLWithPath: #filePath)
    let sourceURL = testURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Views/ThreadListView.swift")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)

    #expect(source.contains("NSEvent.modifierFlags.contains(.shift)"))
    #expect(source.contains("store.selectBulkRange("))
    #expect(!source.contains("BulkSelectionIndicator"))
    #expect(!source.contains("hidesAvatar"))
    #expect(source.contains("Text(\"\\(store.bulkSelectionCount) selected\")"))
    #expect(source.contains("store.archiveBulkSelection()"))
    #expect(source.contains("ZenPalette.bulkSelectionFill"))
    #expect(source.contains("store.clearBulkSelection()"))
    #expect(source.contains("enum BulkSelectionPosition"))
    #expect(source.contains("UnevenRoundedRectangle("))
    #expect(source.contains("bulkSelectionPosition.roundsTop"))
    #expect(source.contains("bulkSelectionPosition.roundsBottom"))
}
