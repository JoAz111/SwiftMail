// SPDX-License-Identifier: MIT

#if ZENMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
import WebKit
import SwiftUI

extension OffscreenGoldens {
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

    static func exerciseCompact(_ runtime: ZenMailRuntime, account: Account, avatars: AvatarStore,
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
            let session = CompactSession(
                window: window, view: view, store: store, ui: ui,
                inbox: inbox, first: first, dark: dark, output: output
            )
            try await session.checkInbox()
            try await session.checkThread()
            try await session.checkZenAndCompose()
        }
        print("Compact inbox → reader → long conversation → back → Zen → skip → compose → narrow inbox")
    }

    @MainActor
    private struct CompactSession {
        let window: NSWindow
        let view: NSView
        let store: MailStore
        let ui: AppUI
        let inbox: [MailThread]
        let first: MailThread
        let dark: Bool
        let output: URL

        var web: WKWebView { WebKitWarmer.shared.webView(for: .reading) }

        let readable = """
            document.querySelector('.zen-msg-latest iframe[src]')?.contentDocument?.body.innerText.trim().length > 0
            """

        func shot(_ state: String, delay: Int = 280, web: WKWebView? = nil) async throws {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(delay))
            view.layoutSubtreeIfNeeded()
            try OffscreenGoldens.runSafetyCheck()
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
            try OffscreenGoldens.capture(view, into: output.appendingPathComponent(name), dark: dark, content: content)
        }

        func findTable(_ parent: NSView) -> NSTableView? {
            if let table = parent as? NSTableView, table.numberOfRows > 1 { return table }
            for child in parent.subviews { if let match = findTable(child) { return match } }
            return nil
        }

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

        func checkInbox() async throws {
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
        }

        func checkThread() async throws {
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
        }

        func checkZenAndCompose() async throws {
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
    }
}
#endif
