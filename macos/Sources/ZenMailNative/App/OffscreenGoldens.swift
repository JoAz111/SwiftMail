// SPDX-License-Identifier: MIT

#if ZENMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
import WebKit
import SwiftUI

/// Separate executable. No SwiftUI scene, visible window, event injection,
/// launch services, clipboard, Gmail network access or personal mailbox.
@main
@MainActor
enum OffscreenGoldens {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    static func main() async {
        do {
            let app = NSApplication.shared
            if app.activationPolicy() != .prohibited {
                app.setActivationPolicy(.prohibited)
            }
            guard CommandLine.arguments.count == 3,
                  ["stage", "verify", "launch", "window-seed", "window-check"].contains(CommandLine.arguments[2]) else {
                throw Failure("Missing output directory or phase")
            }
            let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try runSafetyCheck()
            if CommandLine.arguments[2] == "window-check" {
                try await verifyWindowSample(folder: output)
                try runSafetyCheck()
                return
            }
            if CommandLine.arguments[2] == "window-seed" {
                try await OfflineMailJourney.prepareWindowSample(folder: output)
                try runSafetyCheck()
                return
            }
            if CommandLine.arguments[2] == "launch" {
                try await measureCachedInbox(output: output)
                return
            }
            try await OfflineMailJourney.run(folder: output, interrupt: CommandLine.arguments[2] == "stage")
            try await OfflineGoogleJourney.run()
            try await OfflineIdleJourney.run(folder: output)
            try await exerciseMailbox(output: output)
            try runSafetyCheck()
        } catch {
            FileHandle.standardError.write(Data("Offscreen E2E failed. \(error)\n".utf8))
            exit(1)
        }
    }

    private static func runSafetyCheck() throws {
        guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive,
              !NSApp.windows.contains(where: { $0.isVisible }) else {
            throw Failure("Offscreen policy failed, policy=\(NSApp.activationPolicy().rawValue), active=\(NSApp.isActive)")
        }
    }

    private static func verifyWindowSample(folder: URL) async throws {
        let db = try MailPersistenceController(storeURL: folder.appendingPathComponent("window.sqlite"))
        let endpoint = SampleTransport(folder: folder, interrupt: false, windowSample: true)
        let engine = NativeZenMailEngine(persistence: db, gmailServiceFactory: { _ in endpoint })
        guard try await engine.metaValue(key: "window_sample_version") == "1",
              try await engine.metaValue(key: "onboarding_completed") == "1",
              let snapshot = await LaunchSnapshot.read(from: engine),
              snapshot.accounts.map(\.id) == ["large"], snapshot.unreadInboxCount == 10_000,
              let html = try await engine.readingPane(threadID: "b10000").messages.first,
              let plain = try await engine.readingPane(threadID: "b10001").messages.first,
              html.bodyHTML.contains("Synthetic newsletter 10000"),
              (plain.bodyText ?? plain.bodyHTML).contains("Synthetic plain text message 10001") else {
            throw Failure("The window sample did not reopen with both HTML and plain text")
        }
        print("Reopened window sample and verified HTML and plain text through the native reader.")
    }

    private static func measureCachedInbox(output: URL) async throws {
        let start = DispatchTime.now().uptimeNanoseconds
        let engine = try OfflineMailJourney.launchEngine(folder: output)
        let opened = DispatchTime.now().uptimeNanoseconds
        guard let launch = await LaunchSnapshot.read(from: engine), launch.activeAccountID == "large",
              let account = launch.accounts.first(where: { $0.id == "large" }),
              launch.inbox.threads.count == MailStore.threadPageSize, launch.inbox.hasMore,
              launch.unreadInboxCount == 10_000 else { throw Failure("Incomplete Core Data launch snapshot") }
        let fetched = DispatchTime.now().uptimeNanoseconds
        let operations = MailOperationUIRuntimeExecutor(
            executor: PreviewMailOperationExecutor(), approvalStore: RequestScopedMailOperationApprovalStore()
        )
        let store = MailStore(engine: engine, operations: operations)
        store.seedLaunchInbox(accountID: account.id, email: account.email, page: launch.inbox,
                              unreadInboxCount: launch.unreadInboxCount)
        store.reconcileSelection(among: store.threads)
        let model = MailboxTable(rows: store.threadListProjection.allRows, scope: "large/inbox",
                                 mailbox: .inbox, selectedID: store.selectedThreadID, selectedIDs: [],
                                 revealID: nil, draftIDs: [], isPresented: true, store: store,
                                 avatars: AvatarStore(engine: engine), darkMode: false, open: store.open)
        let owner = model.makeCoordinator()
        let view = model.makeScrollView(owner: owner)
        defer { MailboxTable.dismantleNSView(view, coordinator: owner) }
        view.setFrameSize(NSSize(width: 920, height: 420))
        view.tile()
        owner.apply(model)
        view.layoutSubtreeIfNeeded()
        guard let table = view.documentView as? NSTableView,
              try cells(table, count: 6) == (10000...10005).map({ "b\($0)" }),
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { throw Failure("First page could not draw") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        guard store.selectedThreadID == "b10001" else { throw Failure("Cannot select the second cached row") }
        try runSafetyCheck()
        let ready = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardOutput.write(Data("\(opened - start) \(fetched - opened) \(ready - fetched)\n".utf8))
    }

    private static func exerciseMailbox(output: URL) async throws {
        // Reader references use light app chrome. Message backgrounds and list views
        // exercise both appearances independently of the desktop's current theme.
        NSApp.appearance = NSAppearance(named: .aqua)
        let runtime = try EngineSelection.makeRuntime(environment: ["ZENMAIL_ENGINE": "preview"], isDebug: true) {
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
        let start = model(dark: false)
        guard Array(start.rows.ids.prefix(6)) == expected else { throw Failure("Unexpected sample order") }
        store.reconcileSelection(among: start.rows.threads)
        await avatars.prefetch(start.rows.threads)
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
                guard try cells(table, count: 6) == expected else { throw Failure("Incorrect visible order") }
                let file = output.appendingPathComponent("updates-\(width)-\(appearance).png")
                try capture(view, into: file, dark: dark)
                print("Captured \(file.lastPathComponent)")
                // Reuse the same table and selection at full and minimum split widths.
                view.setFrameSize(NSSize(width: width == 640 ? 1220 : 480, height: 266))
                view.tile()
                table.sizeToFit()
                view.layoutSubtreeIfNeeded()
                guard table.selectedRow == 1, try cells(table, count: 6) == expected else {
                    throw Failure("Resize lost the selected conversation or changed row order")
                }
            }
        }

        let inbox = model(dark: false)
        let owner = inbox.makeCoordinator()
        let scroll = inbox.makeScrollView(owner: owner)
        defer { MailboxTable.dismantleNSView(scroll, coordinator: owner) }
        scroll.setFrameSize(NSSize(width: 920, height: 360))
        scroll.tile()
        owner.apply(inbox)
        scroll.layoutSubtreeIfNeeded()
        guard let table = scroll.documentView as? NSTableView else { throw Failure("Missing sample table") }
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
        if let references = ProcessInfo.processInfo.environment["ZENMAIL_READER_REFERENCES"] {
            for (index, id) in expected.enumerated() {
                guard let cell = table.view(atColumn: 0, row: index + 1, makeIfNecessary: true),
                      cell.accessibilityPerformPress(), store.openedThreadID == id else {
                    throw Failure("Cannot open \(id)")
                }
                for _ in 0..<250 where store.openedMessages.isEmpty {
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard !store.openedMessages.isEmpty else { throw Failure("No sample body for \(id)") }
                try await captureReader(store: store, threadID: id, account: account, output: output)
                store.closeThread()
                owner.apply(model(dark: false))
            }
            try runSafetyCheck()
            try compareReader(in: output, references: URL(fileURLWithPath: references))
        }
        guard let row = table.view(atColumn: 0, row: 1, makeIfNecessary: true),
              row.accessibilityPerformPress() else { throw Failure("Cannot activate first row") }
        for _ in 0..<100 where store.openedMessages.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard store.openedThreadID == expected[0], !store.openedMessages.isEmpty else {
            throw Failure("Newsletter did not open")
        }
        try await readNewsletter(store: store, threadID: expected[0], account: account, interruptWith: inbox.rows.threads[1])
        guard row.accessibilityPerformPress(), store.openedThreadID == expected[0] else {
            throw Failure("Cannot reopen the interrupted newsletter")
        }
        try await readNewsletter(store: store, threadID: expected[0], account: account)
        store.closeThread()
        guard case .success = await store.archiveSelected().value else { throw Failure("Archive rejected") }
        owner.apply(model(dark: false))
        let remaining = try await runtime.engine.threads(in: .inbox)
        guard !remaining.contains(where: { $0.id == expected[0] }),
              store.selectedThreadID == expected[1],
              try cells(table, count: 5) == Array(expected.dropFirst()) else {
            throw Failure("Archive changed the wrong row or lost selection")
        }
        print("Sample inbox → open through accessibility → load body → close → archive → verify next row and engine")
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
            try capture(background, into: output.appendingPathComponent("sidebar-\(mode).png"), dark: dark)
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
        if ProcessInfo.processInfo.environment["ZENMAIL_GOLDEN_SOAK"] == "1" {
            try await soak(store: store, table: table, owner: owner, model: { model(dark: false) }, account: account)
        }

        if CommandLine.arguments.last == "verify" {
            try await exerciseCalendar(runtime: runtime, store: store, avatars: avatars, output: output)
            try await exerciseCompact(runtime, account: account, avatars: avatars,
                                      schedule: ScheduleStore(provider: runtime.engine, defaults: nil), output: output)
        }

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
            return try cells(table, count: 2)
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

    private struct CompactWorkspace: View {
        let store: MailStore
        let ui: AppUI
        let settings: SettingsStore
        let intelligence: IntelligenceStore
        let schedule: ScheduleStore
        let auth: AuthState
        let avatars: AvatarStore
        let scheme: ColorScheme

        var body: some View {
            ZStack {
                MailWindowSplit(showsSidebar: .constant(true)) {
                    SidebarView(store: store, ui: ui, account: auth.activeAccount, schedule: schedule, auth: auth)
                        .environment(avatars).environment(\.colorScheme, scheme)
                } detail: {
                    CompactMailSurface(store: store, ui: ui, settings: settings, intelligence: intelligence,
                                       listInset: 16, detailInset: 24)
                        .environment(avatars).environment(\.colorScheme, scheme)
                }
                if ui.overlay == .zen { ZenModeView(store: store, ui: ui) }
                ComposeView(store: store, ui: ui, settings: settings)
                    .opacity(ui.overlay == .compose ? 1 : 0).disabled(ui.overlay != .compose)
            }
            .environment(avatars).environment(\.colorScheme, scheme)
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    private static func exerciseCompact(_ runtime: ZenMailRuntime, account: Account, avatars: AvatarStore,
                                        schedule: ScheduleStore, output: URL) async throws {
        let auth = AuthState(engine: runtime.engine, startsEngineAutomatically: false)
        auth.seedLaunchAccounts([account], activeAccountID: account.id)
        let settings = SettingsStore(engine: runtime.engine)
        let intelligence = IntelligenceStore(engine: runtime.engine)
        let sample = PreviewData.threads.filter { $0.id.hasPrefix("hero-") } + PreviewData.conversationStressThreads
        for mailbox in Mailbox.allCases {
            for thread in PreviewData.threads(for: mailbox) {
                guard await avatars.preparedAvatar(email: thread.senderEmail, senderName: thread.sender) != nil
                else { throw Failure("Missing preview avatar for \(thread.sender)") }
            }
        }
        for dark in [true, false] {
            let store = MailStore(engine: runtime.engine, operations: runtime.uiOperations)
            let ui = AppUI()
            let previous = Calendar.current.startOfDay(for: .now)
            let inbox = sample.enumerated().map { i, value in
                var item = value
                if i < 18 { item.categories = ["Priority"] }
                item.date = previous.addingTimeInterval(Double(12 * 3600 - i * 1800 - (i >= 9 ? 14 * 3600 : 0)))
                return item
            }
            guard let first = inbox.first else { throw Failure("No sample threads") }
            store.seedLaunchInbox(accountID: account.id, email: account.email,
                                  page: MailThreadPage(threads: inbox, hasMore: false),
                                  unreadInboxCount: inbox.filter(\.isUnread).count)
            store.listCategory = ui.activeCategory
            await store.loadLabels()
            store.select(first)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 824),
                                  styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: true)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: CompactWorkspace(store: store, ui: ui, settings: settings,
                intelligence: intelligence, schedule: schedule, auth: auth, avatars: avatars, scheme: dark ? .dark : .light))
            view.sizingOptions = []
            view.appearance = window.appearance
            window.contentView = view
            defer { window.contentView = nil }
            func shot(_ state: String, delay: Int = 280, web: WKWebView? = nil) async throws {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(delay))
                view.layoutSubtreeIfNeeded()
                try runSafetyCheck()
                let name = "mail-\(state)-\(dark ? "dark" : "light").png"
                var content: (NSImage, NSRect)?
                if let web {
                    // cacheDisplay omits the remote WebKit layer inside the split view.
                    let config = WKSnapshotConfiguration()
                    config.rect = web.visibleRect.intersection(web.bounds)
                    if store.isReplyCardVisible,
                       let y = try await web.evaluateJavaScript("document.querySelector('.zen-inline-reply-slot.is-active')?.getBoundingClientRect().top") as? NSNumber {
                        config.rect.size.height = min(config.rect.height, CGFloat(y.doubleValue) - config.rect.minY)
                    }
                    let frame = web.convert(config.rect, to: view)
                    guard web.window == window, web.alphaValue == 1, !web.isHiddenOrHasHiddenAncestor,
                          frame.width > 300, frame.height > 60 else { throw Failure("Reader hidden in \(name)") }
                    let image = try await web.takeSnapshot(configuration: config)
                    content = (image, NSRect(x: frame.minX, y: view.isFlipped ? view.bounds.height - frame.maxY : frame.minY,
                                             width: frame.width, height: frame.height))
                }
                try capture(view, into: output.appendingPathComponent(name), dark: dark, content: content)
            }
            func findTable(_ parent: NSView) -> NSTableView? {
                if let table = parent as? NSTableView, table.numberOfRows > 1 { return table }
                for child in parent.subviews { if let match = findTable(child) { return match } }
                return nil
            }
            try await shot("inbox")
            guard let table = findTable(view),
                  let cell = table.view(atColumn: 0, row: 1, makeIfNecessary: true),
                  let row = table.rowView(atRow: 1, makeIfNecessary: true),
                  let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                      timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)
            else { throw Failure("No Compact row") }
            row.mouseEntered(with: event)
            try await shot("hover")
            guard cell.subviews.compactMap({ $0 as? NSButton }).filter({ !$0.isHidden }).count == 5 else {
                throw Failure("Missing Compact hover controls")
            }
            row.mouseExited(with: event)
            let origin = table.visibleRect.origin
            guard cell.accessibilityPerformPress(), store.openedThreadID == first.id else { throw Failure("Could not open the first Compact row") }
            let web = WebKitWarmer.shared.webView(for: .reading)
            func checkReader(_ condition: String, on surface: WebKitWarmer.Surface = .reading) async throws {
                let web = WebKitWarmer.shared.webView(for: surface)
                for _ in 0..<100 {
                    try await Task.sleep(for: .milliseconds(40))
                    view.layoutSubtreeIfNeeded()
                    guard web.window == window, web.alphaValue == 1, !web.isLoading else { continue }
                    if try await web.evaluateJavaScript(condition) as? Bool == true { return }
                }
                throw Failure("Reader did not satisfy \(condition)")
            }
            let readable = """
                document.querySelector('.zen-msg-latest iframe[src]')?.contentDocument?.body.innerText.trim().length > 0
                """
            try await checkReader(readable + " && document.querySelectorAll('.zen-msg').length === 1")
            try await shot("reader", web: web)
            store.showReplyCard(mode: .reply)
            try await checkReader("document.querySelector('.zen-inline-reply-slot.is-active')?.offsetHeight > 120")
            try await shot("reply", web: web)
            store.hideReplyCard()
            try await checkReader("!document.querySelector('.zen-inline-reply-slot.is-active')")
            guard table.rect(ofRow: 1).height == ZenMetrics.rowMinHeight else { throw Failure("Mailbox row expanded") }
            store.closeThread()
            try await Task.sleep(for: .milliseconds(150))
            guard table.visibleRect.origin == origin, store.selectedThreadID == first.id else { throw Failure("Back lost list position") }
            store.open(PreviewData.conversationStressThreads[0])
            try await checkReader(readable + " && document.querySelectorAll('.collapsed-history .zen-msg').length === 33")
            try await checkReader("""
                document.querySelectorAll('.zen-msg .zen-avatar-img').length === 36 &&
                [...document.querySelectorAll('.zen-avatar-img')].every(img => img.naturalWidth > 0)
                """)
            try await shot("thread", web: web)
            _ = try await web.evaluateJavaScript("document.querySelector('.history-disclosure').click()")
            try await checkReader("!!document.querySelector('.history-group[open]') && document.querySelectorAll('iframe[src]').length === 1")
            try await checkReader("innerHeight >= document.body.offsetHeight - 2 && innerHeight > 1500")
            try await shot("history", web: web)
            _ = try await web.evaluateJavaScript("document.querySelector('.collapsed-history summary').click()")
            try await checkReader("document.querySelectorAll('iframe[src]').length === 2 && !!document.querySelector('.collapsed-history .zen-attachment-save')")
            _ = try await web.evaluateJavaScript("document.querySelector('.history-disclosure').click(); document.querySelector('.zen-msg-latest .zen-recipient-toggle').click()")
            try await checkReader("!document.querySelector('.history-group').open && !document.querySelector('.zen-msg-latest .zen-envelope-details').hidden")
            try await checkReader("Math.abs(innerHeight - document.body.offsetHeight) < 3")
            try await shot("details", web: web)
            _ = try await web.evaluateJavaScript("""
                document.querySelector('.zen-msg-latest .zen-recipient-toggle').click()
                document.querySelector('.history-group + .zen-msg summary').click()
                """)
            try await checkReader("!!document.querySelector('.history-group + .zen-msg[open] .zen-attachment-save')")
            try await shot("attachment", web: web)
            store.closeThread()
            store.select(first)
            guard store.startZenSession() else { throw Failure("Cannot start Zen Mode") }
            ui.overlay = .zen
            try await checkReader("document.body.innerText.includes('waitlist')", on: .zen)
            try await shot("zen")
            store.zenSkipNext()
            try await shot("skip", delay: 450)
            guard store.selectedThreadID == inbox[1].id else { throw Failure("Zen skip lost the next row") }
            store.select(PreviewData.conversationStressThreads[0])
            try await shot("zen-thread", delay: 570)
            guard store.zenMessages.count == 1,
                  store.zenMessage?.id == PreviewData.messages(for: PreviewData.conversationStressThreadID).last?.id
            else { throw Failure("Zen did not focus on the latest message") }
            store.select(inbox[1])
            ui.closeOverlay()
            try await Task.sleep(for: .milliseconds(90))
            ui.overlay = .compose
            try await shot("compose", delay: 380)
            ui.closeOverlay()
            try await Task.sleep(for: .milliseconds(150))
            window.setFrame(NSRect(x: 0, y: 0, width: 728, height: 535), display: false)
            try await shot("narrow")
            store.open(PreviewData.conversationStressThreads[0])
            try await checkReader(readable + " && document.querySelectorAll('.zen-msg').length === 36")
            try await shot("narrow-reader", web: web)
            store.closeThread()
            ui.overlay = .compose
            try await shot("narrow-compose")
            ui.closeOverlay()
        }
        print("Compact inbox → reader → long conversation → back → Zen → skip → compose → narrow inbox")
    }

    private static func exerciseCalendar(runtime: ZenMailRuntime, store: MailStore, avatars: AvatarStore,
                                         output: URL) async throws {
        let schedule = try await OfflineCalendarJourney().run()
        let auth = AuthState(engine: runtime.engine, startsEngineAutomatically: false)
        auth.seedLaunchAccounts(OfflineCalendarJourney.accounts, activeAccountID: "work")
        let ui = AppUI()
        ui.showsCalendar = true
        for (mode, dark) in [(ScheduleMode.week, true), (.week, false), (.month, false), (.agenda, true), (.day, false)] {
            schedule.mode = mode
            await schedule.load(accountIDs: auth.accounts.map(\.id), discover: false)
            let size = NSRect(x: 0, y: 0, width: mode == .day ? 1080 : 1320, height: mode == .day ? 680 : 812)
            let window = NSWindow(contentRect: size, styleMask: [.titled, .fullSizeContentView, .resizable],
                                  backing: .buffered, defer: true)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let content = MailWindowSplit(showsSidebar: .constant(true)) {
                SidebarView(store: store, ui: ui, account: auth.activeAccount, schedule: schedule, auth: auth)
                    .environment(avatars).environment(\.colorScheme, dark ? .dark : .light)
            } detail: {
                ScheduleView(schedule: schedule, auth: auth, leadingInset: 16)
                    .environment(\.colorScheme, dark ? .dark : .light)
            }
            .environment(\.colorScheme, dark ? .dark : .light)
            .ignoresSafeArea(.container, edges: .top)
            let view = NSHostingView(rootView: content)
            view.sizingOptions = []
            view.appearance = window.appearance
            window.contentView = view
            window.setFrame(size, display: false)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(280))
            view.layoutSubtreeIfNeeded()
            try runSafetyCheck()
            let file = "calendar-\(mode.rawValue.lowercased())-\(dark ? "dark" : "light").png"
            try capture(view, into: output.appendingPathComponent(file), dark: dark)
            if mode == .week {
                func findButton(_ view: NSView) -> NSButton? {
                    if let button = view as? NSButton, button.accessibilityIdentifier() == "calendar.event.invite" {
                        return button
                    }
                    for child in view.subviews {
                        if let button = findButton(child) { return button }
                    }
                    return nil
                }
                guard let card = findButton(view), card.frame.width > 20 else { throw Failure("Missing week event") }
                guard let canvas = card.superview as? ScheduleTimeline.Canvas,
                      let scroll = canvas.enclosingScrollView,
                      abs(canvas.frame.width - scroll.contentSize.width) <= 1,
                      canvas.subviews.allSatisfy({ $0.frame.maxX <= canvas.bounds.maxX + 1 }) else {
                    throw Failure("The week grid must fit all seven day headers at the current window width")
                }
                // Invoke only the hidden view's responders. Never post events to NSApp.
                func pointer(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
                    let p = canvas.convert(NSPoint(x: x, y: y), to: nil)
                    guard let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    else { throw Failure("Missing pointer fixture") }
                    return event
                }
                let x = card.frame.midX
                let hour = ScheduleTimeline.hour
                canvas.mouseMoved(with: try pointer(.mouseMoved, x, 11.5 * hour))
                if dark {
                    try capture(view, into: output.appendingPathComponent("calendar-hover-dark.png"), dark: dark)
                }
                canvas.mouseDown(with: try pointer(.leftMouseDown, x, 11 * hour))
                canvas.mouseDragged(with: try pointer(.leftMouseDragged, x, 11.5 * hour))
                canvas.mouseUp(with: try pointer(.leftMouseUp, x, 11.5 * hour))
                guard let plan = schedule.draft, plan.end.timeIntervalSince(plan.start) == 45 * 60 else {
                    throw Failure("Dragging a range did not prepare a 45-minute draft")
                }
                schedule.dismiss()
                guard let move = canvas.subviews.first(where: { $0.accessibilityIdentifier() == "calendar.event.weekly_1" }) else {
                    throw Failure("Missing recurring event")
                }
                let y = move.frame.midY
                move.mouseDown(with: try pointer(.leftMouseDown, x, y))
                move.mouseDragged(with: try pointer(.leftMouseDragged, x, y + hour))
                move.mouseUp(with: try pointer(.leftMouseUp, x, y + hour))
                guard let moved = schedule.draft, let original = moved.original,
                      moved.start.timeIntervalSince(original.start) == 3600 else { throw Failure("Moving an occurrence") }
                schedule.dismiss()
                card.performClick(nil)
                guard schedule.selected?.eventID == "invite" else { throw Failure("Week card did not open the invitation") }
                do {
                    let panel = NSHostingView(rootView: ScheduleEventPanel(schedule: schedule, accounts: auth.accounts)
                        .environment(\.colorScheme, dark ? .dark : .light).background(ZenPalette.bgSecondary))
                    panel.sizingOptions = []
                    panel.appearance = window.appearance
                    window.contentView = panel
                    window.setFrame(NSRect(x: 0, y: 0, width: 680, height: 630), display: false)
                    for name in ["invitation", "new", "draft"] {
                        if name == "new" {
                            schedule.dismiss()
                            schedule.create(at: schedule.date)
                        } else if name == "draft" {
                            schedule.draft?.title = "Quarterly planning"
                            schedule.draft?.guests = "jo@example.com"
                            schedule.draft?.location = "Studio B"
                            schedule.draft?.notes = "Review sketches and decide next steps."
                            schedule.draft?.addMeeting = true
                        }
                        try await Task.sleep(for: .milliseconds(240))
                        panel.layoutSubtreeIfNeeded()
                        let file = "calendar-\(name)-\(dark ? "dark" : "light").png"
                        try capture(panel, into: output.appendingPathComponent(file), dark: dark)
                    }
                }
                schedule.dismiss()
            } else if mode == .month {
                schedule.searching = true
                schedule.search = "Jo Lee"
                try await Task.sleep(for: .milliseconds(200))
                view.layoutSubtreeIfNeeded()
                try capture(view, into: output.appendingPathComponent("calendar-search-light.png"), dark: false)
                schedule.searching = false
                schedule.search = ""
            }
            if mode == .day {
                let empty = ScheduleStore(provider: runtime.engine, defaults: nil, clock: { schedule.now })
                await empty.load(accountIDs: auth.accounts.map(\.id), discover: true)
                guard empty.disconnected.count == 2 else { throw Failure("Expected mail-only accounts") }
                ui.activeCategory = "Updates"
                for calendar in [true, false] {
                    ui.showsCalendar = calendar
                    let shell = MailWindowSplit(showsSidebar: .constant(true)) {
                        SidebarView(store: store, ui: ui, account: auth.activeAccount, schedule: empty, auth: auth)
                            .environment(avatars).environment(\.colorScheme, .light)
                    } detail: {
                        if calendar {
                            ScheduleView(schedule: empty, auth: auth, leadingInset: 16)
                        } else {
                            ThreadListView(store: store, ui: ui, titlebarLeadingInset: 16)
                                .environment(avatars).environment(\.colorScheme, .light)
                        }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    let host = NSHostingView(rootView: shell)
                    host.sizingOptions = []
                    host.appearance = window.appearance
                    window.contentView = host
                    window.setFrame(size, display: false)
                    try await Task.sleep(for: .milliseconds(240))
                    host.layoutSubtreeIfNeeded()
                    let name = calendar ? "setup" : "mail"
                    try capture(host, into: output.appendingPathComponent("calendar-\(name)-light.png"), dark: false)
                    try runSafetyCheck()
                }
            }
            window.contentView = nil
        }
        print("Calendar day, week, month, agenda, range selection, reschedule, open invite and dismiss focused editor.")
    }

    private static func soak(store: MailStore, table: NSTableView, owner: MailboxTable.Coordinator,
                             model: () -> MailboxTable, account: Account) async throws {
        var elapsed = [Double]()
        let clock = ContinuousClock()
        let ids = Array(model().rows.ids.prefix(5))
        guard ids.count == 5 else { throw Failure("Missing soak fixtures") }
        for i in 0..<200 {
            let offset = i % ids.count
            owner.apply(model())
            guard let row = table.view(atColumn: 0, row: offset + 1, makeIfNecessary: true) else {
                throw Failure("Mailbox row disappeared during soak")
            }
            let start = clock.now
            let limit = start.advanced(by: .seconds(5))
            guard row.accessibilityPerformPress(), store.openedThreadID == ids[offset] else {
                throw Failure("Unexpected selection during soak")
            }
            while store.openedMessages.isEmpty && clock.now < limit { try await Task.sleep(for: .milliseconds(1)) }
            guard !store.openedMessages.isEmpty else { throw Failure("Message load timed out") }
            let revision = store.openedDocumentRevision
            let meta = ReadingPaneRenderMetadata.make(
                threadID: ids[offset], revision: revision, accountID: account.id, messages: store.openedMessages,
                fallbackHTML: "", attachmentsByMessageID: Dictionary(uniqueKeysWithValues: store.openedMessages.map {
                    ($0.id, store.attachments(forMessage: $0.id))
                })
            )
            let input = meta.documentRenderInput(remoteImages: false, darkMode: false, currentUserEmail: account.email)
            let document = await EmailDocumentRenderCache.shared.document(
                for: input, assetKey: meta.documentAssetKey(remoteImages: false, darkMode: false)
            )
            let body = EmailBodyWebView(document: document, contentHeight: .constant(120), presentationID: ids[offset])
            let coordinator = body.makeCoordinator()
            let web = body.makeWebView(coordinator: coordinator)
            defer { EmailBodyWebView.dismantleNSView(web, coordinator: coordinator) }
            web.setFrameSize(NSSize(width: 900, height: 640))
            while !WebKitWarmer.shared.isReadable(document, surface: .reading), clock.now < limit {
                try await Task.sleep(for: .milliseconds(1))
            }
            guard web.url == document.entryURL, WebKitWarmer.shared.isReadable(document, surface: .reading),
                  store.openedThreadID == ids[offset], revision == store.openedDocumentRevision else {
                throw Failure("Unconfirmed document at open \(i + 1)")
            }
            let duration = start.duration(to: clock.now).components
            elapsed.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            store.presentedMessage(accountID: account.id, threadID: ids[offset], revision: revision)
            store.closeThread()
            if (i + 1).isMultiple(of: 25) {
                let mb = ZenBenchRunner.residentMegabytes()
                print(String(format: "After %d opens, runner footprint %.1f MiB (excludes WebKit helpers)", i + 1, mb))
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        let warm = elapsed.dropFirst(ids.count).sorted()
        print(String(format: "After five opens, %d warm opens, p50 %.1f ms, p95 %.1f ms, max %.1f ms",
                     warm.count, warm[warm.count / 2], warm[Int(ceil(Double(warm.count) * 0.95)) - 1], warm.last ?? 0))
    }

    /// Capture the actual sample message pixels. Never promote snapshots to references here.
    private static func captureReader(store: MailStore, threadID: String, account: Account, output: URL) async throws {
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID, revision: store.openedDocumentRevision, accountID: account.id,
            messages: store.openedMessages, fallbackHTML: "", attachmentsByMessageID:
                Dictionary(uniqueKeysWithValues: store.openedMessages.map { ($0.id, store.attachments(forMessage: $0.id)) })
        )
        // A hidden WebKit view can defer animation frames when resizing an already
        // loaded document. Mount a distinct document at each viewport size.
        for (width, dark) in [(900, false), (480, true), (480, false)] {
            // Exercise the reader default and its opt-out with the same self-contained mail.
            let input = metadata.documentRenderInput(
                remoteImages: width == 900 && AppUI().loadRemoteImages, darkMode: dark, currentUserEmail: account.email
            )
            let document = await EmailDocumentRenderCache.shared.document(for: input)
            let body = EmailBodyWebView(document: document, contentHeight: .constant(120), presentationID: threadID)
            let owner = body.makeCoordinator()
            WebKitWarmer.shared.webView(for: .reading).setFrameSize(NSSize(width: width, height: 900))
            let web = body.makeWebView(coordinator: owner)
            defer { EmailBodyWebView.dismantleNSView(web, coordinator: owner) }
            for _ in 0..<250 {
                if WebKitWarmer.shared.isReadable(document, surface: .reading) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard WebKitWarmer.shared.isReadable(document, surface: .reading), web.url == document.entryURL,
                  store.openedThreadID == threadID else { throw Failure("Wrong document for \(threadID)") }
            // The ready signal precedes layout updates caused by a narrower reader.
            let height = try await settledHeight(of: web, width: width)
            web.setFrameSize(NSSize(width: width, height: height))
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = true
            let image = try await web.takeSnapshot(configuration: config)
            let file = output.appendingPathComponent("\(threadID)-\(width)-\(dark ? "dark" : "light").png")
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure("No reader PNG") }
            try png.write(to: file, options: .atomic)
            print("Captured \(file.lastPathComponent), \(height) pt")
            if threadID == "html-quote-chain", width == 900 {
                let toggle = """
                    document.querySelector('.zen-msg-latest iframe').contentDocument.querySelector('.zen-quoted-history-toggle').click()
                    """
                _ = try await web.evaluateJavaScript(toggle)
                let expanded = try await settledHeight(of: web, width: width)
                _ = try await web.evaluateJavaScript(toggle)
                let restored = try await settledHeight(of: web, width: width)
                guard expanded > height, abs(restored - height) <= 2 else {
                    throw Failure("Quote did not resize from \(height) to \(expanded) and back (\(restored))")
                }
                print("Quoted history in WebKit grew and returned to its original height")
            }
        }
    }

    private static func compareReader(in output: URL, references: URL) throws {
        let samples = ["html-newsletter-480-light", "html-receipt-480-dark", "html-dashboard-900-light",
                       "html-international-480-dark", "html-quote-chain-900-light", "html-layout-stress-480-light"]
        for sample in samples {
            let name = sample + ".png"
            let actual = try Data(contentsOf: output.appendingPathComponent(name))
            let baseline = try Data(contentsOf: references.appendingPathComponent(name))
            guard actual == baseline else { throw Failure("Reader mismatch in \(name)") }
        }
        print("All six WebKit reader goldens match.")
    }

    private static func settledHeight(of web: WKWebView, width: Int) async throws -> Int {
        var previous = 0
        var stable = 0
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(40))
            let size: Any = try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript("""
                    await document.fonts.ready;
                    if (innerWidth !== width) return 0;
                    const frame = document.querySelector('.zen-msg-latest iframe[src]');
                    const body = frame?.contentDocument?.body;
                    if (!body || !body.innerText.trim()) return 0;
                    await frame.contentDocument.fonts.ready;
                    if (Math.abs(Math.max(72, body.scrollHeight, body.offsetHeight) - frame.clientHeight) > 2) return 0;
                    const images = body.querySelectorAll('img[src^="data:image/"]');
                    if (Array.from(images).some(image => !image.complete || image.naturalWidth === 0)) return 0;
                    return Math.ceil(document.body.getBoundingClientRect().height);
                    """, arguments: ["width": width], in: nil, in: .defaultClient) { continuation.resume(with: $0) }
            }
            guard let height = (size as? NSNumber)?.intValue, (1...3600).contains(height) else {
                stable = 0
                continue
            }
            stable = height == previous ? stable + 1 : 0
            if stable >= 3 { return height }
            previous = height
        }
        throw Failure("Unstable sample message layout at \(width) pt")
    }

    private static func readNewsletter(
        store: MailStore, threadID: String, account: Account, interruptWith other: MailThread? = nil
    ) async throws {
        guard store.openedThread?.isUnread == true else { throw Failure("Marked read before WebKit") }
        let revision = store.openedDocumentRevision
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID, revision: revision, accountID: account.id, messages: store.openedMessages,
            fallbackHTML: "", attachmentsByMessageID: Dictionary(uniqueKeysWithValues: store.openedMessages.map {
                ($0.id, store.attachments(forMessage: $0.id))
            })
        )
        let input = metadata.documentRenderInput(remoteImages: false, darkMode: false, currentUserEmail: account.email)
        let document = await EmailDocumentRenderCache.shared.document(for: input)
        let body = EmailBodyWebView(document: document, contentHeight: .constant(120), presentationID: threadID, onPresented: {
            store.presentedMessage(accountID: account.id, threadID: threadID, revision: revision)
        })
        let owner = body.makeCoordinator()
        let web = body.makeWebView(coordinator: owner)
        defer { EmailBodyWebView.dismantleNSView(web, coordinator: owner) }
        web.setFrameSize(NSSize(width: 900, height: 640))
        if let other {
            store.open(other)
            for _ in 0..<250 {
                if WebKitWarmer.shared.isReadable(document, surface: .reading) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            await Task.yield()
            guard WebKitWarmer.shared.isReadable(document, surface: .reading),
                  store.openedThread?.id == other.id, store.openedThread?.isUnread == true,
                  store.threads.first(where: { $0.id == threadID })?.isUnread == true else {
                throw Failure("Late newsletter presentation affected the active conversation")
            }
            print("Switching to the receipt before WebKit finishes keeps both conversations unread")
            return
        }
        for _ in 0..<250 {
            if store.openedThread?.isUnread == false { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard store.openedThread?.isUnread == false, web.url == document.entryURL,
              WebKitWarmer.shared.isReadable(document, surface: .reading) else {
            throw Failure("No confirmed sample presentation. Revision \(revision) → \(store.openedDocumentRevision), " +
                          "matching URL \(web.url == document.entryURL), ready \(WebKitWarmer.shared.isReadable(document, surface: .reading))")
        }
        print("Unread until WebKit confirmed the newsletter body")
    }

    private static func cells(_ table: NSTableView, count: Int) throws -> [String] {
        var ids: [String] = []
        var bottom: CGFloat = 0
        for index in 0..<table.numberOfRows {
            guard let view = table.view(atColumn: 0, row: index, makeIfNecessary: true) else { continue }
            let id = view.accessibilityIdentifier()
            guard id.hasPrefix("thread-row.") else { continue }
            let bounds = table.rect(ofRow: index)
            guard bounds.minY >= bottom, bounds.height == 38, bounds.width > 300 else {
                throw Failure("Invalid conversation geometry \(bounds)")
            }
            view.layoutSubtreeIfNeeded()
            let fields = view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
            guard fields.count >= 3, fields.allSatisfy({
                $0.maximumNumberOfLines == 1 && $0.frame.width > 0 && abs($0.frame.midY - view.bounds.midY) <= 1
            }) else {
                throw Failure("Conversation \(id) did not fit on one line at \(bounds.width) pt")
            }
            bottom = bounds.maxY
            ids.append(String(id.dropFirst("thread-row.".count)))
            if ids.count == count { break }
        }
        return ids
    }

    private final class SideBackground: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor(ZenPalette.bgSecondary).setFill()
            bounds.fill()
        }
    }

    private static func capture(_ view: NSView, into file: URL, dark: Bool, content: (NSImage, NSRect)? = nil) throws {
        let bounds = view.bounds
        // Choose the drawing space before AppKit paints. Otherwise a window
        // inherits the attached display's ICC profile, even while offscreen.
        let space: NSColorSpace = view.window == nil ? .genericRGB : .displayP3
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds)?.retagging(with: space) else {
            throw Failure("No bitmap")
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let scroll = view as? NSScrollView {
                scroll.drawsBackground = true
                scroll.backgroundColor = ZenPalette.bgPrimaryNS
            }
            view.cacheDisplay(in: bounds, to: rep)
            if let (image, rect) = content, let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                image.draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw Failure("No PNG data")
        }
        try data.write(to: file, options: .atomic)
    }
}
#endif
