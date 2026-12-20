// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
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
                  ["stage", "verify", "sync", "launch", "window-seed", "window-check"].contains(CommandLine.arguments[2]) else {
                throw Failure("Missing output directory or phase")
            }
            let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try runSafetyCheck()
            if ["verify", "sync"].contains(CommandLine.arguments[2]) {
                try await OfflineSyncJourney.run(folder: output)
                try await OfflineGraphJourney.run(folder: output)
                try await OfflineOutlookJourney.run(folder: output)
                try await OfflineActionJourney.run(folder: output)
                if CommandLine.arguments[2] == "sync" { return }
            }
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

    static func runSafetyCheck() throws {
        guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive,
              !NSApp.windows.contains(where: { $0.isVisible }) else {
            throw Failure("Offscreen policy failed, policy=\(NSApp.activationPolicy().rawValue), active=\(NSApp.isActive)")
        }
    }

    private static func verifyWindowSample(folder: URL) async throws {
        let db = try MailPersistenceController(storeURL: folder.appendingPathComponent("window.sqlite"))
        let endpoint = SampleTransport(folder: folder, interrupt: false, windowSample: true)
        let engine = NativeSwiftMailEngine(persistence: db, gmailServiceFactory: { _ in endpoint })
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
}
#endif
