// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
import SwiftUI

extension OffscreenGoldens {
    static func exerciseCalendar(runtime: SwiftMailRuntime, store: MailStore, avatars: AvatarStore,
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
                try exerciseWeek(view, window, schedule, dark, output)
                try await exerciseEventPanel(window, schedule, auth, dark, output)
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
                try await exerciseCalendarSetup(
                    window, size, runtime, store, schedule, auth, avatars, ui, output
                )
            }
            window.contentView = nil
        }
        print("Calendar day, week, month, agenda, range selection, reschedule, open invite and dismiss focused editor.")
    }

    private static func exerciseWeek(
        _ view: NSView, _ window: NSWindow, _ schedule: ScheduleStore, _ dark: Bool, _ output: URL
    ) throws {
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
    }

    private static func exerciseEventPanel(
        _ window: NSWindow, _ schedule: ScheduleStore, _ auth: AuthState, _ dark: Bool, _ output: URL
    ) async throws {
        let panel = NSHostingView(rootView: ScheduleEventPanel(schedule: schedule, accounts: auth.accounts)
            .environment(\.colorScheme, dark ? .dark : .light).background(AppPalette.bgSecondary))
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
        schedule.dismiss()
    }

    private static func exerciseCalendarSetup(
        _ window: NSWindow, _ size: NSRect, _ runtime: SwiftMailRuntime, _ store: MailStore,
        _ schedule: ScheduleStore, _ auth: AuthState, _ avatars: AvatarStore, _ ui: AppUI, _ output: URL
    ) async throws {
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
}
#endif
