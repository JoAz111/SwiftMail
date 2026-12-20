// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the reading pane's synchronous warm-document path. Selecting a thread whose document is already rendered (by prefetch or an earlier open) must present it in the keypress run-loop turn; any await between the keypress and `loadEmail` is a visible frame of masked body. A wrong hit is worse than a miss, so account, content, and policy changes must all miss.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Reading pane warm presentation")
@MainActor
struct ReadingPaneWarmPresentationTests {
    private static func message(
        _ id: String,
        threadID: String = "thread",
        body: String = "<p>Hello</p>"
    ) -> MailMessage {
        MailMessage(
            id: id,
            threadID: threadID,
            senderName: "Sender",
            senderEmail: "sender@example.com",
            subject: "Subject",
            timestamp: 1_780_000_000,
            bodyHTML: body,
            bodyText: "Hello"
        )
    }

    private static func resolve(
        accountID: Account.ID = "account-a",
        threadID: MailThread.ID = "thread",
        messages: [MailMessage],
        pendingSends: [PendingSendPresentation] = [],
        darkMode: Bool = false,
        remoteImages: Bool = true,
        cache: EmailDocumentRenderCache
    ) -> ReadingPaneWarmPresentation? {
        ReadingPaneWarmPresentation.resolve(
            threadID: threadID,
            revision: 42,
            accountID: accountID,
            messages: messages,
            fallbackHTML: "",
            attachmentsByMessageID: [:],
            pendingSends: pendingSends,
            darkMode: darkMode,
            remoteImages: { _ in remoteImages },
            cache: cache
        )
    }

    /// Builds the document the way the async path (and prefetch) does.
    private static func warm(
        accountID: Account.ID = "account-a",
        threadID: MailThread.ID = "thread",
        messages: [MailMessage],
        darkMode: Bool = false,
        cache: EmailDocumentRenderCache
    ) async throws -> EmailHTMLDocument.RenderedDocument {
        let (input, key) = try #require(MailStore.prefetchedDocumentRequest(
            accountID: accountID,
            threadID: threadID,
            messages: messages,
            attachmentsByMessageID: [:],
            darkMode: darkMode,
            currentUserEmail: nil
        ))
        return await cache.document(for: input, assetKey: key)
    }

    @Test func warmCacheResolvesTheDocumentWithoutAwaiting() async throws {
        let cache = EmailDocumentRenderCache()
        let messages = [Self.message("m1"), Self.message("m2")]
        let built = try await Self.warm(messages: messages, cache: cache)

        // `resolve` is synchronous: the selection turn gets metadata and the
        // exact built document with no task hop.
        let presentation = try #require(Self.resolve(messages: messages, cache: cache))

        #expect(presentation.document == built)
        #expect(presentation.metadata.threadID == "thread")
        #expect(presentation.metadata.revision == 42)
        #expect(presentation.metadata.messages.map(\.id) == ["m1", "m2"])
        #expect(presentation.remoteImages)
    }

    @Test func coldCacheMissesSoTheAsyncPathBuildsTheDocument() {
        let cache = EmailDocumentRenderCache()

        #expect(Self.resolve(messages: [Self.message("m1")], cache: cache) == nil)
    }

    @Test func sameThreadIDInAnotherAccountNeverCrossHits() async throws {
        let cache = EmailDocumentRenderCache()
        let messages = [Self.message("m1")]
        _ = try await Self.warm(accountID: "account-a", messages: messages, cache: cache)

        #expect(Self.resolve(accountID: "account-b", messages: messages, cache: cache) == nil)
        #expect(Self.resolve(accountID: "account-a", messages: messages, cache: cache) != nil)
    }

    @Test func newMessageInTheThreadMissesTheStaleDocument() async throws {
        let cache = EmailDocumentRenderCache()
        _ = try await Self.warm(messages: [Self.message("m1")], cache: cache)

        #expect(
            Self.resolve(messages: [Self.message("m1"), Self.message("m2")], cache: cache) == nil
        )
    }

    @Test func metadataOnlyBodyMissesInsteadOfPresentingABlankDocument() async throws {
        let cache = EmailDocumentRenderCache()
        _ = try await Self.warm(messages: [Self.message("m1")], cache: cache)

        // A lazily hydrated row has the same Gmail id but no body yet.
        #expect(Self.resolve(messages: [Self.message("m1", body: "")], cache: cache) == nil)
    }

    @Test func appearanceAndRemoteImagePolicyArePartOfTheKey() async throws {
        let cache = EmailDocumentRenderCache()
        let messages = [Self.message("m1")]
        _ = try await Self.warm(messages: messages, darkMode: false, cache: cache)

        #expect(Self.resolve(messages: messages, darkMode: true, cache: cache) == nil)
        #expect(Self.resolve(messages: messages, remoteImages: false, cache: cache) == nil)
    }

    @Test func memoryPressurePurgeTurnsTheNextSelectionIntoAMiss() async throws {
        let cache = EmailDocumentRenderCache()
        let messages = [Self.message("m1")]
        _ = try await Self.warm(messages: messages, cache: cache)
        #expect(Self.resolve(messages: messages, cache: cache) != nil)

        await cache.handleMemoryPressure(.warning)

        #expect(Self.resolve(messages: messages, cache: cache) == nil)
    }

    @Test func pendingSendsStayOnTheAsyncPath() async throws {
        // Pending-send projections sanitize outgoing HTML while building
        // metadata; that work must stay off the main actor.
        let cache = EmailDocumentRenderCache()
        let messages = [Self.message("m1")]
        _ = try await Self.warm(messages: messages, cache: cache)
        let pending = PendingSendPresentation(
            id: UUID(),
            actionID: "send-1",
            accountID: "account-a",
            createdAt: Date(timeIntervalSince1970: 1_780_000_000),
            executeAfter: Date(timeIntervalSince1970: 1_780_000_010),
            email: OutgoingEmail(
                to: ["ada@example.com"],
                subject: "Re: Subject",
                bodyHTML: "<p>Undo me</p>",
                threadID: "thread",
                draftID: "reply:send-1"
            ),
            phase: .undoable
        )

        #expect(Self.resolve(messages: messages, pendingSends: [pending], cache: cache) == nil)
    }
}

@Suite("Remote image source scan")
struct RemoteImageSourceScanTests {
    @Test(arguments: [
        (#"<img src="https://cdn.example.test/a.png">"#, true),
        (#"<img src='http://cdn.example.test/a.png'>"#, true),
        (#"<IMG SRC="HTTPS://CDN.EXAMPLE.TEST/A.PNG">"#, true),
        (#"<img sRc='hTtP://x'>"#, true),
        (#"<img src="cid:logo">"#, false),
        (#"<img src="data:image/png;base64,AAAA">"#, false),
        (#"<img src = "https://spaced.example.test">"#, false),
        (#"<a href="https://example.test">link</a>"#, false),
        (#"src="http"#, true),
        (#"src="htt"#, false),
        ("=", false),
        ("", false),
        (#"<p>héllo wörld ✓</p><img src="https://é.example.test">"#, true),
    ])
    func matchesTheCaseInsensitiveQuotedHTTPSourcePattern(html: String, expected: Bool) {
        #expect(EmailRemoteImageScan.containsRemoteImageSource(html) == expected)
    }

    @Test func metadataUsesTheScanForEveryRenderedBody() {
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: "thread",
            revision: 1,
            accountID: "account",
            messages: [
                MailMessage(
                    id: "m1", threadID: "thread", senderName: nil, senderEmail: "a@example.com",
                    subject: "S", timestamp: 1, bodyHTML: "<p>plain</p>", bodyText: "plain"
                ),
                MailMessage(
                    id: "m2", threadID: "thread", senderName: nil, senderEmail: "b@example.com",
                    subject: "S", timestamp: 2, bodyHTML: #"<IMG SRC='HTTP://x'>"#, bodyText: ""
                ),
            ],
            fallbackHTML: "",
            attachmentsByMessageID: [:]
        )

        #expect(metadata.containsRemoteImages)
    }
}
