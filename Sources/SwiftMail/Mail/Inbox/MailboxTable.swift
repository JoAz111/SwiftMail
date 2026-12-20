// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A drag is valid only during its local AppKit session. No sender, mail,
/// account or conversation identifier goes on the pasteboard.
@MainActor
enum MailboxDrag {
    static let type = UTType(importedAs: "app.swiftmail.conversation")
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
            LayoutMetrics.rowMinHeight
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
