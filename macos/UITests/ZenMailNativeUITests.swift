// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Zen Mail Native UI Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import XCTest

final class ZenMailNativeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["ZENMAIL_ENGINE"] = "preview"
        app.launchEnvironment["ZENMAIL_UI_TESTING"] = "1"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        let updatesCategory = app.buttons["category.Updates"]
        XCTAssertTrue(updatesCategory.waitForExistence(timeout: 10))
        updatesCategory.click()
        let first = threadRow("html-newsletter")
        if !first.exists && !first.waitForExistence(timeout: 10) {
            let state = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            state.name = "missing-updates-row"
            state.lifetime = .keepAlways
            add(state)
            XCTFail("The newsletter row is missing from Updates")
        }
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    func testProductionAppLaunchesWithPreviewMailbox() throws {
        XCTAssertTrue(app.buttons["sidebar.mailbox.inbox"].exists)
        XCTAssertTrue(threadRow("html-newsletter").exists)
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        image.name = "updates-inbox"
        image.lifetime = .keepAlways
        add(image)
        // The snapshot uses the visible order from the reviewed Updates window.
        // Dates, desktop vibrancy and the screen's pixel scale vary by machine.
        let expected = ["html-newsletter", "html-receipt", "html-dashboard",
                        "html-international", "html-quote-chain", "html-layout-stress"]
        let snapshot = try app.windows.firstMatch.snapshot()
        var rows = [(String, CGRect)]()
        func visit(_ item: XCUIElementSnapshot) {
            if item.identifier.hasPrefix("thread-row."), !item.frame.isEmpty {
                rows.append((String(item.identifier.dropFirst("thread-row.".count)), item.frame))
            }
            for child in item.children { visit(child) }
        }
        visit(snapshot)
        let visible = rows.filter { snapshot.frame.contains($0.1) }.sorted { $0.1.minY < $1.1.minY }
        XCTAssertEqual(Array(visible.prefix(expected.count).map { $0.0 }), expected)
        for (above, below) in zip(visible, visible.dropFirst()) {
            XCTAssertLessThanOrEqual(above.1.maxY, below.1.minY + 1, "Adjacent inbox rows overlap")
        }
    }

    func testCleanLaunchUsesTheDisplaysFullVisibleFrame() throws {
        let visibleFrame = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let windowFrame = app.windows.firstMatch.frame

        XCTAssertEqual(windowFrame.width, visibleFrame.width, accuracy: 2)
        XCTAssertEqual(windowFrame.height, visibleFrame.height, accuracy: 2)
    }

    func testMailboxNavigationUsesTheProductionSidebar() throws {
        let allMail = app.buttons["sidebar.mailbox.allMail"]
        XCTAssertTrue(allMail.exists)

        let startedAt = ProcessInfo.processInfo.systemUptime
        allMail.click()
        let row = threadRow("html-newsletter")
        XCTAssertTrue(row.exists || row.waitForExistence(timeout: 2))
        XCTAssertLessThan(
            ProcessInfo.processInfo.systemUptime - startedAt,
            2,
            "All Mail must become interactive within the UI-automation boundary"
        )

        app.buttons["sidebar.mailbox.sent"].click()
        XCTAssertTrue(threadRow("s2").waitForExistence(timeout: 1))
        app.buttons["sidebar.mailbox.inbox"].click()
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 1))
    }

    func testKeyboardNavigationOpenAndArchiveWorkThroughTheRealResponderChain() throws {
        let firstRow = threadRow("html-newsletter")
        firstRow.click()
        let openedAt = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(app.buttons["reading-action.arrowshape.turn.up.left"].waitForExistence(timeout: 2))
        XCTAssertLessThan(
            ProcessInfo.processInfo.systemUptime - openedAt,
            2,
            "A prefetched message must open within the UI-automation boundary"
        )
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(firstRow.waitForExistence(timeout: 2))

        app.typeKey("j", modifierFlags: [])
        app.typeKey("k", modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["reading-action.arrowshape.turn.up.left"].waitForExistence(timeout: 2))

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(firstRow.waitForExistence(timeout: 2))
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(firstRow.waitForNonExistence(timeout: 2))
    }

    func testComposeAndSettingsShortcutsReachProductionOverlays() throws {
        app.typeKey("c", modifierFlags: [])
        XCTAssertTrue(app.textFields["compose.to"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 2))

        app.typeKey(",", modifierFlags: [.command])
        XCTAssertTrue(app.buttons["settings.back"].waitForExistence(timeout: 2))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 2))
    }

    func testComposeAcceptsRecipientsAndSubjectWithoutLeavingTheKeyboard() throws {
        app.typeKey("c", modifierFlags: [])
        let recipient = app.textFields["compose.to"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 2))
        recipient.click()
        recipient.typeText("alex@example.com")

        let subject = app.textFields["compose.subject"]
        XCTAssertTrue(subject.exists)
        subject.click()
        subject.typeText("UI automation draft")
        XCTAssertEqual(recipient.value as? String, "alex@example.com")
        XCTAssertEqual(subject.value as? String, "UI automation draft")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 2))
    }

    func testComposeSendCommitsIntoSentAfterTheRealUndoWindow() throws {
        app.typeKey("c", modifierFlags: [])
        let recipient = app.textFields["compose.to"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 2))
        recipient.click()
        recipient.typeText("alex@example.com")

        let subjectText = "UI mock send renders in Sent"
        let subject = app.textFields["compose.subject"]
        subject.click()
        subject.typeText(subjectText)

        let bodyText = "The rendered mock-send body is visible."
        let composeBody = app.descendants(matching: .any)["compose.attachments.drop-target"]
        XCTAssertTrue(composeBody.waitForExistence(timeout: 2))
        let bodyEditor = composeBody.descendants(matching: .webView).firstMatch
        XCTAssertTrue(bodyEditor.waitForExistence(timeout: 2))
        bodyEditor.click()
        bodyEditor.typeText(bodyText)
        app.typeKey(.return, modifierFlags: [.command])

        let pending = app.descendants(matching: .any)["pending-send-capsule"]
        XCTAssertTrue(pending.waitForExistence(timeout: 2))
        XCTAssertTrue(recipient.waitForNonExistence(timeout: 2))
        XCTAssertTrue(
            pending.waitForNonExistence(timeout: 13),
            "The preview send should commit when the production Undo Send window expires"
        )

        app.buttons["sidebar.mailbox.sent"].click()
        let sentRow = threadRow("preview-sent-1")
        XCTAssertTrue(sentRow.waitForExistence(timeout: 2))
        XCTAssertTrue(sentRow.label.contains(subjectText))
        sentRow.click()
        XCTAssertTrue(
            app.buttons["reading-action.arrowshape.turn.up.left"].waitForExistence(timeout: 2)
        )
        XCTAssertTrue(
            app.staticTexts[bodyText].waitForExistence(timeout: 3),
            "Sent mail must render the body captured from the production rich editor"
        )
        XCTAssertTrue(
            app.staticTexts["ZenMail preview · Sent from the native test host"]
                .waitForExistence(timeout: 3),
            "Sent mail must render the selected identity's HTML signature"
        )
    }

    func testInlineReplyAcceptsTheFirstKeystrokeWithoutAClick() throws {
        threadRow("html-quote-chain").click()
        XCTAssertTrue(
            app.buttons["reading-action.arrowshape.turn.up.left"].waitForExistence(timeout: 2)
        )

        let sentinel = "instant-inline-reply"
        NSPasteboard.general.clearContents()
        app.typeKey("r", modifierFlags: [])

        let replyCard = app.descendants(matching: .any)["reply.card"]
        XCTAssertTrue(replyCard.waitForExistence(timeout: 2))
        XCTAssertFalse(app.sheets.firstMatch.exists)

        app.typeText(sentinel)
        app.typeKey("a", modifierFlags: [.command])
        app.typeKey("c", modifierFlags: [.command])

        let deadline = Date().addingTimeInterval(2)
        while NSPasteboard.general.string(forType: .string) != sentinel,
              Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), sentinel)
    }

    func testSentInlineReplyBecomesTheNextMessageDuringUndoWindow() throws {
        threadRow("html-quote-chain").click()
        XCTAssertTrue(
            app.buttons["reading-action.arrowshape.turn.up.left"].waitForExistence(timeout: 2)
        )
        app.typeKey("r", modifierFlags: [])

        let replyCard = app.descendants(matching: .any)["reply.card"]
        XCTAssertTrue(replyCard.waitForExistence(timeout: 2))
        let bodyText = "This reply stays visibly inside its conversation."
        app.typeText(bodyText)
        app.typeKey(.return, modifierFlags: [.command])

        let pendingReply = app.descendants(matching: .any)["reading.pending-reply"]
        XCTAssertTrue(
            pendingReply.waitForExistence(timeout: 2),
            "Send must immediately replace the editor with an inline outgoing message"
        )
        XCTAssertTrue(replyCard.waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["pending-send-capsule"].exists)
        XCTAssertTrue(app.staticTexts[bodyText].waitForExistence(timeout: 3))

        XCTAssertTrue(
            pendingReply.waitForNonExistence(timeout: 13),
            "The timer should resolve into authoritative sent mail after dispatch"
        )
        XCTAssertTrue(
            app.staticTexts[bodyText].exists,
            "The reply body must remain in the thread after the timer completes"
        )
    }

    func testCommandPaletteSearchesMailAndDispatchesNavigation() throws {
        app.typeKey("k", modifierFlags: [.command])
        let query = app.textFields["commandPalette.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 2))
        query.typeText("Stripe")
        XCTAssertTrue(app.buttons["commandPalette.thread.hero-4"].waitForExistence(timeout: 2))
        app.buttons["commandPalette.thread.hero-4"].click()
        XCTAssertTrue(app.buttons["reading-action.arrowshape.turn.up.left"].waitForExistence(timeout: 2))

        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("k", modifierFlags: [.command])
        XCTAssertTrue(app.buttons["commandPalette.command.mailbox.sent"].waitForExistence(timeout: 2))
        app.buttons["commandPalette.command.mailbox.sent"].click()
        XCTAssertTrue(threadRow("s1").waitForExistence(timeout: 2))
    }

    func testPaletteKeyboardScrollClearAndOutbox() throws {
        app.typeKey("k", modifierFlags: [.command])
        let query = app.textFields["commandPalette.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 2))
        query.typeText("zqxnvnosuchmail")
        XCTAssertTrue(app.staticTexts["commandPalette.empty"].waitForExistence(timeout: 2))
        app.buttons["commandPalette.clear"].click()

        // Up from the first enabled command wraps past the visible results.
        app.typeKey(.upArrow, modifierFlags: [])
        let last = app.buttons["commandPalette.command.action.applyLabel"]
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 2))
        app.typeText("outbox")
        XCTAssertTrue(app.buttons["commandPalette.command.navigation.outbox"].waitForExistence(timeout: 2))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Outbox"].waitForExistence(timeout: 2))
        XCTAssertFalse(query.exists)
    }

    func testCategoriesAndSidebarShortcutKeepTheMailboxReachable() throws {
        XCTAssertTrue(app.buttons["category.Priority"].exists)
        app.buttons["category.Updates"].click()
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 2))

        app.typeKey("s", modifierFlags: [.command])
        XCTAssertTrue(app.buttons["sidebar.mailbox.inbox"].waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any)["sidebar.toggle"].waitForExistence(timeout: 2))
        app.typeKey("s", modifierFlags: [.command])
        XCTAssertTrue(app.buttons["sidebar.mailbox.inbox"].waitForExistence(timeout: 2))
    }

    func testEverySettingsSectionCanBeReachedAndDismissed() throws {
        app.typeKey(",", modifierFlags: [.command])
        XCTAssertTrue(app.buttons["settings.back"].waitForExistence(timeout: 2))

        let sections = [
            "appearance", "accounts", "signature", "vacation",
            "ai", "privacy", "shortcuts",
        ]
        for section in sections {
            let row = app.buttons["settings.section.\(section)"]
            XCTAssertTrue(row.waitForExistence(timeout: 2), "Missing Settings section: \(section)")
            row.click()
        }

        app.buttons["settings.back"].click()
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 2))
    }

    /// Agent Mode is retired: neither the sidebar nor AI settings may offer it.
    func testNoAgentModeEntryPoints() throws {
        XCTAssertTrue(threadRow("html-newsletter").waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["sidebar.agent"].exists)

        app.typeKey(",", modifierFlags: [.command])
        XCTAssertTrue(app.buttons["settings.back"].waitForExistence(timeout: 2))
        app.buttons["settings.section.ai"].click()
        XCTAssertFalse(
            app.descendants(matching: .any)["settings.ai.agentEnabled"].waitForExistence(timeout: 1)
        )
        app.buttons["settings.back"].click()
    }

    func testMailboxViewsRemainReachable() throws {
        app.buttons["sidebar.mailbox.sent"].click()
        XCTAssertTrue(threadRow("s1").waitForExistence(timeout: 2))
        app.buttons["sidebar.mailbox.snoozed"].click()
        XCTAssertTrue(threadRow("z1").waitForExistence(timeout: 2))
    }

    private func threadRow(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)["thread-row.\(id)"]
    }
}

private extension XCUIApplication {
    /// The UI-test host's bundle identifier (package-ui-test-app.sh rewrites it).
    var bundleIdentifierForCapture: String { "app.zenmail.native.uitesthost" }
}
