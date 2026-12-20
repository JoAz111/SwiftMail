// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Sidebar Presentation Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@Suite("Sidebar presentation")
struct SidebarPresentationTests {
    @Test("Mailbox navigation does not repeat the app name")
    func mailboxNavigationOmitsRedundantBrandHeading() throws {
        let source = try sidebarSource()

        #expect(!source.contains("Text(\"ZenMail\")"))
    }

    @Test("Labels collapse behind an accessible source-list header without changing row styling")
    func labelsUseCollapsibleQuietSidebarSection() throws {
        let source = try sidebarSource()

        #expect(source.contains(#"@AppStorage("zen.sidebar.labelsExpanded") private var labelsExpanded = true"#))
        #expect(source.contains("withAnimation(reduceMotion ? nil : .smooth(duration: 0.16))"))
        #expect(source.contains("labelsExpanded.toggle()"))
        #expect(source.contains(#"Image(systemName: "chevron.right")"#))
        #expect(source.contains("if labelsExpanded"))
        #expect(source.contains(".move(edge: .top).combined(with: .opacity)"))
        #expect(source.contains(#".accessibilityIdentifier("sidebar.labels.toggle")"#))
        #expect(source.contains(#".accessibilityLabel("Labels")"#))
        #expect(source.contains(#"labelsExpanded ? "Expanded" : "Collapsed""#))
        #expect(source.contains(".accessibilityAddTraits(.isHeader)"))
        #expect(source.contains(".frame(width: 9, height: 9)"))
        #expect(source.contains("if let count = label.unreadThreadCount, count > 0"))
        #expect(source.contains(".monospacedDigit()"))
        #expect(source.contains(".frame(height: 34)"))
        #expect(!source.contains(#"SidebarSymbol("tag")"#))
    }

    @Test("Mailbox rows use the shared clean symbol catalog")
    func mailboxRowsUseSharedSymbols() throws {
        let source = try sidebarSource()

        #expect(source.contains("mailbox.systemImage"))
        #expect(source.contains("SidebarSymbol("))
        #expect(!source.contains("sidebarIcon(for:"))
    }

    @Test("Sidebar symbols and navigation labels use the regular weight")
    func navigationUsesRegularSymbolAndLabelWeight() throws {
        let source = try sidebarSource()

        #expect(source.contains(".font(.system(size: ZenMetrics.navigationIconSize, weight: .regular))"))
        #expect(source.contains("Text(title)\n                    .zenTypography(14)"))
        #expect(source.contains("Text(mailbox.title)\n                    .zenTypography(14)"))
    }

    @Test("Inbox uses the badge symbol when unread mail exists")
    func inboxUsesBadgeSymbolForUnreadMail() throws {
        let source = try sidebarSource()

        #expect(source.contains("store.unreadInboxCount > 0"))
        #expect(source.contains(#"hasUnreadInbox ? "tray.badge" : mailbox.systemImage"#))
    }

    @Test("Active mailbox rows use filled symbol variants")
    func activeMailboxRowsUseFilledSymbols() throws {
        let source = try sidebarSource()

        #expect(source.contains("isFilled: isActive"))
        #expect(source.contains(".symbolVariant(isFilled ? .fill : .none)"))
    }

    @Test("The whole label row is draggable so neighboring labels can react during reordering")
    func labelRowsExposeTheirFullSurfaceAsTheDragSource() throws {
        let source = try sidebarSource()
        let labelRow = try #require(source.range(of: "private struct SidebarLabelRow"))
        let dropDelegate = try #require(source.range(of: "private struct SidebarLabelDropDelegate"))
        let rowSource = source[labelRow.lowerBound ..< dropDelegate.lowerBound]

        let rowFrame = try #require(rowSource.range(of: ".frame(height: 34)"))
        let rowDrag = try #require(rowSource.range(of: ".onDrag {"))
        #expect(rowDrag.lowerBound > rowFrame.lowerBound)
        #expect(rowSource.contains("draggedLabelID = label.id"))
        #expect(rowSource.contains(".shadow(color: .black.opacity(0.16), radius: 8, y: 3)"))
        #expect(!rowSource.contains(#"Image(systemName: "line.3.horizontal")"#))
    }

    @Test("The label picker also reorders from the whole row without a drag handle")
    func labelPickerUsesItsFullRowAsTheDragSource() throws {
        let source = try source(named: "LabelPickerView.swift")
        let labelRow = try #require(source.range(of: "private func labelRow"))
        let labelAnimation = try #require(source.range(of: "private var labelAnimation"))
        let rowSource = source[labelRow.lowerBound ..< labelAnimation.lowerBound]

        let rowFrame = try #require(rowSource.range(of: ".frame(height: 36)"))
        let rowDrag = try #require(rowSource.range(of: ".onDrag {"))
        #expect(rowDrag.lowerBound > rowFrame.lowerBound)
        #expect(rowSource.contains("draggedLabelID = label.id"))
        #expect(rowSource.contains("guard canReorder, !pending else"))
        #expect(!rowSource.contains(#"Image(systemName: "line.3.horizontal")"#))
    }

    private func sidebarSource() throws -> String {
        try source(named: "SidebarView.swift")
    }

    private func source(named fileName: String) throws -> String {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceURL = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/\(fileName)")
        return try String(contentsOf: sourceURL, encoding: .utf8)
    }
}
