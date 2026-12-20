// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A drag is valid only during its local AppKit session. No sender, mail,
/// account or conversation identifier goes on the pasteboard.
@MainActor
enum MailboxDrag {
    static let type = UTType(importedAs: "app.zenmail.conversation")
    static let pasteboardType = NSPasteboard.PasteboardType(type.identifier)
    static var apply: ((String) -> Bool)?
}

/// Native row reuse, scrolling and selection over the same bounded mail projection
/// as the keyboard router. No row owns a subscription to the application stores.
@MainActor
struct MailboxTable: NSViewRepresentable {
    let rows: ThreadListRows
    let scope: String
    let mailbox: Mailbox
    let selectedID: String?
    let selectedIDs: Set<String>
    let revealID: String?
    let draftIDs: Set<String>
    let isPresented: Bool
    let store: MailStore
    let avatars: AvatarStore
    let darkMode: Bool
    var remoteImages = false
    var motionAllowed = false
    let open: (MailThread) -> Void
    var snooze: ((MailThread) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        makeScrollView(owner: context.coordinator)
    }

    func makeScrollView(owner: Coordinator) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        let table = ConversationTableView()
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnSelection = false
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.floatsGroupRows = false
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("conversation"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 100
        table.addTableColumn(column)
        table.setAccessibilityLabel("Conversations")
        table.autoresizingMask = [.width]
        scroll.documentView = table
        owner.table = table
        table.target = owner
        table.action = #selector(Coordinator.activate(_:))
        table.delegate = owner
        table.dataSource = owner
        table.makeContextMenu = { [weak owner] in owner?.menu(for: $0) }
        let center = NotificationCenter.default
        center.addObserver(owner, selector: #selector(Coordinator.boundsChanged),
                           name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        center.addObserver(owner, selector: #selector(Coordinator.didStart),
                           name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        center.addObserver(owner, selector: #selector(Coordinator.didEnd),
                           name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.apply(self)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.table?.delegate = nil
        coordinator.table?.dataSource = nil
        coordinator.table?.target = nil
        coordinator.table = nil
    }

    fileprivate enum Entry: Equatable {
        case heading(String)
        case mail(ThreadListRowPresentation, draft: Bool)
        var id: String {
            switch self {
            case .heading(let name): return "heading:" + name
            case .mail(let row, _): return row.id
            }
        }
        var thread: MailThread? {
            if case .mail(let row, _) = self { return row.thread }
            return nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        private var parent: MailboxTable
        fileprivate weak var table: ConversationTableView?
        private var entries: [Entry] = []
        private var indices: [String: Int] = [:]
        private var applying = false
        private var reporting = false
        private var lastVisible = Set<String>()
        private var lastOrigin: CGFloat = 0
        private var liveScrolling = false

        init(_ parent: MailboxTable) { self.parent = parent }

        func apply(_ next: MailboxTable) {
            guard let table else { return }
            let switched = parent.scope != next.scope
            let entered = !parent.isPresented && next.isPresented
            let requested = next.revealID != parent.revealID
            let changed = entries.isEmpty || switched || next.rows != parent.rows || next.draftIDs != parent.draftIDs
            let report = changed || entered || next.darkMode != parent.darkMode || next.remoteImages != parent.remoteImages
            parent = next
            applying = true
            defer { applying = false }
            if changed {
                let old = entries
                let origin = table.visibleRect.minY
                let top = table.rows(in: table.visibleRect).location
                let anchor = old.indices.contains(top) ? old[top].id : nil
                let offset = anchor == nil ? 0 : origin - table.rect(ofRow: top).minY
                var updated = [Entry]()
                for section in next.rows.sections {
                    updated.append(.heading(section.bucket))
                    updated += section.rows.map { .mail($0, draft: next.draftIDs.contains($0.id)) }
                }
                entries = updated
                if switched || old.map(\.id) != updated.map(\.id) {
                    indices.removeAll(keepingCapacity: true)
                    for (index, item) in updated.enumerated() where item.thread != nil {
                        indices[item.id] = index
                    }
                    table.reloadData()
                    if switched {
                        table.scroll(.zero)
                    } else if let anchor, let index = updated.firstIndex(where: { $0.id == anchor }) {
                        table.scroll(NSPoint(x: 0, y: max(0, table.rect(ofRow: index).minY + offset)))
                    }
                } else {
                    // Stable IDs keep the live button and its accessibility focus.
                    // Offscreen views pick up the new entry when AppKit requests them.
                    for i in updated.indices where old[i] != updated[i] {
                        guard case .mail(let value, let draft) = updated[i],
                              let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? MailboxCell
                        else { continue }
                        cell.configure(value, draft: draft, avatars: next.avatars)
                        if next.motionAllowed, next.isPresented, !entered, !liveScrolling,
                           value.thread.isStarred, old[i].thread?.isStarred == false,
                           next.store.hasPendingStarChange(for: value.id) {
                            cell.confirmStar()
                        }
                    }
                }
            }
            let actions = canAct
            table.enumerateAvailableRowViews { row, _ in (row as? MailboxRow)?.canAct = actions }
            table.allowsMultipleSelection = next.store.allowsInboxTriage
            let selection = next.selectedIDs.isEmpty ? next.selectedID.map { Set([$0]) } ?? [] : next.selectedIDs
            let desired = IndexSet(selection.compactMap { indices[$0] })
            if desired != table.selectedRowIndexes {
                table.selectRowIndexes(desired, byExtendingSelection: false)
            }
            if next.isPresented, requested || entered, let id = next.selectedID, let i = indices[id] {
                table.scrollRowToVisible(i)
            }
            if report {
                lastVisible.removeAll()
                boundsChanged()
            }
        }

        @objc func didStart() { liveScrolling = true }
        @objc func didEnd() {
            liveScrolling = false
            parent.store.threadListScrollPhaseChanged(isIdle: true, velocityY: nil)
            boundsChanged()
        }

        @objc func boundsChanged() {
            guard !reporting else { return }
            reporting = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reporting = false
                self.reportViewport()
            }
        }

        private func reportViewport() {
            guard let table, table.window != nil, parent.isPresented else { return }
            let range = table.rows(in: table.visibleRect)
            guard range.location != NSNotFound, range.length > 0 else { return }
            let visible = Set((range.location..<min(NSMaxRange(range), entries.count)).compactMap {
                entries[$0].thread?.id
            })
            guard visible != lastVisible else { return }
            lastVisible = visible
            let y = table.visibleRect.minY
            parent.store.threadListScrollPhaseChanged(isIdle: !liveScrolling, velocityY: y - lastOrigin)
            lastOrigin = y
            let candidates = parent.store.threadListViewportChanged(visibleThreadIDs: visible)
            parent.store.prefetchThreadListViewport(candidates, darkMode: parent.darkMode, remoteImages: parent.remoteImages)
            parent.avatars.prefetchThreadListViewport(candidates)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard parent.isPresented, entries[safe: row]?.thread != nil else { return nil }
            let item = NSPasteboardItem()
            item.setData(Data(), forType: MailboxDrag.pasteboardType)
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint, forRowIndexes rows: IndexSet) {
            let ids = rows.compactMap { entries[safe: $0]?.thread?.id }
            let scope = parent.scope
            let account = parent.store.visibleAccountID
            MailboxDrag.apply = { [weak self] labelID in
                guard let self, self.table != nil, self.parent.isPresented, self.parent.scope == scope,
                      let account, self.parent.store.visibleAccountID == account,
                      let label = self.parent.store.userLabels.first(where: { $0.id == labelID }),
                      !ids.isEmpty, ids.allSatisfy({ self.indices[$0] != nil }) else { return false }
                for id in ids { self.parent.store.setLabel(label, applied: true, threadID: id) }
                return true
            }
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            MailboxDrag.apply = nil
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            entries.indices.contains(row) && entries[row].thread != nil
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            ZenMetrics.rowMinHeight
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            guard entries[row].thread != nil else { return nil }
            let id = NSUserInterfaceItemIdentifier("mail.background")
            let view = tableView.makeView(withIdentifier: id, owner: self) as? MailboxRow ?? MailboxRow()
            view.identifier = id
            view.canAct = canAct
            return view
        }

        private var canAct: Bool {
            parent.isPresented && parent.store.allowsInboxTriage && parent.selectedIDs.isEmpty
                && parent.snooze != nil && parent.store.openedThreadID == nil
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            switch entries[row] {
            case .heading(let title):
                let id = NSUserInterfaceItemIdentifier("mail.section")
                let view = tableView.makeView(withIdentifier: id, owner: self) as? MailboxHeading ?? MailboxHeading()
                view.identifier = id
                view.configure(title, date: entries[safe: row + 1]?.thread?.date)
                return view
            case .mail(let value, let draft):
                let id = NSUserInterfaceItemIdentifier("mail.item")
                let view = tableView.makeView(withIdentifier: id, owner: self) as? MailboxCell ?? MailboxCell()
                view.identifier = id
                view.configure(value, draft: draft, avatars: parent.avatars)
                let threadID = value.id
                view.performQuickAction = { [weak self] action in
                    guard let self, self.parent.isPresented, self.parent.selectedIDs.isEmpty,
                          let index = self.indices[threadID], let thread = self.entries[index].thread,
                          self.parent.store.allowsInboxTriage, self.parent.store.openedThreadID == nil
                    else { return }
                    let store = self.parent.store
                    switch action {
                    case .archive: _ = store.archiveThread(id: threadID)
                    case .snooze: self.parent.snooze?(thread)
                    case .read:
                        if thread.isUnread { _ = store.markThreadRead(id: threadID) }
                        else { _ = store.markThreadUnread(id: threadID) }
                    case .trash: _ = store.trashThread(id: threadID)
                    }
                }
                view.onOpen = { [weak self] in self?.open(id: threadID) }
                view.onStar = { [weak self] in
                    guard let self, self.parent.isPresented else { return }
                    self.parent.store.toggleStarred(threadID: threadID)
                }
                return view
            }
        }

        func tableViewSelectionDidChange(_ note: Notification) {
            guard !applying, parent.isPresented, let table else { return }
            let threads = table.selectedRowIndexes.compactMap { entries[safe: $0]?.thread }
            let store = parent.store
            if threads.count > 1 {
                store.setBulkSelection(Set(threads.map(\.id)), anchor: threads.first?.id)
            } else {
                store.clearBulkSelection()
                if let thread = threads.first { store.select(thread) }
            }
        }

        @objc func activate(_ sender: NSTableView) {
            guard parent.isPresented, let item = entries[safe: sender.clickedRow]?.thread,
                  sender.numberOfSelectedRows == 1,
                  NSEvent.modifierFlags.intersection([.shift, .command, .control]).isEmpty else { return }
            open(id: item.id)
        }

        private func open(id: String) {
            guard parent.isPresented, let i = indices[id], let thread = entries[i].thread else { return }
            parent.open(thread)
        }

        fileprivate func menu(for index: Int) -> NSMenu? {
            guard let thread = entries[safe: index]?.thread, parent.isPresented else { return nil }
            let menu = NSMenu()
            let scope = parent.scope
            func add(_ name: String, _ body: @escaping (MailStore, String) -> Void) {
                menu.addItem(MailboxMenuItem(name) { [weak self] in
                    guard let self, self.parent.scope == scope, self.indices[thread.id] != nil else { return }
                    body(self.parent.store, thread.id)
                })
            }
            add("Open") { [weak self] _, id in self?.open(id: id) }
            add(thread.isStarred ? "Unstar" : "Star") { _ = $0.toggleStarred(threadID: $1) }
            add(thread.isUnread ? "Mark Read" : "Mark Unread") { store, id in
                if thread.isUnread { _ = store.markThreadRead(id: id) }
                else { _ = store.markThreadUnread(id: id) }
            }
            if parent.store.allowsInboxTriage { add("Archive") { _ = $0.archiveThread(id: $1) } }
            if !parent.store.userLabels.isEmpty {
                let labels = NSMenu()
                for label in parent.store.userLabels {
                    let item = MailboxMenuItem(label.name) { [weak self] in
                        guard let self, self.parent.scope == scope, self.indices[thread.id] != nil,
                              let current = self.parent.store.userLabels.first(where: { $0.id == label.id })
                        else { return }
                        let store = self.parent.store
                        store.setLabel(current, applied: !store.isLabelApplied(current, to: thread.id), threadID: thread.id)
                    }
                    item.state = parent.store.isLabelApplied(label, to: thread.id) ? .on : .off
                    labels.addItem(item)
                }
                menu.addItem(withTitle: "Labels", action: nil, keyEquivalent: "").submenu = labels
            }
            menu.addItem(.separator())
            switch parent.mailbox {
            case .drafts: add("Delete Draft") { _ = $0.deleteDraftThread(threadID: $1) }
            case .trash: add("Move to Inbox") { _ = $0.untrashThread(id: $1) }
            default:
                if parent.mailbox == .spam { add("Not Spam") { _ = $0.unmarkSpamThread(id: $1) } }
                else { add("Mark as Spam") { _ = $0.markSpamThread(id: $1) } }
                add("Move to Trash") { _ = $0.trashThread(id: $1) }
            }
            return menu
        }
    }
}

private final class ConversationTableView: NSTableView {
    var makeContextMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        makeContextMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

private final class MailboxMenuItem: NSMenuItem {
    let invoke: () -> Void
    init(_ name: String, invoke: @escaping () -> Void) {
        self.invoke = invoke
        super.init(title: name, action: #selector(performItem), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic menu item") }
    @objc private func performItem() { invoke() }
}

private final class MailboxHeading: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = ZenPalette.textMutedNS
        addSubview(title)
    }
    func configure(_ text: String, date: Date?) {
        let line = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: text == "Today" ? ZenPalette.calendarTimeNS : ZenPalette.textMutedNS
        ])
        if let date, text == "Today" || text == "Yesterday" {
            let day = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            line.append(NSAttributedString(string: "   " + day, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: ZenPalette.textMutedNS
            ]))
        }
        title.attributedStringValue = line
    }
    required init?(coder: NSCoder) { fatalError("Programmatic heading") }
    override func layout() {
        super.layout()
        title.frame = NSRect(x: 23, y: 10, width: max(0, bounds.width - 46), height: 18)
    }
}

private final class MailboxRow: NSTableRowView {
    var canAct = false { didSet {
        if canAct != oldValue && hovered { (view(atColumn: 0) as? MailboxCell)?.setQuickActions(hovered) }
    } }
    private var hovered = false {
        didSet {
            needsDisplay = true
            (view(atColumn: 0) as? MailboxCell)?.setQuickActions(hovered)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("Programmatic mailbox row") }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    private var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 9, dy: 0.5), xRadius: 6, yRadius: 6)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard !hovered || isSelected else {
            NSColor(ZenPalette.bgHover).setFill()
            shape.fill()
            return
        }
        guard !isSelected else { return }
        NSColor.separatorColor.withAlphaComponent(0.10).setFill()
        NSRect(x: 24, y: bounds.height - 0.5, width: max(0, bounds.width - 48), height: 0.5).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let shape = self.shape
        NSColor(isEmphasized ? ZenPalette.bgActive : ZenPalette.bgHover).setFill()
        shape.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            shape.stroke()
        }
    }
}

private enum RowAction: Int, CaseIterable {
    case archive, snooze, read, trash
}

private final class MailboxCell: NSTableCellView {
    var performQuickAction: ((RowAction) -> Void)?
    private var buttons: [NSButton] = []
    private var isUnread = false
    private var labelColor: ThreadListRowPresentation.UserLabel?
    private var canAct: Bool { (superview as? MailboxRow)?.canAct == true }

    func setQuickActions(_ visible: Bool) {
        let show = visible && canAct && bounds.width >= 530
        if show && buttons.isEmpty {
            for action in RowAction.allCases {
                let button = NSButton(title: "", target: self, action: #selector(quickAction(_:)))
                button.isBordered = false
                button.tag = action.rawValue
                button.imagePosition = .imageOnly
                button.contentTintColor = NSColor(ZenPalette.textSecondary)
                addSubview(button)
                buttons.append(button)
            }
        }
        for button in buttons { button.isHidden = !show }
        if show { updateButtons() }
        date.isHidden = show
        needsLayout = true
    }

    private func updateButtons() {
        for button in buttons {
            let title: String, symbol: String
            switch RowAction(rawValue: button.tag) {
            case .archive: (title, symbol) = ("Archive", "checkmark")
            case .snooze: (title, symbol) = ("Snooze", "clock")
            case .read: (title, symbol) = isUnread ? ("Mark read", "envelope.open") : ("Mark unread", "envelope")
            case .trash: (title, symbol) = ("Move to Trash", "trash")
            case nil: continue
            }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
    }

    @objc private func quickAction(_ button: NSButton) {
        guard canAct, let action = RowAction(rawValue: button.tag) else { return }
        performQuickAction?(action)
    }
    private let initials = NSTextField(labelWithString: "")
    private let photo = NSImageView()
    private let sender = NSTextField(labelWithString: "")
    private let unread = NSView()
    private let summary = NSTextField(labelWithString: "")
    private let labels = NSTextField(labelWithString: "")
    private var labelWidth: CGFloat = 0
    private let attachment = NSImageView()
    private let date = NSTextField(labelWithString: "")
    private var dateWidth: CGFloat = 54
    private let star = NSButton()
    private var lookup: Task<Void, Never>?
    var onStar: (() -> Void)?
    var onOpen: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for label in [initials, sender, summary, labels, date] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.cell?.truncatesLastVisibleLine = true
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        initials.alignment = .center
        initials.font = .systemFont(ofSize: 11, weight: .semibold)
        initials.textColor = .white
        summary.allowsExpansionToolTips = true
        labels.font = .systemFont(ofSize: 11, weight: .medium)
        labels.textColor = NSColor(ZenPalette.textSecondary)
        labels.lineBreakMode = .byTruncatingMiddle
        labels.alignment = .center
        labels.wantsLayer = true
        labels.layer?.cornerRadius = 4
        date.alignment = .right
        date.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        date.textColor = ZenPalette.rowMetadataNS
        for icon in [photo, unread, attachment] {
            icon.setAccessibilityElement(false)
            addSubview(icon)
        }
        addSubview(initials, positioned: .above, relativeTo: photo)
        photo.wantsLayer = true
        photo.layer?.cornerRadius = 11
        photo.layer?.masksToBounds = true
        unread.wantsLayer = true
        unread.layer?.cornerRadius = 3
        attachment.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)
        attachment.contentTintColor = ZenPalette.textMutedNS
        star.isBordered = false
        star.title = ""
        star.imagePosition = .imageOnly
        star.target = self
        star.action = #selector(toggleStar)
        addSubview(star)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic conversation") }

    override func prepareForReuse() {
        super.prepareForReuse()
        lookup?.cancel()
        lookup = nil
        star.layer?.removeAnimation(forKey: "star")
        setQuickActions(false)
        performQuickAction = nil
        onStar = nil
        onOpen = nil
        photo.image = nil
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let mid = bounds.midY
        if width < 530, date.isHidden { setQuickActions(false) }
        // Align subjects across rows and give them priority over optional labels.
        let senderX: CGFloat = 62
        let senderWidth = ZenMetrics.senderWidth(for: width)
        let subjectX = senderX + senderWidth + 12
        let dateX = width - 45 - (date.isHidden ? 132 : dateWidth)
        for (i, button) in buttons.enumerated() {
            button.frame = NSRect(x: dateX + CGFloat(i) * 32, y: mid - 14, width: 30, height: 28)
        }
        let labelEnd = dateX - 29
        let available = labelEnd - subjectX
        let labeledWidth = available - labelWidth - 10
        labels.isHidden = labelWidth == 0 || labeledWidth < ZenMetrics.minimumSubjectWidthWithLabel
        let subjectWidth = labels.isHidden ? available : labeledWidth
        unread.frame = NSRect(x: 15, y: mid - 3, width: 6, height: 6)
        photo.frame = NSRect(x: 29, y: mid - 11, width: 22, height: 22)
        initials.frame = NSRect(x: 27, y: mid - 8, width: 26, height: 16)
        sender.frame = NSRect(x: senderX, y: mid - 9, width: senderWidth, height: 18)
        summary.frame = NSRect(x: subjectX, y: mid - 9, width: max(0, subjectWidth), height: 18)
        labels.frame = NSRect(x: labelEnd - labelWidth, y: mid - 8, width: labelWidth, height: 16)
        attachment.frame = NSRect(x: dateX - 22, y: mid - 7, width: 14, height: 14)
        date.frame = NSRect(x: dateX, y: mid - 8, width: dateWidth, height: 16)
        star.frame = NSRect(x: width - 38, y: mid - 13, width: 26, height: 26)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        unread.layer?.backgroundColor = ZenPalette.unreadIndicatorNS.cgColor
        guard let labelColor else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = LabelColorPresentation.colors(for: labelColor.colorHex, seed: labelColor.name,
                                                   colorScheme: dark ? .dark : .light)
        let tone = NSColor(color.background)
        labels.layer?.backgroundColor = tone.withAlphaComponent(dark ? 0.17 : 0.13).cgColor
        labels.textColor = tone.blended(withFraction: dark ? 0.43 : 0.42, of: dark ? .white : .black)
    }

    func configure(_ value: ThreadListRowPresentation, draft: Bool, avatars: AvatarStore) {
        let thread = value.thread
        setAccessibilityIdentifier("thread-row." + value.id)
        setAccessibilityLabel(value.accessibilityLabel)
        setAccessibilityValue(value.accessibilityValue)
        let weight: NSFont.Weight = thread.isUnread ? .semibold : .regular
        isUnread = thread.isUnread
        if date.isHidden { updateButtons() }
        labelColor = value.userLabelPills.first
        let isDraft = draft || thread.isDraft
        let count = thread.messageCount > 1 ? "  \(thread.messageCount)" : ""
        let nameLine = NSMutableAttributedString(string: isDraft ? "Draft" : value.senderSummary, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5, weight: isDraft ? .semibold : weight),
            .foregroundColor: NSColor(isDraft ? ZenPalette.statusDraft :
                (thread.isUnread ? ZenPalette.textPrimary : ZenPalette.textSecondary))
        ])
        nameLine.append(NSAttributedString(string: count, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: ZenPalette.textMutedNS
        ]))
        sender.attributedStringValue = nameLine
        sender.lineBreakMode = thread.messageCount > 1 ? .byTruncatingMiddle : .byTruncatingTail
        sender.toolTip = thread.messageCount > 1 ? thread.senderSummary : thread.senderEmail
        updateColors()
        unread.isHidden = !thread.isUnread
        attachment.isHidden = !value.hasAttachments
        date.stringValue = value.dateLabel
        dateWidth = min(104, max(54, date.intrinsicContentSize.width.rounded(.up) + 8))
        if let first = value.userLabelPills.first {
            let extra = value.userLabelPills.count - 1 + value.additionalUserLabelCount
            labels.stringValue = first.name + (extra > 0 ? "  +\(extra)" : "")
            labels.toolTip = value.accessibilityValue
            labelWidth = min(144, labels.intrinsicContentSize.width.rounded(.up) + 12)
        } else {
            labelWidth = 0
        }
        let subject = thread.subject.isEmpty ? "(No subject)" : thread.subject
        let line = NSMutableAttributedString(string: subject, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5, weight: weight), .foregroundColor: NSColor(ZenPalette.textPrimary)
        ])
        if !thread.snippet.isEmpty {
            line.append(NSAttributedString(string: " — " + thread.snippet, attributes: [
                .font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: ZenPalette.rowMetadataNS
            ]))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
        summary.attributedStringValue = line
        if !thread.isStarred { star.layer?.removeAnimation(forKey: "star") }
        let action = thread.isStarred ? "Unstar" : "Star"
        star.image = NSImage(systemSymbolName: thread.isStarred ? "star.fill" : "star",
                             accessibilityDescription: action)
        star.contentTintColor = thread.isStarred ? ZenPalette.starredNS : .tertiaryLabelColor
        star.setAccessibilityLabel(action)
        star.toolTip = action + " (S)"
        initials.stringValue = thread.avatarText
        let email = thread.senderEmail
        let name = thread.sender
        lookup?.cancel()
        applyImage(nil, seed: email.isEmpty ? name : email)
        if let known = avatars.cachedPreparedAvatar(email: email) {
            if let known { applyImage(known, seed: email) }
        } else {
            lookup = Task { [weak self] in
                let image = await avatars.preparedAvatar(email: email, senderName: name)
                guard !Task.isCancelled, let image else { return }
                self?.applyImage(image, seed: email)
            }
        }
        needsLayout = true
    }

    private func applyImage(_ image: NSImage?, seed: String) {
        photo.image = image
        photo.layer?.backgroundColor = image == nil ? NSColor(AvatarColor.fill(for: seed)).cgColor : nil
        initials.isHidden = image != nil
    }

    func confirmStar() {
        star.wantsLayer = true
        let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
        lift.values = [0, isFlipped ? -2 : 2, 0]
        lift.duration = 0.16
        lift.calculationMode = .cubic
        star.layer?.add(lift, forKey: "star")
    }

    @objc private func toggleStar() { onStar?() }
}
