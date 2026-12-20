// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Command Palette Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Command palette scoring")
struct CommandPaletteScoringTests {
    @Test func prefixOutranksBoundaryAndScatteredSubsequences() throws {
        let prefix = try #require(PaletteScorer.score(query: "arc", candidate: "Archive"))
        let boundary = try #require(PaletteScorer.score(query: "arc", candidate: "Move to Archive"))
        let scattered = try #require(PaletteScorer.score(query: "arc", candidate: "Mark as read and close"))

        #expect(prefix > boundary)
        #expect(boundary > scattered)
    }

    @Test func contiguousAndWordBoundaryMatchesReceiveBonuses() throws {
        let contiguous = try #require(PaletteScorer.score(query: "read", candidate: "Mark read"))
        let scattered = try #require(PaletteScorer.score(query: "read", candidate: "Mark every item as done"))
        let boundary = try #require(PaletteScorer.score(query: "mt", candidate: "Move to Trash"))
        let interior = try #require(PaletteScorer.score(query: "mt", candidate: "Empty thread"))

        #expect(contiguous > scattered)
        #expect(boundary > interior)
    }

    @Test func matchingIsCaseAndDiacriticInsensitiveButRejectsNonSubsequences() {
        #expect(
            PaletteScorer.score(query: "resume", candidate: "Résumé")
                == PaletteScorer.score(query: "RESUME", candidate: "resume")
        )
        #expect(PaletteScorer.score(query: "xyz", candidate: "Archive") == nil)
    }

    @Test func emptyQueryGivesEveryCandidateTheSameStableScore() {
        #expect(PaletteScorer.score(query: "", candidate: "Archive") == 0)
        #expect(PaletteScorer.score(query: "   ", candidate: "Settings") == 0)
    }
}

@Suite("Command palette model")
struct CommandPaletteModelTests {
    @Test("Search mailbox icons use the same clean catalog as the sidebar")
    func mailboxCommandsMatchSidebarSymbols() {
        let items = CommandPaletteModel.items(
            accountID: nil,
            threadID: nil,
            canArchiveCurrentThread: true
        )
        let mailboxSymbols = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard case .navigation(.mailbox(let mailbox)) = item.action else { return nil }
            return (mailbox.id, item.systemImage)
        })

        #expect(mailboxSymbols == [
            "inbox": "tray",
            "snoozed": "clock",
            "sent": "paperplane",
            "starred": "star",
            "allMail": "mail.stack",
            "drafts": "pencil.and.outline",
            "spam": "exclamationmark.octagon",
            "trash": "trash",
        ])
    }

    @Test("Search commands reuse sidebar symbols while mail results use sender avatars")
    func searchRowsUseTheCorrectLeadingIdentity() throws {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceURL = testsDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/CommandPaletteView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(source.contains("SidebarSymbol(item.systemImage)"))
        #expect(source.contains("SenderAvatar("))
        #expect(source.contains("sender: thread.sender"))
        #expect(source.contains("email: thread.senderEmail"))
        #expect(source.contains("avatarText: thread.avatarText"))
        #expect(!source.contains("SidebarSymbol(Mailbox.allMail.systemImage)"))
        #expect(!source.contains("ZenMetrics.cardIconSize"))
    }

    @Test func actionItemsCaptureTheExactVisibleAccountAndThread() throws {
        let items = CommandPaletteModel.items(
            accountID: "account-a",
            threadID: "thread-1",
            canArchiveCurrentThread: true
        )
        let archive = try #require(items.first(where: { $0.id == "action.archiveThread" }))

        #expect(archive.action == .operation(CommandPaletteOperation(
            id: "archiveThread",
            accountID: "account-a",
            resourceID: "thread-1"
        )))
        #expect(archive.isEnabled)
    }

    @Test func archiveIsDisabledOutsideInboxWithoutDisablingOtherThreadActions() throws {
        let items = CommandPaletteModel.items(
            accountID: "account-a",
            threadID: "thread-1",
            canArchiveCurrentThread: false
        )

        #expect(try #require(items.first { $0.id == "action.archiveThread" }).isEnabled == false)
        #expect(try #require(items.first { $0.id == "action.markUnread" }).isEnabled)
        #expect(try #require(items.first { $0.id == "action.applyLabel" }).isEnabled)
    }

    @Test func rankingUsesStableOriginalOrderForEqualScoresAndRecentItemsAsTieBreakers() {
        let first = CommandPaletteItem(
            id: "first",
            title: "Alpha",
            subtitle: nil,
            systemImage: "a.circle",
            action: .navigation(.settings),
            isEnabled: true
        )
        let second = CommandPaletteItem(
            id: "second",
            title: "Alpha",
            subtitle: nil,
            systemImage: "b.circle",
            action: .navigation(.compose),
            isEnabled: true
        )

        #expect(CommandPaletteModel.ranked([first, second], query: "alp", recentIDs: []).map(\.id) == ["first", "second"])
        #expect(CommandPaletteModel.ranked([first, second], query: "alp", recentIDs: ["second"]).map(\.id) == ["second", "first"])
    }

    @Test func recentUseMetadataDeduplicatesAndStaysBounded() {
        var recents = CommandPaletteRecents(maximumCount: 3)
        ["one", "two", "three", "two", "four"].forEach { recents.record($0) }

        #expect(recents.ids == ["four", "two", "three"])
    }

    @Test func keyboardSelectionWrapsAndReconcilesAfterFiltering() {
        var selection = CommandPaletteSelection()
        let ids = ["one", "two", "three"]

        selection.reconcile(itemIDs: ids)
        selection.select("two", itemIDs: ids)
        #expect(selection.selectedID == "two")
        selection.select("missing", itemIDs: ids)
        #expect(selection.selectedID == "two")
        selection.move(1, itemIDs: ids)
        selection.move(1, itemIDs: ids)
        #expect(selection.selectedID == "one")
        selection.move(-1, itemIDs: ids)
        #expect(selection.selectedID == "three")
        selection.reconcile(itemIDs: ["two"])
        #expect(selection.selectedID == "two")
    }

    @Test func paletteOperationsAreCatalogBackedAndRejectStaleAccountOrResourceContext() {
        let items = CommandPaletteModel.items(
            accountID: "account-a",
            threadID: "thread-1",
            canArchiveCurrentThread: true
        )
        let operations = items.compactMap { item -> CommandPaletteOperation? in
            guard case .operation(let operation) = item.action else { return nil }
            return operation
        }

        #expect(operations.allSatisfy { MailOperationCatalog.builtIn.descriptor(id: $0.id) != nil })
        #expect(operations.allSatisfy {
            CommandPaletteDispatch.allows(
                $0,
                visibleAccountID: "account-a",
                currentResourceID: "thread-1"
            )
        })
        #expect(operations.allSatisfy {
            !CommandPaletteDispatch.allows(
                $0,
                visibleAccountID: "account-b",
                currentResourceID: "thread-1"
            )
        })
        #expect(operations.allSatisfy {
            !CommandPaletteDispatch.allows(
                $0,
                visibleAccountID: "account-a",
                currentResourceID: "thread-2"
            )
        })
    }

    @Test func accountCommandsCaptureStableIDsAndRejectRemovedAccountsAtDispatch() throws {
        let accounts = [
            Account(id: "account-a", email: "a@example.com", displayName: "A", avatarColor: "gray"),
            Account(id: "account-b", email: "b@example.com", displayName: "B", avatarColor: "gray"),
        ]
        let items = CommandPaletteModel.items(
            accountID: "account-a",
            threadID: nil,
            accounts: accounts,
            canArchiveCurrentThread: true
        )
        let secondAccount = try #require(items.first(where: { $0.id == "account.account-b" }))

        #expect(secondAccount.action == .navigation(.account("account-b")))
        #expect(CommandPaletteDispatch.account(id: "account-b", in: accounts)?.email == "b@example.com")
        #expect(CommandPaletteDispatch.account(id: "account-b", in: [accounts[0]]) == nil)
    }
}

/// The palette re-renders on every hover and arrow key; each render used to
/// re-run the local matcher about six times. Results must be computed once
/// per input change and reused for selection-only renders.
@MainActor
@Suite("Command palette results memo")
struct CommandPaletteResultsMemoTests {
    private final class MatcherSpy {
        var calls = 0
        let threads: [MailThread]
        init(_ threads: [MailThread]) { self.threads = threads }
        func match(_ query: String) -> [MailThread] {
            calls += 1
            return threads.filter { $0.subject.localizedCaseInsensitiveContains(query) }
        }
    }

    private static func thread(_ id: String, subject: String) -> MailThread {
        MailThread(
            id: id, sender: "Sender", senderEmail: "sender@example.com",
            subject: subject, snippet: "", dateLabel: "Now", categories: [],
            avatarText: "S", isUnread: false, bodyPreview: "", bodyHTML: "",
            date: Date(timeIntervalSince1970: 1)
        )
    }

    @Test func matcherRunsOncePerQueryAndNotOnSelectionOnlyRenders() {
        let threads = [Self.thread("a", subject: "Invoice"), Self.thread("b", subject: "Lunch")]
        let spy = MatcherSpy(threads)
        let memo = CommandPaletteResultsMemo()

        let first = memo.results(query: "inv", threads: threads, remote: nil, localMatches: spy.match)
        // Hover and arrow keys re-render with identical inputs, several reads per render.
        for _ in 0..<6 {
            _ = memo.results(query: "inv", threads: threads, remote: nil, localMatches: spy.match)
        }
        #expect(first.local.map(\.id) == ["a"])
        #expect(spy.calls == 1)

        _ = memo.results(query: "lun", threads: threads, remote: nil, localMatches: spy.match)
        _ = memo.results(query: "lun", threads: threads, remote: nil, localMatches: spy.match)
        #expect(spy.calls == 2)
    }

    @Test func changedMailboxOrRemotePageRecomputes() {
        let threads = [Self.thread("a", subject: "Invoice")]
        let spy = MatcherSpy(threads)
        let memo = CommandPaletteResultsMemo()
        _ = memo.results(query: "inv", threads: threads, remote: nil, localMatches: spy.match)

        let archived: [MailThread] = []
        let afterArchive = memo.results(query: "inv", threads: archived, remote: nil, localMatches: { _ in spy.calls += 1; return [] })
        #expect(afterArchive.local.isEmpty)
        #expect(spy.calls == 2)

        let remote = [Self.thread("r", subject: "Invoice (server)")]
        let withRemote = memo.results(query: "inv", threads: archived, remote: remote, localMatches: { _ in spy.calls += 1; return [] })
        #expect(withRemote.remoteOnly.map(\.id) == ["r"])
    }

    @Test func emptyQueryNeverRunsTheMatcher() {
        let spy = MatcherSpy([Self.thread("a", subject: "Invoice")])
        let results = CommandPaletteResultsMemo().results(query: "", threads: spy.threads, remote: nil, localMatches: spy.match)
        #expect(results.all.isEmpty)
        #expect(spy.calls == 0)
    }

    @Test func localRowsAreCappedAndRemoteRowsSkipDisplayedLocalOnes() {
        let threads = (0..<80).map { Self.thread("t\($0)", subject: "Receipt \($0)") }
        let memo = CommandPaletteResultsMemo()
        let remote = [threads[0], threads[79], Self.thread("server", subject: "Receipt")]

        let results = memo.results(query: "receipt", threads: threads, remote: remote, localMatches: MatcherSpy(threads).match)

        #expect(results.local.count == CommandPaletteThreadResults.localRowLimit)
        #expect(CommandPaletteThreadResults.localRowLimit == 50)
        // t0 is already shown locally; t79 was capped out locally so it still surfaces once.
        #expect(results.remoteOnly.map(\.id) == ["t79", "server"])
        #expect(Set(results.all.map(\.id)).count == results.all.count)
    }
}
