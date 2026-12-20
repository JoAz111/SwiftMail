// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Date Polish Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

// Fixed reference clock so these tests never depend on the wall clock:
// 2026-07-02 15:00:00 UTC.
private let now = Date(timeIntervalSince1970: 1_783_004_400)
private var utcCalendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func thread(_ id: String, date: Date?, dateLabel: String = "raw") -> MailThread {
    MailThread(
        id: id, sender: "S", senderEmail: "s@x.com", subject: "sub", snippet: "",
        dateLabel: dateLabel, categories: [], avatarText: "S", isUnread: false,
        bodyPreview: "", bodyHTML: "", date: date
    )
}

// MARK: - Bucket labels

@Test func sameDayBucketsAsToday() {
    let morning = now.addingTimeInterval(-6 * 3600)
    #expect(ThreadDateLabel.bucket(for: morning, now: now, calendar: utcCalendar) == "Today")
}

@Test func previousDayBucketsAsYesterday() {
    let yesterday = now.addingTimeInterval(-24 * 3600)
    #expect(ThreadDateLabel.bucket(for: yesterday, now: now, calendar: utcCalendar) == "Yesterday")
}

@Test func olderSameYearBucketsAsMonthDay() {
    let june27 = now.addingTimeInterval(-5 * 24 * 3600)
    let bucket = ThreadDateLabel.bucket(for: june27, now: now, calendar: utcCalendar)
    // "Jun 27" — no year for current-year mail, and definitely not "Today".
    #expect(bucket.contains("27"))
    #expect(!bucket.contains("2026"))
}

@Test func previousYearBucketIncludesYear() {
    let lastYear = now.addingTimeInterval(-400 * 24 * 3600)
    #expect(ThreadDateLabel.bucket(for: lastYear, now: now, calendar: utcCalendar).contains("2025"))
}

// MARK: - Row labels

@Test func todayRowLabelIsTimeOfDay() {
    let morning = now.addingTimeInterval(-6 * 3600)
    let label = ThreadDateLabel.rowLabel(for: morning, now: now, calendar: utcCalendar)
    // A time like "9:00 AM" (or "09:00"), never a month name.
    #expect(label.contains(":"))
}

@Test func olderRowLabelIsShortDate() {
    let june27 = now.addingTimeInterval(-5 * 24 * 3600)
    let label = ThreadDateLabel.rowLabel(for: june27, now: now, calendar: utcCalendar)
    #expect(label.contains("27"))
    #expect(!label.contains(":"))
}

// MARK: - Grouping

@Test func groupingBucketsByDayNotByRawLabel() {
    // Two threads from the same day but different times used to land in two
    // groups because grouping keyed on the "6/27/26, 2:14 PM" display string.
    let t1 = thread("1", date: now.addingTimeInterval(-3600))
    let t2 = thread("2", date: now.addingTimeInterval(-7200))
    let t3 = thread("3", date: now.addingTimeInterval(-24 * 3600))
    let groups = ThreadGrouping.groups([t1, t2, t3], now: now, calendar: utcCalendar)
    #expect(groups.map(\.bucket) == ["Today", "Yesterday"])
    #expect(groups[0].threads.map(\.id) == ["1", "2"])
}

@Test func groupingFallsBackToDateLabelWithoutTimestamp() {
    let t = thread("1", date: nil, dateLabel: "Preview Label")
    let groups = ThreadGrouping.groups([t], now: now, calendar: utcCalendar)
    #expect(groups.map(\.bucket) == ["Preview Label"])
}

@Test func threadListProjectionCachesGroupingAndRowPresentation() {
    var today = thread("1", date: now.addingTimeInterval(-3600))
    today = MailThread(
        id: today.id,
        sender: today.sender,
        senderEmail: today.senderEmail,
        subject: today.subject,
        snippet: today.snippet,
        dateLabel: today.dateLabel,
        categories: ["Priority", "Updates", "Receipts"],
        avatarText: today.avatarText,
        isUnread: true,
        bodyPreview: today.bodyPreview,
        bodyHTML: today.bodyHTML,
        date: today.date,
        messageCount: 2,
        attachmentNames: ["receipt.png", "terms.pdf"]
    )
    let yesterday = thread("2", date: now.addingTimeInterval(-24 * 3600))
    let projection = ThreadListProjection(
        threads: [today, yesterday],
        now: now,
        calendar: utcCalendar
    )

    #expect(projection.allRows.sections.map(\.bucket) == ["Today", "Yesterday"])
    let row = projection.allRows.sections[0].rows[0]
    #expect(row.hasAttachments)
    #expect(row.accessibilityValue.contains("Unread"))
    #expect(row.accessibilityValue.contains("2 messages"))
    #expect(row.accessibilityValue.contains("2 attachments"))
    #expect(
        projection.rows(mailbox: .inbox, activeCategory: "Priority").ids == ["1"]
    )
}

@Test("Thread rows rely on whitespace and category tabs instead of redundant chrome")
func threadRowsOmitCategoryPillsAndDividers() throws {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let sourceURL = testsDirectory
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Views/ThreadListView.swift")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    let start = try #require(source.range(of: "private struct ThreadRow"))
    let row = String(source[start.lowerBound...])

    #expect(source.contains("CategoryTabsView("))
    #expect(!row.contains("categoryPills"))
    #expect(!row.contains("additionalCategoryCount"))
    #expect(!row.contains(".overlay(alignment: .bottom)"))
    let labels = try #require(row.range(of: "ForEach(presentation.userLabelPills)"))
    let subject = try #require(row.range(of: "Text(thread.subject)"))
    #expect(labels.lowerBound < subject.lowerBound)
    #expect(row.contains("presentation.additionalUserLabelCount"))
    #expect(row.contains("size: 24"))
    #expect(row.contains(".lineLimit(1)"))
    #expect(!row.contains(".frame(maxWidth: 200"))
    #expect(!row.contains(".frame(maxWidth: 88"))
    #expect(!row.contains(".truncationMode(.tail)"))
    #expect(row.contains(".font(.system(size: 10, weight: .medium))"))
    #expect(row.contains(".fixedSize(horizontal: true, vertical: false)"))
    #expect(row.contains(".opacity(thread.isUnread ? 1 : 0)"))
    #expect(row.contains(".fill(ZenPalette.unreadIndicator)"))
    #expect(row.contains(".frame(width: 8, height: 8)"))
    #expect(row.contains("LabelColorPresentation.colors("))
    #expect(row.contains("if presentation.hasAttachments"))
    #expect(row.contains("Image(systemName: \"paperclip\")"))
    #expect(!row.contains("AttachmentSummaryView"))
    #expect(!row.contains("VStack"))
}

@Test("Split inbox location is communicated by typography, not a selection capsule")
func splitInboxTabsUseAQuietTypographicSelection() throws {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let sourceURL = testsDirectory
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Views/CategoryTabsView.swift")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    let contentViewURL = sourceURL
        .deletingLastPathComponent()
        .appendingPathComponent("ContentView.swift")
    let contentViewSource = try String(contentsOf: contentViewURL, encoding: .utf8)

    #expect(source.contains("spacing: 24"))
    #expect(source.contains(".zenTypography(15, isActive ? .semibold : .regular)"))
    #expect(source.contains(".zenTypography(13)"))
    #expect(!source.contains("Capsule()"))
    #expect(!source.contains("ZenPalette.bgHover"))
    #expect(
        source.contains("transaction.disablesAnimations = true"),
        "Clicking a split tab must replace its cached rows instantly"
    )
    let keyboardCategoryCase = try #require(
        contentViewSource.range(of: "case .cycleCategory(let d):")
    )
    let keyboardCategoryCode = contentViewSource[keyboardCategoryCase.lowerBound...].prefix(320)
    #expect(
        keyboardCategoryCode.contains("transaction.disablesAnimations = true"),
        "Tab and Shift-Tab must not inherit the row archive transition"
    )
}

@MainActor
@Test func markUnreadPreservesThreadDate() async {
    // Regression: rebuilding the thread on mark-unread dropped `date`, which
    // silently moved the row from "Today" into a raw-label group.
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.threads = [thread("1", date: now)]
    store.selectedThreadID = "1"
    store.markSelectedUnread()
    #expect(store.threads[0].isUnread)
    #expect(store.threads[0].date == now)
}

// MARK: - Email canvas mode

@Test func colorNeutralEmailGetsAdaptiveCanvas() {
    let html = "<p>Hi Jordan,<br>see you tomorrow.</p>"
    #expect(EmailHTMLDocument.isColorNeutral(html))
    let doc = EmailHTMLDocument.make(bodyHTML: html)
    #expect(doc.contains("color-scheme: light dark"))
    #expect(doc.contains("--zen-text-color: var(--NSColor_textColor, CanvasText)"))
    #expect(doc.contains("--zen-link-color: var(--NSColor_linkColor, LinkText)"))
    #expect(!doc.contains("zen-email-author-styled"))
    #expect(doc.contains(html))
}

@Test func authorStyledEmailFollowsTheExplicitMessageBackgroundMode() {
    // Light message backgrounds preserve sender styling. Dark message
    // backgrounds rewrite supported colors without inverting image pixels.
    let cases = [
        "<div style=\"color:#333\">styled</div>",
        "<table bgcolor=\"#f6f6f6\"><tr><td>newsletter</td></tr></table>",
        "<div style=\"background-color: #fff\">receipt</div>",
    ]
    for html in cases {
        #expect(!EmailHTMLDocument.isColorNeutral(html))
        let lightDocument = EmailHTMLDocument.make(bodyHTML: html, darkMode: false)
        #expect(lightDocument.contains("class=\"zen-email-canvas zen-email-author-styled\""))
        #expect(lightDocument.contains("color-scheme: light"))
        #expect(lightDocument.contains("background: #ffffff"))
        #expect(lightDocument.contains(html))

        let darkDocument = EmailHTMLDocument.make(bodyHTML: html, darkMode: true)
        #expect(darkDocument.contains("data-zenmail-dark-mode=\"true\""))
        #expect(darkDocument.contains("color-scheme: dark"))
        // Sender-supplied classes must not opt ordinary email images into filters.
        #expect(!darkDocument.contains("img.template { filter:"))
        #expect(!darkDocument.contains("hue-rotate"))
        // Email documents are declarative: no inline scripts or handlers.
        #expect(!darkDocument.lowercased().contains("<script"))
        #expect(!darkDocument.contains("onclick="))
    }
}

@Test func adaptiveEmailDoesNotShipTheSmartDarkPass() {
    // Color-neutral mail already follows the app appearance via CSS alone;
    // it must not pay for (or be touched by) the computed-style walk.
    let doc = EmailHTMLDocument.make(bodyHTML: "<p>plain note</p>")
    #expect(!doc.contains("applySmartDark"))
}

@Test func emailDocumentHasCSPAndNoInlineScripts() {
    let doc = EmailHTMLDocument.make(bodyHTML: "<div style=\"background:#ffffff\">x</div>")
    #expect(doc.contains("Content-Security-Policy"))
    #expect(doc.contains("color-scheme: light"))
    #expect(!doc.contains("prefers-color-scheme: dark"))
    #expect(!doc.lowercased().contains("<script"))
    #expect(!doc.contains("onclick="))
}
