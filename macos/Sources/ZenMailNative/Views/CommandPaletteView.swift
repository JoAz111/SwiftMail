// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Command Palette View surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

import SwiftUI

/// Thread rows for one palette query: capped local matches, then server-only
/// results that are not already displayed locally.
struct CommandPaletteThreadResults: Equatable {
    /// Local matching runs over every loaded thread; the palette only needs
    /// enough rows to fill its 420 pt list plus a scroll's worth.
    static let localRowLimit = 50
    static let empty = CommandPaletteThreadResults(local: [], remoteOnly: [])

    let local: [MailThread]
    let remoteOnly: [MailThread]

    var all: [MailThread] { local + remoteOnly }
}

/// View-side memo so hover, arrow keys, and selection reconciliation reuse one
/// match pass per (query, loaded threads, remote page) instead of re-running
/// the matcher on every read inside `body`.
@MainActor
final class CommandPaletteResultsMemo {
    private struct Key: Equatable {
        let query: String
        let threads: [MailThread]
        let remote: [MailThread]?
    }

    private var key: Key?
    private var cached = CommandPaletteThreadResults.empty

    func results(
        query: String,
        threads: [MailThread],
        remote: [MailThread]?,
        localMatches: (String) -> [MailThread]
    ) -> CommandPaletteThreadResults {
        let key = Key(query: query, threads: threads, remote: remote)
        if key == self.key { return cached }
        self.key = key
        guard !query.isEmpty else {
            cached = .empty
            return cached
        }
        let local = Array(localMatches(query).prefix(CommandPaletteThreadResults.localRowLimit))
        let localIDs = Set(local.map(\.id))
        cached = CommandPaletteThreadResults(
            local: local,
            remoteOnly: remote?.filter { !localIDs.contains($0.id) } ?? []
        )
        return cached
    }
}

/// One warm, keyboard-first surface for commands and the existing bounded
/// Gmail search. The view dispatches through `MailStore`/`AppUI`; it never
/// owns mail mutation logic or talks to an engine directly.
struct CommandPaletteView: View {
    private static let recentIDsKey = "zen.commandPalette.recentIDs"

    @Bindable var store: MailStore
    @Bindable var ui: AppUI
    @Bindable var auth: AuthState
    @State private var query = ""
    @State private var failedQuery: String?
    @State private var selection = CommandPaletteSelection()
    @State private var recents = CommandPaletteRecents()
    @State private var resultsMemo = CommandPaletteResultsMemo()
    @FocusState private var fieldFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var commandItems: [CommandPaletteItem] {
        CommandPaletteModel.ranked(
            CommandPaletteModel.items(
                accountID: store.visibleAccountID,
                threadID: store.openedThreadID ?? store.selectedThreadID,
                accounts: auth.accounts,
                canArchiveCurrentThread: store.allowsInboxTriage
            ),
            query: trimmedQuery,
            recentIDs: recents.ids
        )
    }

    private var remoteResults: [MailThread]? {
        store.searchResults(for: trimmedQuery)
    }

    private var threadResults: CommandPaletteThreadResults {
        resultsMemo.results(
            query: trimmedQuery,
            threads: store.threads,
            remote: remoteResults,
            localMatches: store.localSearchMatches
        )
    }

    private var emptyMessage: String {
        if trimmedQuery.count < 2 { return "Type another character to search all mail" }
        if store.syncStatus == .offline { return "No matches in downloaded mail" }
        return remoteResults == nil ? "Searching Gmail…" : "No matching mail or commands"
    }

    /// `search.local` starts on the keystroke itself, before SwiftUI re-renders.
    private var queryBinding: Binding<String> {
        Binding(
            get: { query },
            set: { newValue in
                if newValue != query { ZenSignposts.searchLocalBegan() }
                query = newValue
            }
        )
    }

    var body: some View {
        let commands = commandItems
        let matches = threadResults
        let ids = commands.compactMap { $0.isEnabled ? "command:\($0.id)" : nil }
            + matches.all.map { "thread:\($0.id)" }
        return OverlayScrim(onClose: { ui.closeOverlay() }) {
            VStack(spacing: 0) {
                searchBar(ids: ids)
                Divider().overlay(ZenPalette.border)
                resultList(commands: commands, matches: matches)
            }
            .frame(maxWidth: 600)
            .onAppear {
                if !ui.mailSearchSeed.isEmpty {
                    query = ui.mailSearchSeed
                    ui.mailSearchSeed = ""
                }
                recents = CommandPaletteRecents(
                    ids: UserDefaults.standard.stringArray(forKey: Self.recentIDsKey) ?? []
                )
            }
            .task {
                // Focus after SwiftUI has attached the field to its AppKit
                // window so Cmd-K remains truly keyboard-first.
                await Task.yield()
                fieldFocused = true
            }
            .onChange(of: ids, initial: true) { _, ids in
                selection.reconcile(itemIDs: ids)
            }
        }
    }

    private func searchBar(ids: [String]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ZenPalette.textMuted)
                .accessibilityHidden(true)
            TextField("Search mail or type a command", text: queryBinding)
                .textFieldStyle(.plain)
                .zenTypography(16)
                .foregroundStyle(ZenPalette.textPrimary)
                .focused($fieldFocused)
                .accessibilityIdentifier("commandPalette.query")
                .onSubmit { executeSelected() }
                .onKeyPress(.downArrow) {
                    selection.move(1, itemIDs: ids)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selection.move(-1, itemIDs: ids)
                    return .handled
                }
                .onKeyPress(.escape) {
                    ui.closeOverlay()
                    return .handled
                }
                .onKeyPress("k", phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    ui.closeOverlay()
                    return .handled
                }
                .task(id: query) {
                    // Runs after the frame that shows this query's results.
                    ZenSignposts.searchLocalPublished()
                    failedQuery = nil
                    store.searchQueryChanged(to: trimmedQuery)
                    guard trimmedQuery.count >= 2 else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    let term = trimmedQuery
                    await store.searchMailbox(term)
                    if !Task.isCancelled, store.searchResults(for: term) == nil { failedQuery = term }
                }
            if !query.isEmpty {
                Button {
                    queryBinding.wrappedValue = ""
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ZenPalette.textMuted)
                }
                .buttonStyle(ZenButtonStyle(.icon))
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("commandPalette.clear")
            }
        }
        .padding(16)
    }

    private func resultList(commands: [CommandPaletteItem], matches: CommandPaletteThreadResults) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if failedQuery == trimmedQuery {
                        sectionHeader("Search unavailable. Showing local matches only.")
                    } else if commands.isEmpty && matches.local.isEmpty && matches.remoteOnly.isEmpty {
                        Text(emptyMessage)
                            .zenTypography(13)
                            .foregroundStyle(ZenPalette.textMuted)
                            .padding(32)
                            .accessibilityIdentifier("commandPalette.empty")
                    }
                    if !commands.isEmpty {
                        sectionHeader("Commands")
                        ForEach(commands) { item in
                            commandRow(item)
                        }
                    }

                    if !matches.local.isEmpty {
                        sectionHeader(remoteResults == nil ? "Mail" : "Local matches")
                        ForEach(matches.local) { thread in
                            threadRow(thread)
                        }
                    }
                    if !matches.remoteOnly.isEmpty {
                        sectionHeader(matches.local.isEmpty ? "Mail" : "More results")
                        ForEach(matches.remoteOnly) { thread in
                            threadRow(thread)
                        }
                    }
                    if let pageToken = store.searchNextPageToken(for: trimmedQuery) {
                        Color.clear
                            .frame(height: 1)
                            .id(pageToken)
                            .onAppear {
                                Task { @MainActor in
                                    await store.loadNextSearchPage(for: trimmedQuery)
                                }
                            }
                    }
                }
            }
            .onChange(of: selection.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .frame(maxHeight: 404)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .zenTypography(11, .semibold)
            .foregroundStyle(ZenPalette.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func commandRow(_ item: CommandPaletteItem) -> some View {
        let selectionID = "command:\(item.id)"
        return Button { execute(item) } label: {
            HStack(spacing: 10) {
                SidebarSymbol(item.systemImage)
                    .foregroundStyle(ZenPalette.textSecondary)
                Text(item.title)
                    .foregroundStyle(item.isEnabled ? ZenPalette.textPrimary : ZenPalette.textMuted)
                    .lineLimit(1)
                Spacer()
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .zenTypography(12)
                        .foregroundStyle(ZenPalette.textMuted)
                        .lineLimit(1)
                }
            }
            .zenTypography(13)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.row))
        .background(selection.selectedID == selectionID ? ZenPalette.navActive : .clear,
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius))
        .padding(.horizontal, 6)
        .accessibilityAddTraits(selection.selectedID == selectionID ? .isSelected : [])
        .id(selectionID)
        .accessibilityIdentifier("commandPalette.command.\(item.id)")
        .disabled(!item.isEnabled)
    }

    private func threadRow(_ thread: MailThread) -> some View {
        let selectionID = "thread:\(thread.id)"
        return Button {
            store.open(thread)
            ui.closeOverlay()
        } label: {
            HStack(spacing: 10) {
                SenderAvatar(
                    sender: thread.sender,
                    email: thread.senderEmail,
                    avatarText: thread.avatarText
                )
                Text(thread.senderSummary)
                    .zenTypography(13, .semibold)
                    .foregroundStyle(ZenPalette.textPrimary)
                    .lineLimit(1)
                Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                    .zenTypography(13)
                    .foregroundStyle(ZenPalette.textMuted)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZenButtonStyle(.row))
        .background(selection.selectedID == selectionID ? ZenPalette.navActive : .clear,
                    in: RoundedRectangle(cornerRadius: ZenMetrics.navigationRadius))
        .padding(.horizontal, 6)
        .accessibilityAddTraits(selection.selectedID == selectionID ? .isSelected : [])
        .id(selectionID)
        .accessibilityIdentifier("commandPalette.thread.\(thread.id)")
    }

    private func executeSelected() {
        guard let selectedID = selection.selectedID else { return }
        if selectedID.hasPrefix("command:"),
           let item = commandItems.first(where: { "command:\($0.id)" == selectedID }) {
            execute(item)
        } else if selectedID.hasPrefix("thread:"),
                  let thread = threadResults.all.first(where: { "thread:\($0.id)" == selectedID }) {
            store.open(thread)
            ui.closeOverlay()
        }
    }

    private func execute(_ item: CommandPaletteItem) {
        guard item.isEnabled else { return }
        switch item.action {
        case .navigation(.mailbox(let mailbox)):
            store.selectMailbox(mailbox)
        case .navigation(.account(let accountID)):
            guard let account = CommandPaletteDispatch.account(id: accountID, in: auth.accounts) else { return }
            Task { await auth.switchAccount(to: account) }
        case .navigation(.outbox):
            guard auth.activeAccount?.id == store.visibleAccountID else { return }
            ui.showOutbox = true
        case .navigation(.settings):
            ui.presentSettings()
        case .navigation(.compose):
            ui.overlay = .compose
        case .operation(let operation):
            guard CommandPaletteDispatch.allows(
                operation,
                visibleAccountID: store.visibleAccountID,
                currentResourceID: store.openedThreadID ?? store.selectedThreadID
            )
            else { return }
            if let thread = store.threads.first(where: { $0.id == operation.resourceID }) {
                store.select(thread)
            }
            switch operation.id {
            case "archiveThread":
                _ = store.archiveThread(id: operation.resourceID)
            case "markUnread":
                _ = store.markThreadUnread(id: operation.resourceID)
            case "snoozeThread":
                ui.showSnoozePicker = true
            case "applyLabel":
                ui.showLabelPicker = true
            default:
                return
            }
        }
        record(item.id)
        if ui.overlay == .commandPalette { ui.closeOverlay() }
    }

    private func record(_ itemID: String) {
        recents.record(itemID)
        UserDefaults.standard.set(recents.ids, forKey: Self.recentIDsKey)
    }
}
