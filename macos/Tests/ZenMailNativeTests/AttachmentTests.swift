// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Attachment Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ZenMailNative

private final class AttachmentSpyEngine: ZenMailEngine, @unchecked Sendable {
    var attachmentsByMessage: [String: [MessageAttachment]] = [:]
    var dataByAttachment: [String: Data] = [:]
    var failingDataAttachmentIDs: Set<String> = []
    var attachmentDataCallCount = 0
    var downloads: [(messageID: String, attachmentID: String, filename: String, accountID: String)] = []
    var saves: [(messageID: String, attachmentID: String, filename: String, accountID: String)] = []

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { PreviewData.threads(for: mailbox) }
    func messages(threadID: String) async throws -> [MailMessage] {
        [MailMessage(
            id: "m1", threadID: threadID, senderName: "Ada", senderEmail: "ada@example.com",
            subject: "", timestamp: 0, bodyHTML: "<p>x</p>", bodyText: nil
        )]
    }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func attachments(messageID: String) async throws -> [MessageAttachment] {
        attachmentsByMessage[messageID] ?? []
    }

    func attachments(messageID: String, accountID: String) async throws -> [MessageAttachment] {
        attachmentsByMessage[messageID] ?? []
    }

    func attachmentData(messageID: String, attachmentID: String) async throws -> Data {
        attachmentDataCallCount += 1
        if failingDataAttachmentIDs.contains(attachmentID) { throw CancellationError() }
        return dataByAttachment[attachmentID] ?? Data()
    }

    func downloadAttachment(messageID: String, attachmentID: String, filename: String) async throws -> String {
        downloads.append((messageID, attachmentID, filename, "ambient"))
        return "/tmp/cache/\(filename)"
    }

    func downloadAttachment(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        downloads.append((messageID, attachmentID, filename, accountID))
        return "/tmp/cache/\(filename)"
    }

    func saveAttachmentToDownloads(messageID: String, attachmentID: String, filename: String) async throws -> String {
        saves.append((messageID, attachmentID, filename, "ambient"))
        return "/Users/x/Downloads/\(filename)"
    }

    func saveAttachmentToDownloads(
        messageID: String,
        attachmentID: String,
        filename: String,
        accountID: String
    ) async throws -> String {
        saves.append((messageID, attachmentID, filename, accountID))
        return "/Users/x/Downloads/\(filename)"
    }
}

private let pdf = MessageAttachment(
    id: "a1", messageID: "m1", filename: "report.pdf", mimeType: "application/pdf", sizeBytes: 1_240_000
)

private let inlineLogo = MessageAttachment(
    id: "img-1",
    messageID: "m1",
    filename: "logo.png",
    mimeType: "image/png",
    sizeBytes: 4,
    contentID: "logo@example.test",
    inline: true
)

private let unnamedInlineLogo = MessageAttachment(
    id: "img-2",
    messageID: "m1",
    filename: "",
    mimeType: "image/png",
    sizeBytes: 4,
    contentID: "unnamed-logo@example.test",
    inline: true
)

@MainActor
@Test func openingAThreadLoadsItsAttachments() async throws {
    // The audit finding: attachments were invisible in the native app. Opening
    // a thread must surface each message's attachments for the reading pane.
    let engine = AttachmentSpyEngine()
    engine.attachmentsByMessage["m1"] = [pdf]
    let store = makeTestMailStore(engine: engine)
    await store.load()

    store.openSelectedThread()
    // loadMessages is fire-and-forget; give it a beat to land.
    try await Task.sleep(nanoseconds: 50_000_000)

    #expect(store.attachments(forMessage: "m1") == [pdf])
}

@MainActor
@Test func openAttachmentDownloadsAndReturnsTheCachedPath() async throws {
    let engine = AttachmentSpyEngine()
    let store = makeTestMailStore(engine: engine)

    let path = try await store.openAttachment(pdf)

    #expect(path == "/tmp/cache/report.pdf")
    #expect(engine.downloads.count == 1)
    #expect(engine.downloads.first?.attachmentID == "a1")
    #expect(engine.downloads.first?.accountID == "test-account")
}

@MainActor
@Test func repairedAttachmentIDRefreshesTheOpenPaneBeforeASecondClick() async throws {
    let stale = MessageAttachment(
        id: "stale-id",
        messageID: "m1",
        filename: "report.pdf",
        mimeType: "application/pdf",
        sizeBytes: 10
    )
    let repaired = MessageAttachment(
        id: "fresh-id",
        messageID: "m1",
        filename: "report.pdf",
        mimeType: "application/pdf",
        sizeBytes: 10
    )
    let engine = AttachmentSpyEngine()
    engine.attachmentsByMessage["m1"] = [stale]
    let store = makeTestMailStore(engine: engine)
    await store.load()
    store.openSelectedThread()
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.openedThreadAttachments == [stale])

    // The native engine replaces the persisted ID during this download.
    engine.attachmentsByMessage["m1"] = [repaired]
    _ = try await store.openAttachment(stale)

    #expect(store.openedThreadAttachments == [repaired])
}

@MainActor
@Test func openingAThreadPublishesInlineCIDResourcesWithoutReadingBytes() async throws {
    // Signature logos commonly arrive as inline MIME attachments referenced by
    // cid: URLs. Opening a long thread must publish lightweight handles without
    // downloading every historical image before the body can render.
    let engine = AttachmentSpyEngine()
    engine.attachmentsByMessage["m1"] = [inlineLogo]
    engine.dataByAttachment["img-1"] = Data([0xde, 0xad, 0xbe, 0xef])
    let store = makeTestMailStore(engine: engine)
    await store.load()

    store.openSelectedThread()
    try await Task.sleep(nanoseconds: 50_000_000)

    let resource = try #require(store.openedInlineImageResources["m1"]?["logo@example.test"])
    #expect(resource.attachmentID == "img-1")
    #expect(resource.mimeType == "image/png")
    #expect(resource.accountID == "test-account")
    #expect(engine.attachmentDataCallCount == 0)
}

@MainActor
@Test func attachmentBarDoesNotDuplicateInlineBodyImagesAsDownloadCards() async throws {
    let engine = AttachmentSpyEngine()
    engine.attachmentsByMessage["m1"] = [unnamedInlineLogo, inlineLogo, pdf]
    let store = makeTestMailStore(engine: engine)
    await store.load()

    store.openSelectedThread()
    try await Task.sleep(nanoseconds: 50_000_000)

    #expect(
        store.openedThreadAttachments == [pdf],
        "CID images already rendered inside the message body must not become a wall of duplicate attachment cards"
    )
}

@Test func attachmentBarBoundsLargeCollectionsUntilTheUserExpandsThem() {
    let attachments = (0..<25).map { index in
        MessageAttachment(
            id: "attachment-\(index)",
            messageID: "message-\(index)",
            filename: "document-\(index).pdf",
            mimeType: "application/pdf",
            sizeBytes: 1_024
        )
    }

    #expect(ThreadAttachmentPresentation.visible(attachments, expanded: false).count == 8)
    #expect(ThreadAttachmentPresentation.hiddenCount(attachments, expanded: false) == 17)
    #expect(ThreadAttachmentPresentation.visible(attachments, expanded: true) == attachments)
    #expect(ThreadAttachmentPresentation.hiddenCount(attachments, expanded: true) == 0)
}

@Test func attachmentFileTypeUsesSpecificMetadataWithoutReadingTheFile() {
    let spreadsheetWithGenericMIME = MessageAttachment(
        id: "sheet",
        messageID: "message",
        filename: "Remodel estimate.xlsx",
        mimeType: "application/octet-stream",
        sizeBytes: 4_096
    )
    let imageWithMisleadingExtension = MessageAttachment(
        id: "image",
        messageID: "message",
        filename: "preview.bin",
        mimeType: "image/png",
        sizeBytes: 4_096
    )
    let unknown = MessageAttachment(
        id: "unknown",
        messageID: "message",
        filename: "README",
        mimeType: "application/octet-stream",
        sizeBytes: 4_096
    )

    #expect(
        ThreadAttachmentPresentation.contentType(for: spreadsheetWithGenericMIME)
            .conforms(to: .spreadsheet),
        "A generic Gmail MIME type should not hide a recognizable spreadsheet icon"
    )
    #expect(
        ThreadAttachmentPresentation.contentType(for: imageWithMisleadingExtension)
            .conforms(to: .image),
        "Specific MIME metadata should win over an unhelpful filename extension"
    )
    #expect(ThreadAttachmentPresentation.contentType(for: unknown) == .data)
}

@MainActor
@Test func saveAttachmentCopiesToDownloads() async throws {
    let engine = AttachmentSpyEngine()
    let store = makeTestMailStore(engine: engine)

    let path = try await store.saveAttachmentToDownloads(pdf)

    #expect(path.hasSuffix("Downloads/report.pdf"))
    #expect(engine.saves.count == 1)
    #expect(engine.saves.first?.accountID == "test-account")
}

@Test func attachmentDetailShowsKindAndHumanSize() {
    // Mirrors the Svelte attachment-card detail line ("PDF · 1.2 MB").
    #expect(pdf.detailLabel == "PDF · 1.2 MB")

    let tiny = MessageAttachment(
        id: "a2", messageID: "m1", filename: "notes.txt", mimeType: "text/plain", sizeBytes: 512
    )
    #expect(tiny.detailLabel == "TXT · 512 bytes")

    let noExtension = MessageAttachment(
        id: "a3", messageID: "m1", filename: "README", mimeType: "application/octet-stream", sizeBytes: 2_048
    )
    #expect(noExtension.detailLabel == "FILE · 2 KB")
}

@Test func attachmentPresentationIdentityIncludesMessageScope() {
    let first = MessageAttachment(
        id: "shared-id", messageID: "message-a", filename: "invoice.pdf",
        mimeType: "application/pdf", sizeBytes: 10
    )
    let second = MessageAttachment(
        id: "shared-id", messageID: "message-b", filename: "invoice.pdf",
        mimeType: "application/pdf", sizeBytes: 10
    )

    #expect(first.presentationID != second.presentationID)
    #expect(Set([first.presentationID, second.presentationID]).count == 2)
}

@MainActor
@Test func successfulEmptyAttachmentRefreshClearsOldCards() async throws {
    let engine = AttachmentSpyEngine()
    engine.attachmentsByMessage["m1"] = [pdf]
    let store = makeTestMailStore(engine: engine)
    await store.load()
    store.openSelectedThread()
    try await Task.sleep(for: .milliseconds(50))
    #expect(store.openedThreadAttachments == [pdf])

    engine.attachmentsByMessage["m1"] = []
    store.handleEngineEvent(.init(
        kind: .emailUpdated,
        accountID: nil,
        threadID: store.openedThreadID,
        newCount: nil
    ))
    try await Task.sleep(for: .milliseconds(75))

    #expect(store.openedThreadAttachments.isEmpty)
}

@MainActor
@Test func attachmentRefreshNeverEagerlyReadsStillDeclaredCIDBytes() async throws {
    let engine = AttachmentSpyEngine()
    engine.attachmentsByMessage["m1"] = [inlineLogo]
    engine.dataByAttachment["img-1"] = Data([0xde, 0xad, 0xbe, 0xef])
    let store = makeTestMailStore(engine: engine)
    await store.load()
    store.openSelectedThread()
    try await Task.sleep(for: .milliseconds(50))
    let original = store.openedInlineImageResources["m1"]?["logo@example.test"]
    #expect(original?.attachmentID == "img-1")
    #expect(engine.attachmentDataCallCount == 0)

    engine.failingDataAttachmentIDs = ["img-1"]
    store.handleEngineEvent(.init(
        kind: .emailUpdated,
        accountID: "test-account",
        threadID: store.openedThreadID,
        newCount: nil
    ))
    try await Task.sleep(for: .milliseconds(75))

    #expect(
        store.openedInlineImageResources["m1"]?["logo@example.test"] == original,
        "Attachment metadata refresh must retain the safe resource handle"
    )
    #expect(engine.attachmentDataCallCount == 0)
}
