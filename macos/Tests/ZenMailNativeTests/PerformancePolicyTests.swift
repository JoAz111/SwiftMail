// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Performance Policy Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Energy and performance policy")
struct PerformancePolicyTests {
    @Test(arguments: [
        (true, true, false, 15.0, 3.0),
        (false, true, false, 120.0, 45.0),
        (true, false, false, 120.0, 45.0),
        (false, false, false, 120.0, 45.0),
        (true, true, true, 60.0, 15.0),
        (false, false, true, 300.0, 120.0),
    ])
    func syncCadenceDependsOnFocusAndVisibility(
        focused: Bool,
        visible: Bool,
        constrained: Bool,
        interval: TimeInterval,
        tolerance: TimeInterval
    ) {
        let cadence = SyncCadence.resolve(
            isFocused: focused,
            isVisible: visible,
            isEnergyConstrained: constrained
        )
        #expect(cadence.interval == interval)
        #expect(cadence.tolerance == tolerance)
    }

    @Test func staticPerformanceCompositionUsesOneObserverAndDefersPrewarm() throws {
        let app = try source("App/ZenMailNativeApp.swift")
        let content = try source("Views/ContentView.swift")
        let rendering = try source("Support/MailRenderingResources.swift")
        let signposts = try source("Support/ZenSignposts.swift")

        #expect(occurrences(of: "didChangeOcclusionStateNotification", in: app) == 1)
        #expect(app.contains("@State private var maintenanceScheduler: BackgroundMaintenanceScheduler?"))
        #expect(app.contains("@State private var memoryPressureMonitor: MemoryPressureMonitor?"))
        #expect(app.contains("memoryPressureMonitor?.start()"))
        #expect(app.contains("store.handleApplicationVisibility(isVisible)"))
        #expect(app.contains("avatars.handleApplicationVisibility(isVisible)"))
        #expect(app.contains("handleMemoryPressure(level)"))
        #expect(appears("ZenSignposts.launchInteractive()", before: "await settings.loadIdentities()", in: content))
        #expect(appears("await Task.yield()", before: "WebKitWarmer.shared.prewarm()", in: content))
        #expect(appears("SHA256", before: "lookUpContentRuleList", in: rendering))
        for name in [
            "launch.interactive",
            "sync.full.start", "sync.full.completed", "sync.full.failed",
        ] {
            #expect(signposts.contains("emitEvent(\"\(name)\")"))
        }
        // Budget intervals are exercised behaviorally in ZenSignpostsTests.
        for name in ["launch.interactive", "search.local", "compose.open", "action.optimistic", "nav.select"] {
            #expect(signposts.contains("Budget(\"\(name)\")"))
        }
        #expect(signposts.contains("beginInterval(\"open.document\")"))
        #expect(signposts.contains("endInterval(\"open.document\""))
        for name in [
            "open.persistence", "open.render", "open.scheme-register", "open.web-navigation",
        ] {
            #expect(signposts.contains("name: \"\(name)\""))
        }

        let engine = try source("Services/NativeZenMailEngine.swift")
        let heartbeatStart = try #require(engine.range(of: "await actionQueue.drainReadyActions"))
        let heartbeatEnd = try #require(engine.range(
            of: "var syncCompleted = false",
            range: heartbeatStart.lowerBound..<engine.endIndex
        ))
        let heartbeat = String(engine[heartbeatStart.lowerBound..<heartbeatEnd.lowerBound])
        #expect(!heartbeat.contains("advanceThreadProjectionMigration"))
        #expect(!heartbeat.contains("reconcilePendingSentMessages"))
        #expect(!heartbeat.contains("reconcilePendingOutgoingDraftCleanup"))
    }

    @Test func emailPresentationPathIsPushDrivenAndBounded() throws {
        let body = try source("Views/EmailBodyWebView.swift")
        let warmer = try source("Support/WebKitWarmer.swift")
        let renderCache = try source("Support/EmailDocumentRenderCache.swift")
        let store = try source("Stores/MailStore.swift")
        let avatar = try source("Services/AvatarStore.swift")
        let senderAvatar = try source("Views/SenderAvatar.swift")
        let threadList = try source("Views/ThreadListView.swift")
        let persistence = try source("Persistence/MailPersistenceController.swift")

        #expect(!body.contains("evaluateJavaScript"))
        #expect(!body.contains("asyncAfter"))
        #expect(warmer.contains("ResizeObserver(scheduleMeasurement)"))
        #expect(warmer.contains("requestAnimationFrame(publishMeasurement)"))
        #expect(renderCache.contains("documents.countLimit = countLimit"))
        #expect(renderCache.contains("documents.totalCostLimit = totalCostLimit"))
        #expect(
            renderCache.contains("if let assetKey"),
            "Warm immutable Gmail documents must bypass complete-content fingerprinting"
        )
        let readingPane = try source("Views/ReadingPaneView.swift")
        #expect(readingPane.contains("assetKey: documentAssetKey"))
        #expect(store.contains("assetKey: key"))
        #expect(store.contains("private static let messageCacheLimit = 64"))
        // Historical metadata hydration must remain a small speculative warm
        // set instead of recreating an archive-wide full-body fetch burst.
        #expect(store.contains("private static let messagePrefetchLimit = 12"))
        #expect(store.contains("private static let messagePrefetchConcurrency = 2"))
        #expect(store.contains("guard !processInfo.isLowPowerModeEnabled else { return }"))
        #expect(avatar.contains("CGImageSourceCreateThumbnailAtIndex"))
        #expect(avatar.contains("kCGImageSourceShouldCacheImmediately: true"))
        #expect(!senderAvatar.contains("NSImage(data:"))
        #expect(threadList.contains("store.threadListProjection.rows("))
        #expect(threadList.contains(".equatable()"))
        #expect(!threadList.contains("ThreadGrouping.groups(displayThreads)"))
        #expect(persistence.contains("private let projectionContext: NSManagedObjectContext"))
        #expect(persistence.contains("name: \"byAccountThreadDate\""))
        #expect(persistence.contains("name: \"byAccountContactEmail\""))
        #expect(persistence.contains("threadIndex(\"byAccountInboxLastMessageAt\""))
        #expect(persistence.contains("func readingPaneProjection("))
        #expect(!body.contains("_ = documentChanged"))
        #expect(warmer.contains("let replacements = document.encodedDocuments"))
        #expect(warmer.contains("in: .defaultClient"))
        #expect(warmer.contains("Self.canPatchHost("))

        let contactsStart = try #require(persistence.range(of: "func contacts("))
        let contactsEnd = try #require(persistence.range(
            of: "func upsertSyncedThread(",
            range: contactsStart.upperBound..<persistence.endIndex
        ))
        let contacts = String(persistence[contactsStart.lowerBound..<contactsEnd.lowerBound])
        #expect(contacts.contains("entityName: \"ContactIndex\""))
        #expect(!contacts.contains("entityName: \"Message\""))
        #expect(!contacts.contains("decodeRecipients"))
    }

    @Test func inlineReplyRemainsWarmInsideTheConversationScrollFlow() throws {
        let content = try source("Views/ContentView.swift")
        let readingPane = try source("Views/ReadingPaneView.swift")
        let mountedReply = try #require(content.range(of: "ReadingPaneView("))
        let listPresentation = try #require(content.range(of: "ThreadListView("))
        let body = try #require(readingPane.range(of: "ReadingPaneEmailBody("))
        let reply = try #require(readingPane.range(of: "ReplyCardView("))
        let placeholder = try #require(
            readingPane.range(of: "ContentUnavailableView(\"No email selected\"")
        )
        let openedThreadBlocks = try declarationBlocks(
            startingWith: "if let thread = store.openedThread",
            in: readingPane
        )

        #expect(
            mountedReply.lowerBound < listPresentation.lowerBound,
            "The real reply editor must mount underneath the list so its WKWebView is warm before Reply"
        )
        #expect(content.contains(".opacity(threadIsOpen ? 1 : 0)"))
        #expect(body.lowerBound < reply.lowerBound)
        #expect(placeholder.lowerBound < reply.lowerBound)
        #expect(occurrences(of: "ReplyCardView(", in: readingPane) == 1)
        #expect(openedThreadBlocks.count == 2)
        #expect(
            openedThreadBlocks.allSatisfy { !$0.contains("ReplyCardView(") },
            "The one real reply editor must stay mounted before a thread opens"
        )
        #expect(readingPane.contains(".offset(inlineReplyOverlayOffset)"))
        #expect(readingPane.contains(".coordinateSpace(name: \"reading-conversation\")"))
        #expect(readingPane.contains(".id(threadBottomAnchor)"))
        #expect(readingPane.contains("scrollProxy.scrollTo(threadBottomAnchor, anchor: .bottom)"))
        #expect(readingPane.contains(".disabled(!replyEditorEnabled || !inlineReplyOverlayVisible)"))
        #expect(readingPane.contains(".allowsHitTesting(replyEditorEnabled && inlineReplyOverlayVisible)"))
        #expect(readingPane.contains(".accessibilityHidden(!replyEditorEnabled || !inlineReplyOverlayVisible)"))
        #expect(
            readingPane.contains(
                "store.isReplyCardVisible && (inlinePendingSends.isEmpty || !store.isSending)"
            ),
            "The just-sent editor may collapse during queue acknowledgement, but a pending undo window must not block the next inline reply"
        )
        #expect(!readingPane.contains(".safeAreaInset(edge: .bottom"))
        #expect(!readingPane.contains("ZStack(alignment: .bottom)"))
        #expect(!readingPane.contains(".offset(y: isVisible ? 0 : 520)"))
    }

    @Test func replyRevealPathDoesNotParseQuotedHTML() throws {
        let replyBuilder = try source("Support/ReplyBuilder.swift")
        let quote = try declarationBlock(
            startingWith: "private static func quote(",
            in: replyBuilder
        )

        #expect(!quote.contains("SwiftSoup.parseBodyFragment"))
        #expect(!replyBuilder.contains("quotedPreviewText"))
    }

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative")
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func occurrences(of needle: String, in source: String) -> Int {
        source.components(separatedBy: needle).count - 1
    }

    private func appears(_ first: String, before second: String, in source: String) -> Bool {
        guard let firstRange = source.range(of: first),
              let secondRange = source.range(of: second)
        else { return false }
        return firstRange.lowerBound < secondRange.lowerBound
    }

    private func declarationBlock(startingWith marker: String, in source: String) throws -> String {
        try #require(declarationBlocks(startingWith: marker, in: source).first)
    }

    private func declarationBlocks(startingWith marker: String, in source: String) throws -> [String] {
        var blocks: [String] = []
        var searchStart = source.startIndex

        while let markerRange = source.range(
            of: marker,
            range: searchStart..<source.endIndex
        ) {
            let openingBrace = try #require(source[markerRange.upperBound...].firstIndex(of: "{"))
            var depth = 0
            var index = openingBrace
            while index < source.endIndex {
                switch source[index] {
                case "{": depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 {
                        blocks.append(String(source[markerRange.lowerBound...index]))
                        searchStart = source.index(after: index)
                        break
                    }
                default: break
                }
                if depth == 0 { break }
                index = source.index(after: index)
            }
            if depth != 0 { throw CocoaError(.fileReadCorruptFile) }
        }

        guard !blocks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return blocks
    }
}
