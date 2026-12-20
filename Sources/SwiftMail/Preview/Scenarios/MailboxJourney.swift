// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
import SwiftUI

extension OffscreenGoldens {
    static func exerciseMailbox(output: URL) async throws {
        // Reader references use light app chrome. Message backgrounds and list views
        // exercise both appearances independently of the desktop's current theme.
        NSApp.appearance = NSAppearance(named: .aqua)
        let runtime = try EngineSelection.makeRuntime(environment: ["SWIFTMAIL_ENGINE": "preview"], isDebug: true) {
            throw Failure("Preview is required")
        }
        guard let launch = await LaunchSnapshot.read(from: runtime.engine),
              let account = launch.accounts.first(where: { $0.id == launch.activeAccountID })
        else { throw Failure("Missing sample account") }
        let store = MailStore(engine: runtime.engine, operations: runtime.uiOperations)
        store.seedLaunchInbox(accountID: account.id, email: account.email,
                              page: launch.inbox, unreadInboxCount: launch.unreadInboxCount)
        store.listCategory = "Updates"
        await store.loadLabels()
        let avatars = AvatarStore(engine: runtime.engine)
        let fixture = MailboxFixture(runtime: runtime, store: store, avatars: avatars, account: account, output: output)
        try await fixture.exercise()
    }

    @MainActor
    private struct MailboxFixture {
        let runtime: SwiftMailRuntime
        let store: MailStore
        let avatars: AvatarStore
        let account: Account
        let output: URL
        let expected = ["html-newsletter", "html-receipt", "html-dashboard",
                        "html-international", "html-quote-chain", "html-layout-stress"]

        func model(dark: Bool) -> MailboxTable {
            let projection = ThreadListProjection(threads: store.threads, userLabels: store.userLabels,
                                                   now: PreviewData.referenceDate)
            return MailboxTable(rows: projection.rows(mailbox: .inbox, activeCategory: "Updates"),
                                scope: "preview/inbox/updates", mailbox: .inbox,
                                selectedID: store.selectedThreadID, selectedIDs: store.bulkSelectedThreadIDs,
                                revealID: store.selectionScrollTargetID, draftIDs: [],
                                isPresented: true, store: store, avatars: avatars, darkMode: dark,
                                open: store.open)
        }

        func exercise() async throws {
            let start = model(dark: false)
            guard Array(start.rows.ids.prefix(6)) == expected else { throw Failure("Unexpected sample order") }
            store.reconcileSelection(among: start.rows.threads)
            await avatars.prefetch(start.rows.threads)
            try checkAppearance()
            let inbox = model(dark: false)
            let owner = inbox.makeCoordinator()
            let scroll = inbox.makeScrollView(owner: owner)
            defer { MailboxTable.dismantleNSView(scroll, coordinator: owner) }
            scroll.setFrameSize(NSSize(width: 920, height: 360))
            scroll.tile()
            owner.apply(inbox)
            scroll.layoutSubtreeIfNeeded()
            guard let table = scroll.documentView as? NSTableView else { throw Failure("Missing sample table") }
            try checkStar(table, owner)
            try await checkReader(table, owner, inbox)
            try await checkNavigation()
            if ProcessInfo.processInfo.environment["SWIFTMAIL_GOLDEN_SOAK"] == "1" {
                try await OffscreenGoldens.soak(store: store, table: table, owner: owner, model: { model(dark: false) }, account: account)
            }

            if CommandLine.arguments.last == "verify" {
                try await OffscreenGoldens.exerciseCalendar(runtime: runtime, store: store, avatars: avatars, output: output)
                try await OffscreenGoldens.exerciseCompact(runtime, account: account, avatars: avatars,
                                          schedule: ScheduleStore(provider: runtime.engine, defaults: nil), output: output)
            }
            try checkTutorial(table, owner, scroll)
        }

        private func checkAppearance() throws {
            for dark in [false, true] {
                for width in [640, 1220] {
                    let appearance = dark ? "dark" : "light"
                    let presentation = model(dark: dark)
                    let owner = presentation.makeCoordinator()
                    let view = presentation.makeScrollView(owner: owner)
                    defer { MailboxTable.dismantleNSView(view, coordinator: owner) }
                    guard let table = view.documentView as? NSTableView else { throw Failure("Missing inbox") }
                    view.hasVerticalScroller = false
                    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    view.setFrameSize(NSSize(width: width, height: 266))
                    view.tile()
                    table.setFrameSize(view.contentSize)
                    table.sizeToFit()
                    owner.apply(presentation)
                    view.layoutSubtreeIfNeeded()
                    guard try OffscreenGoldens.cells(table, count: 6) == expected else { throw Failure("Incorrect visible order") }
                    let file = output.appendingPathComponent("updates-\(width)-\(appearance).png")
                    try OffscreenGoldens.capture(view, into: file, dark: dark)
                    print("Captured \(file.lastPathComponent)")
                    // Reuse the same table and selection at full and minimum split widths.
                    view.setFrameSize(NSSize(width: width == 640 ? 1220 : 480, height: 266))
                    view.tile()
                    table.sizeToFit()
                    view.layoutSubtreeIfNeeded()
                    guard table.selectedRow == 1, try OffscreenGoldens.cells(table, count: 6) == expected else {
                        throw Failure("Resize lost the selected conversation or changed row order")
                    }
                }
            }
        }

        private func checkStar(_ table: NSTableView, _ owner: MailboxTable.Coordinator) throws {
            // Reverse a real button action before its animation or the queued write finishes.
            // Neither a new cell nor a stale animation should take the place of the original.
            guard let first = table.view(atColumn: 0, row: 1, makeIfNecessary: true),
                  let star = first.subviews.compactMap({ $0 as? NSButton }).first,
                  let action = star.action, star.accessibilityLabel() == "Star"
            else { throw Failure("Missing native star control") }
            first.layoutSubtreeIfNeeded()
            let center = NSPoint(x: star.frame.midX, y: star.frame.midY)
            guard first.hitTest(first.convert(center, to: first.superview)) === star else {
                throw Failure("Star hit area does not resolve to the button")
            }
            for animate in [true, false] {
                for starred in [true, false] {
                    guard star.sendAction(action, to: star.target) else { throw Failure("Star action unavailable") }
                    var next = model(dark: false)
                    next.motionAllowed = animate
                    owner.apply(next)
                    guard table.view(atColumn: 0, row: 1, makeIfNecessary: false) === first,
                          table.selectedRow == 1, store.selectedThreadID == expected[0],
                          next.rows.threads.first?.isStarred == starred,
                          star.accessibilityLabel() == (starred ? "Unstar" : "Star"),
                          (star.layer?.animation(forKey: "star") != nil) == (starred && animate)
                    else { throw Failure("Star feedback lost focus, state or motion policy") }
                }
            }
            print("AppKit star and immediate reversal with motion enabled and disabled")
        }

        private func checkReader(
            _ table: NSTableView, _ owner: MailboxTable.Coordinator, _ inbox: MailboxTable
        ) async throws {
            if let references = ProcessInfo.processInfo.environment["SWIFTMAIL_READER_REFERENCES"] {
                for (index, id) in expected.enumerated() {
                    guard let cell = table.view(atColumn: 0, row: index + 1, makeIfNecessary: true),
                          cell.accessibilityPerformPress(), store.openedThreadID == id else {
                        throw Failure("Cannot open \(id)")
                    }
                    for _ in 0..<250 where store.openedMessages.isEmpty {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    guard !store.openedMessages.isEmpty else { throw Failure("No sample body for \(id)") }
                    try await OffscreenGoldens.captureReader(store: store, threadID: id, account: account, output: output)
                    store.closeThread()
                    owner.apply(model(dark: false))
                }
                try OffscreenGoldens.runSafetyCheck()
                try OffscreenGoldens.compareReader(in: output, references: URL(fileURLWithPath: references))
            }
            guard let row = table.view(atColumn: 0, row: 1, makeIfNecessary: true),
                  row.accessibilityPerformPress() else { throw Failure("Cannot activate first row") }
            for _ in 0..<100 where store.openedMessages.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard store.openedThreadID == expected[0], !store.openedMessages.isEmpty else {
                throw Failure("Newsletter did not open")
            }
            try await OffscreenGoldens.readNewsletter(store: store, threadID: expected[0], account: account, interruptWith: inbox.rows.threads[1])
            guard row.accessibilityPerformPress(), store.openedThreadID == expected[0] else {
                throw Failure("Cannot reopen the interrupted newsletter")
            }
            try await OffscreenGoldens.readNewsletter(store: store, threadID: expected[0], account: account)
            store.closeThread()
            guard case .success = await store.archiveSelected().value else { throw Failure("Archive rejected") }
            owner.apply(model(dark: false))
            let remaining = try await runtime.engine.threads(in: .inbox)
            guard !remaining.contains(where: { $0.id == expected[0] }),
                  store.selectedThreadID == expected[1],
                  try OffscreenGoldens.cells(table, count: 5) == Array(expected.dropFirst()) else {
                throw Failure("Archive changed the wrong row or lost selection")
            }
            print("Sample inbox → open through accessibility → load body → close → archive → verify next row and engine")
        }

        private func checkNavigation() async throws {
            let navigationModel = MailboxNavigation(
                active: .inbox, unreadCount: store.unreadInboxCount, navigate: store.selectMailbox
            )
            let navigation = MailboxNavigation.Group(model: navigationModel)
            navigation.setFrameSize(NSSize(width: 204, height: MailboxNavigation.height))
            navigation.layoutSubtreeIfNeeded()
            let background = SideBackground(frame: navigation.bounds.insetBy(dx: -8, dy: -8))
            navigation.setFrameOrigin(NSPoint(x: 8, y: 8))
            background.addSubview(navigation)
            for dark in [true, false] {
                let mode = dark ? "dark" : "light"
                background.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try OffscreenGoldens.capture(background, into: output.appendingPathComponent("sidebar-\(mode).png"), dark: dark)
            }
            guard let inboxButton = navigation.subviews.compactMap({ $0 as? NSButton })
                    .first(where: { $0.accessibilityIdentifier() == "sidebar.mailbox.inbox" }),
                  store.unreadInboxCount > 0, inboxButton.toolTip == "\(store.unreadInboxCount) unread" else {
                throw Failure("Unread count missing from Inbox")
            }
            navigation.apply(MailboxNavigation(active: .sent, unreadCount: 0, navigate: store.selectMailbox))
            guard inboxButton.toolTip == nil else { throw Failure("Stale unread count after refresh") }
            navigation.apply(navigationModel)
            for destination in [Mailbox.sent, .inbox] {
                let target = "sidebar.mailbox." + destination.rawValue
                guard let button = navigation.subviews.compactMap({ $0 as? NSButton })
                    .first(where: { $0.accessibilityIdentifier() == target }) else { throw Failure("Sidebar button missing") }
                guard button.accessibilityPerformPress() else { throw Failure("Sidebar action unavailable") }
                for _ in 0..<100 where store.threads.isEmpty {
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard store.mailbox == destination, !store.threads.isEmpty else { throw Failure("Empty destination") }
                if destination == .sent {
                    guard store.threads.contains(where: { $0.id == "s2" }) else { throw Failure("Sent row missing") }
                } else if store.threads.contains(where: { $0.id == expected[0] }) {
                    throw Failure("Archived newsletter came back after switching mailboxes")
                }
            }
            print("AppKit sidebar → Sent → Inbox, archive preserved")
            let split = MailWindowSplit<MailboxNavigation, MailboxTable>.Controller(
                navigation: navigationModel, detail: model(dark: false), visible: .constant(true)
            )
            guard let sidebar = split.splitViewItems.first, sidebar.behavior == .sidebar,
                  sidebar.allowsFullHeightLayout,
                  split.sidebar.safeAreaRegions.isEmpty, split.content.safeAreaRegions.isEmpty,
                  split.splitView.dividerColor.alphaComponent == 1 else {
                throw Failure("Expected a full-height system sidebar and a solid divider")
            }
            for width in [1260, 830] {
                split.view.setFrameSize(NSSize(width: width, height: 660))
                split.view.layoutSubtreeIfNeeded()
                let navWidth = split.sidebar.view.frame.width
                guard (180...280).contains(navWidth), split.content.view.frame.width >= 480 else {
                    throw Failure("Split geometry failed at \(width) with sidebar \(navWidth)")
                }
            }
            split.applyVisibility(.constant(false))
            guard split.splitViewItems[0].isCollapsed else { throw Failure("Cannot collapse sidebar") }
            split.applyVisibility(.constant(true))
            guard !split.splitViewItems[0].isCollapsed else { throw Failure("Cannot restore sidebar") }
            print("Window split at 830 and 1260 points, sidebar collapse and recovery")
        }

        private func checkTutorial(
            _ table: NSTableView, _ owner: MailboxTable.Coordinator, _ scroll: NSScrollView
        ) throws {
            store.startTutorial()
            defer { store.finishTutorial(reloadMailbox: false) }
            func showTutorialRows() throws -> [String] {
                owner.apply(MailboxTable(
                    rows: store.threadListProjection.rows(mailbox: .inbox, activeCategory: "Priority"),
                    scope: "tutorial", mailbox: .inbox, selectedID: store.selectedThreadID, selectedIDs: [],
                    revealID: store.selectionScrollTargetID, draftIDs: [], isPresented: true,
                    store: store, avatars: avatars, darkMode: false, open: store.open
                ))
                scroll.layoutSubtreeIfNeeded()
                return try OffscreenGoldens.cells(table, count: 2)
            }
            guard try showTutorialRows() == ["tut-amazon", "tut-sarah"] else { throw Failure("Tutorial inbox order") }
            store.selectNext()
            store.advanceTutorialStep(animated: false)
            _ = try showTutorialRows()
            guard table.selectedRow == 2 else { throw Failure("Tutorial down missed Sarah") }
            store.selectPrevious()
            store.advanceTutorialStep(animated: false)
            _ = try showTutorialRows()
            guard table.selectedRow == 1 else { throw Failure("Tutorial up missed Amazon") }
            store.archiveSelected()
            guard try showTutorialRows().first == "tut-sarah", table.selectedRow == 1,
                  store.selectedThreadID == "tut-sarah" else { throw Failure("Tutorial archive lost Sarah") }
            print("AppKit tutorial → down → up → archive → next conversation")
        }
    }
}
#endif
