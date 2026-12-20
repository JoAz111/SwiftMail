// SPDX-License-Identifier: MIT
//
// This file defines the Command Palette Models domain value types used across the native engine and UI. These types describe state and contracts; network and persistence behavior belongs to the surrounding services.

import Foundation

enum CommandPaletteNavigation: Equatable, Sendable {
    case mailbox(Mailbox)
    case account(Account.ID)
    case settings
    case compose
    case outbox
}

struct CommandPaletteOperation: Equatable, Sendable {
    let id: String
    let accountID: String
    let resourceID: String
}

enum CommandPaletteAction: Equatable, Sendable {
    case navigation(CommandPaletteNavigation)
    case operation(CommandPaletteOperation)
}

enum CommandPaletteDispatch {
    static func allows(
        _ operation: CommandPaletteOperation,
        visibleAccountID: String?,
        currentResourceID: String?
    ) -> Bool {
        operation.accountID == visibleAccountID
            && operation.resourceID == currentResourceID
    }

    static func account(id: Account.ID, in accounts: [Account]) -> Account? {
        accounts.first { $0.id == id }
    }
}

struct CommandPaletteItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String
    let action: CommandPaletteAction
    let isEnabled: Bool
}

enum CommandPaletteModel {
    static func items(
        accountID: String?,
        threadID: String?,
        accounts: [Account] = [],
        canArchiveCurrentThread: Bool
    ) -> [CommandPaletteItem] {
        var items = Mailbox.allCases.map { mailbox in
            CommandPaletteItem(
                id: "mailbox.\(mailbox.rawValue)",
                title: "Go to \(mailbox.title)",
                subtitle: nil,
                systemImage: mailbox.systemImage,
                action: .navigation(.mailbox(mailbox)),
                isEnabled: true
            )
        }
        if accountID != nil {
            items.append(CommandPaletteItem(
                id: "navigation.outbox",
                title: "Open Outbox",
                subtitle: "Queued and recent sends",
                systemImage: "tray.and.arrow.up",
                action: .navigation(.outbox),
                isEnabled: true
            ))
        }
        items.append(contentsOf: accounts.map { account in
            CommandPaletteItem(
                id: "account.\(account.id)",
                title: "Switch to \(account.displayName ?? account.email)",
                subtitle: account.id == accountID ? "Current account" : account.email,
                systemImage: "person.crop.circle",
                action: .navigation(.account(account.id)),
                isEnabled: account.id != accountID
            )
        })
        items.append(CommandPaletteItem(
            id: "navigation.settings",
            title: "Open Settings",
            subtitle: nil,
            systemImage: "gearshape",
            action: .navigation(.settings),
            isEnabled: true
        ))
        items.append(CommandPaletteItem(
            id: "navigation.compose",
            title: "Compose",
            subtitle: "New message",
            systemImage: "square.and.pencil",
            action: .navigation(.compose),
            isEnabled: true
        ))

        if let accountID, let threadID {
            items.append(contentsOf: [
                operationItem(
                    id: "archiveThread",
                    title: "Archive thread",
                    systemImage: "archivebox",
                    accountID: accountID,
                    threadID: threadID,
                    isEnabled: canArchiveCurrentThread
                ),
                operationItem(
                    id: "snoozeThread",
                    title: "Snooze thread",
                    systemImage: "clock",
                    accountID: accountID,
                    threadID: threadID,
                    isEnabled: true
                ),
                operationItem(
                    id: "markUnread",
                    title: "Mark thread unread",
                    systemImage: "envelope.badge",
                    accountID: accountID,
                    threadID: threadID,
                    isEnabled: true
                ),
                operationItem(
                    id: "applyLabel",
                    title: "Manage labels",
                    systemImage: "tag",
                    accountID: accountID,
                    threadID: threadID,
                    isEnabled: true
                ),
            ])
        }
        return items
    }

    static func ranked(
        _ items: [CommandPaletteItem],
        query: String,
        recentIDs: [String]
    ) -> [CommandPaletteItem] {
        let recentRanks = Dictionary(uniqueKeysWithValues: recentIDs.enumerated().map { ($0.element, $0.offset) })
        return items.enumerated().compactMap { index, item -> RankedItem? in
            let candidate = [item.title, item.subtitle].compactMap { $0 }.joined(separator: " ")
            guard let score = PaletteScorer.score(query: query, candidate: candidate) else { return nil }
            return RankedItem(
                item: item,
                score: score,
                recentRank: recentRanks[item.id],
                originalIndex: index
            )
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            switch (lhs.recentRank, rhs.recentRank) {
            case let (.some(left), .some(right)) where left != right:
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.originalIndex < rhs.originalIndex
            }
        }.map(\.item)
    }

    private static func operationItem(
        id: String,
        title: String,
        systemImage: String,
        accountID: String,
        threadID: String,
        isEnabled: Bool
    ) -> CommandPaletteItem {
        CommandPaletteItem(
            id: "action.\(id)",
            title: title,
            subtitle: "Current thread",
            systemImage: systemImage,
            action: .operation(CommandPaletteOperation(
                id: id,
                accountID: accountID,
                resourceID: threadID
            )),
            isEnabled: isEnabled
        )
    }

    private struct RankedItem {
        let item: CommandPaletteItem
        let score: Int
        let recentRank: Int?
        let originalIndex: Int
    }
}

struct CommandPaletteRecents: Equatable, Sendable {
    private(set) var ids: [String] = []
    let maximumCount: Int

    init(ids: [String] = [], maximumCount: Int = 8) {
        self.maximumCount = max(1, maximumCount)
        var seen = Set<String>()
        self.ids = ids.filter { seen.insert($0).inserted }.prefix(self.maximumCount).map { $0 }
    }

    mutating func record(_ id: String) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        if ids.count > maximumCount {
            ids.removeLast(ids.count - maximumCount)
        }
    }
}

struct CommandPaletteSelection: Equatable, Sendable {
    private(set) var selectedID: String?

    mutating func select(_ id: String, itemIDs: [String]) {
        guard itemIDs.contains(id) else { return }
        selectedID = id
    }

    mutating func move(_ delta: Int, itemIDs: [String]) {
        guard !itemIDs.isEmpty else {
            selectedID = nil
            return
        }
        let currentIndex = selectedID.flatMap(itemIDs.firstIndex(of:)) ?? 0
        let nextIndex = (currentIndex + delta % itemIDs.count + itemIDs.count) % itemIDs.count
        selectedID = itemIDs[nextIndex]
    }

    mutating func reconcile(itemIDs: [String]) {
        guard !itemIDs.isEmpty else {
            selectedID = nil
            return
        }
        if let selectedID, itemIDs.contains(selectedID) { return }
        selectedID = itemIDs[0]
    }
}
