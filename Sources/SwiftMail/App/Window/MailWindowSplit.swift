// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

private final class MailSplitView: NSSplitView {
    override var dividerColor: NSColor { AppPalette.borderSolidNS }
}

/// AppKit owns the divider. Each side keeps the same hosting controller
/// across account switches, toolbar updates and reader transitions.
struct MailWindowSplit<Navigation: View, Detail: View>: NSViewControllerRepresentable {
    @Binding var showsSidebar: Bool
    @ViewBuilder let navigation: () -> Navigation
    @ViewBuilder let detail: () -> Detail

    func makeNSViewController(context: Context) -> Controller {
        Controller(navigation: navigation(), detail: detail(), visible: $showsSidebar)
    }

    func updateNSViewController(_ controller: Controller, context: Context) {
        controller.sidebar.rootView = navigation()
        controller.content.rootView = detail()
        controller.applyVisibility($showsSidebar)
    }

    @MainActor
    final class Controller: NSSplitViewController {
        let sidebar: NSHostingController<Navigation>
        let content: NSHostingController<Detail>
        private var visible: Binding<Bool>
        private var ready = false

        init(navigation: Navigation, detail: Detail, visible: Binding<Bool>) {
            self.sidebar = NSHostingController(rootView: navigation)
            self.content = NSHostingController(rootView: detail)
            self.visible = visible
            super.init(nibName: nil, bundle: nil)
            sidebar.sizingOptions = []
            content.sizingOptions = []
            // Both panes reserve their own title-bar row. A second safe-area
            // inset here would leave the top of the sidebar uncovered.
            sidebar.safeAreaRegions = []
            content.safeAreaRegions = []
            splitView = MailSplitView()
            splitView.isVertical = true
            splitView.dividerStyle = .thin
            // The sidebar role gives AppKit ownership of the full-height glass.
            let nav = NSSplitViewItem(sidebarWithViewController: sidebar)
            nav.minimumThickness = 180
            nav.maximumThickness = 280
            nav.holdingPriority = .init(rawValue: 260)
            nav.canCollapseFromWindowResize = false
            let body = NSSplitViewItem(viewController: content)
            body.minimumThickness = 480
            addSplitViewItem(nav)
            addSplitViewItem(body)
            let preferred = sidebar.view.widthAnchor.constraint(equalToConstant: LayoutMetrics.sidebarWidth)
            preferred.priority = .init(rawValue: 249)
            preferred.isActive = true
            splitView.autosaveName = "SwiftMail.MailWindow"
            applyVisibility(visible)
            ready = true
        }
        required init?(coder: NSCoder) { fatalError("Programmatic mail window") }

        func applyVisibility(_ binding: Binding<Bool>) {
            visible = binding
            guard let nav = splitViewItems.first, nav.isCollapsed == binding.wrappedValue else { return }
            nav.isCollapsed = !binding.wrappedValue
        }

        override func splitViewDidResizeSubviews(_ notification: Notification) {
            super.splitViewDidResizeSubviews(notification)
            guard ready, let nav = splitViewItems.first, visible.wrappedValue == nav.isCollapsed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let nav = self.splitViewItems.first,
                      self.visible.wrappedValue == nav.isCollapsed else { return }
                self.visible.wrappedValue = !nav.isCollapsed
            }
        }
    }
}

// Mailbox actions stay in the responder chain. The label editor and
// account footer remain separate so they can keep their existing bindings.
struct MailboxNavigation: NSViewRepresentable {
    let active: Mailbox?
    let unreadCount: Int
    let navigate: (Mailbox) -> Void

    static var height: CGFloat { CGFloat(Mailbox.allCases.count) * 35 - 1 }

    func makeNSView(context: Context) -> Group { Group(model: self) }

    func updateNSView(_ group: Group, context: Context) {
        group.apply(self, enabled: context.environment.isEnabled, animate: context.environment.decorativeMotionAllowed)
    }

    final class Group: NSView {
        private let items = Mailbox.allCases.map { Item(mailbox: $0) }

        init(model: MailboxNavigation) {
            super.init(frame: .zero)
            setAccessibilityRole(.group)
            setAccessibilityLabel("Mailboxes")
            for item in items { addSubview(item) }
            apply(model)
        }
        required init?(coder: NSCoder) { fatalError("Programmatic navigation") }

        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            for (index, item) in items.enumerated() {
                item.frame = NSRect(x: 0, y: CGFloat(index) * 35, width: bounds.width, height: 34)
            }
        }

        func apply(_ model: MailboxNavigation, enabled: Bool = true, animate: Bool = false) {
            for item in items {
                item.navigate = model.navigate
                item.isEnabled = enabled
                item.update(selected: model.active == item.mailbox, unreadCount: model.unreadCount, animate: animate)
            }
        }
    }

    private final class Item: NSButton {
        let mailbox: Mailbox
        var navigate: ((Mailbox) -> Void)?
        private let symbol = NSImageView()
        private let name = NSTextField(labelWithString: "")
        private let badge = NSTextField(labelWithString: "")
        private var badgeCount = 0
        private var active = false
        private var hovered = false
        private var area: NSTrackingArea?

        init(mailbox: Mailbox) {
            self.mailbox = mailbox
            super.init(frame: .zero)
            isBordered = false
            title = ""
            target = self
            action = #selector(choose)
            setAccessibilityIdentifier("sidebar.mailbox." + mailbox.rawValue)
            setAccessibilityLabel(mailbox.title)
            name.font = .systemFont(ofSize: 14)
            name.stringValue = mailbox.title
            name.setAccessibilityElement(false)
            symbol.setAccessibilityElement(false)
            badge.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            badge.textColor = AppPalette.textMutedNS
            badge.alignment = .right
            badge.setAccessibilityElement(false)
            addSubview(badge)
            addSubview(name)
            addSubview(symbol)
        }
        required init?(coder: NSCoder) { fatalError("Programmatic mailbox") }

        override func layout() {
            super.layout()
            symbol.frame = NSRect(x: 8, y: 7, width: 20, height: 20)
            name.frame = NSRect(x: 39, y: 8, width: max(0, bounds.width - (badgeCount > 0 ? 105 : 45)), height: 19)
            badge.frame = NSRect(x: bounds.width - 68, y: 9, width: 56, height: 17)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            super.hitTest(point) == nil ? nil : self
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                          owner: self, userInfo: nil)
            addTrackingArea(tracking)
            area = tracking
        }

        override func mouseEntered(with event: NSEvent) { hovered = true; recolor() }
        override func mouseExited(with event: NSEvent) { hovered = false; recolor() }

        func update(selected: Bool, unreadCount: Int, animate: Bool) {
            let hadBadge = badgeCount > 0
            if mailbox == .inbox, badgeCount != unreadCount {
                badgeCount = unreadCount
                badge.stringValue = unreadCount > 0 ? unreadCount.formatted() : ""
                needsLayout = true
                toolTip = unreadCount > 0 ? "\(unreadCount) unread" : nil
                setAccessibilityValue(toolTip)
            }
            let hasBadge = badgeCount > 0
            guard symbol.image == nil || active != selected || hadBadge != hasBadge else { return }
            let newlySelected = selected && !active && symbol.image != nil
            active = selected
            setAccessibilitySelected(selected)
            name.font = .systemFont(ofSize: 14, weight: active ? .semibold : .regular)
            let icon = mailbox.systemImage
            let image = NSImage(systemSymbolName: selected ? icon + ".fill" : icon, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            let configured = image?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            if animate, newlySelected, let configured {
                symbol.setSymbolImage(configured, contentTransition: .replace, options: .speed(2))
            } else {
                symbol.image = configured
            }
            recolor()
        }

        private func recolor() {
            let color = NSColor(active || hovered ? AppPalette.textPrimary : AppPalette.textSecondary)
            name.textColor = color
            symbol.contentTintColor = color
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            if active || hovered || isHighlighted {
                NSColor(active ? AppPalette.navActive : AppPalette.bgHover).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: LayoutMetrics.navigationRadius,
                             yRadius: LayoutMetrics.navigationRadius).fill()
            }
        }

        @objc private func choose() { navigate?(mailbox) }

        override func accessibilityPerformPress() -> Bool {
            guard isEnabled, !isHiddenOrHasHiddenAncestor, let action else { return false }
            return sendAction(action, to: target)
        }
    }
}
