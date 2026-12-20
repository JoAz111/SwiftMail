// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Avatar Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppKit
import Foundation
import Testing
@testable import ZenMailNative

// MARK: - AvatarStore (engine-backed favicon cache)

private final class AvatarSpyEngine: ZenMailEngine, @unchecked Sendable {
    private let callsLock = NSLock()
    private var recordedCalls: [String] = []
    var result = ""

    var calls: [String] {
        callsLock.withLock { recordedCalls }
    }

    func start() async throws {}
    func threads(in mailbox: Mailbox) async throws -> [MailThread] { [] }
    func messages(threadID: String) async throws -> [MailMessage] { [] }
    func archive(threadID: String) async throws {}
    func markRead(threadID: String) async throws {}
    func markUnread(threadID: String) async throws {}
    func startOAuth() async throws -> OAuthRequest { throw CancellationError() }
    func finishOAuth(callbackURL: String) async throws -> Account { throw CancellationError() }
    func accounts() async throws -> [Account] { [] }
    func observeEvents(_ onEvent: @escaping @Sendable (EngineEvent) -> Void) {}

    func domainAvatar(email: String, senderName: String?) async throws -> String {
        callsLock.withLock {
            recordedCalls.append(email)
        }
        return result
    }
}

@MainActor
@Test func avatarStoreCachesPerDomainNotPerEmail() async {
    // Two senders at the same company share a favicon; the engine must be
    // asked once, not once per row.
    let engine = AvatarSpyEngine()
    engine.result = "data:image/png;base64,AAAA"
    let store = AvatarStore(engine: engine)

    let first = await store.avatar(email: "billing@stripe.com", senderName: "Stripe")
    let second = await store.avatar(email: "support@stripe.com", senderName: "Stripe Support")

    #expect(first == "data:image/png;base64,AAAA")
    #expect(second == first)
    #expect(engine.calls.count == 1)
}

@MainActor
@Test func avatarStoreCachesEmptyResultsAsLetterFallback() async {
    // Personal senders return "" from the backend; that must be cached too
    // (nil result, no re-fetch) so gmail rows never hit the engine twice.
    let engine = AvatarSpyEngine()
    engine.result = ""
    let store = AvatarStore(engine: engine)

    let first = await store.avatar(email: "jane@gmail.com", senderName: "Jane")
    let second = await store.avatar(email: "john@gmail.com", senderName: "John")

    #expect(first == nil)
    #expect(second == nil)
    #expect(engine.calls.count == 1) // same domain → one lookup
}

@MainActor
@Test func avatarStoreHandlesMissingDomainWithoutEngineCall() async {
    let engine = AvatarSpyEngine()
    let store = AvatarStore(engine: engine)

    #expect(await store.avatar(email: "", senderName: "X") == nil)
    #expect(await store.avatar(email: "not-an-email", senderName: "X") == nil)
    #expect(engine.calls.isEmpty)
}

@MainActor
@Test func preparedAvatarIsDecodedOncePerDomain() async throws {
    // A row redraw must reuse a prepared AppKit image; repeating base64 and
    // image decoding while scrolling would consume the frame budget.
    let png = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
    let engine = AvatarSpyEngine()
    engine.result = "data:image/png;base64,\(png.base64EncodedString())"
    let store = AvatarStore(engine: engine)

    let first = try #require(await store.preparedAvatar(
        email: "billing@stripe.com",
        senderName: "Stripe"
    ))
    let second = try #require(await store.preparedAvatar(
        email: "support@stripe.com",
        senderName: "Stripe Support"
    ))

    #expect(first === second)
    #expect(engine.calls.count == 1)
}

@MainActor
@Test func avatarPrefetchWarmsOnlyTheBoundedDirectionalCandidates() async throws {
    // The scroll callback already orders visible rows first and then rows in
    // the direction of travel. Avatar warming must preserve that bounded set
    // instead of turning a fast scroll into an unbounded favicon crawl.
    let png = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
    let engine = AvatarSpyEngine()
    engine.result = "data:image/png;base64,\(png.base64EncodedString())"
    let store = AvatarStore(engine: engine)
    let threads = (0..<20).map { index in
        MailThread(
            id: "t\(index)",
            sender: "Company \(index)",
            senderEmail: "news@company\(index).com",
            subject: "Subject",
            snippet: "Snippet",
            dateLabel: "Today",
            categories: [],
            avatarText: "C",
            isUnread: false,
            bodyPreview: "",
            bodyHTML: ""
        )
    }

    await store.prefetch(threads, limit: 12)

    #expect(engine.calls.count == 12)
    let warmed = await store.preparedAvatar(
        email: threads[0].senderEmail,
        senderName: threads[0].sender
    )
    #expect(warmed != nil)
    #expect(engine.calls.count == 12)
}

@MainActor
@Test func avatarCacheShedsDecodedPixelsBeforePersistedURIKnowledge() async throws {
    // A warning should release decoded bitmap memory while retaining the cheap
    // domain result. Critical pressure may release both because Core Data is
    // the durable source and can repopulate them later.
    let png = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
    let engine = AvatarSpyEngine()
    engine.result = "data:image/png;base64,\(png.base64EncodedString())"
    let store = AvatarStore(engine: engine)
    _ = await store.preparedAvatar(email: "billing@stripe.com", senderName: "Stripe")
    #expect(store.debugPreparedImageCount == 1)

    store.handleMemoryPressure(.warning)
    #expect(store.debugPreparedImageCount == 0)
    _ = await store.preparedAvatar(email: "billing@stripe.com", senderName: "Stripe")
    #expect(engine.calls.count == 1)

    store.handleMemoryPressure(.critical)
    _ = await store.preparedAvatar(email: "billing@stripe.com", senderName: "Stripe")
    #expect(engine.calls.count == 2)
}

@MainActor
@Test func knownLetterFallbackIsAvailableSynchronouslyForTheFirstFrame() async {
    // A personal-domain sender has no favicon. Once that is known, a row that
    // re-mounts must not wait a task hop to learn it again: the negative must
    // be cached as a present `nil`, not removed from the prepared cache.
    let engine = AvatarSpyEngine()
    engine.result = ""
    let store = AvatarStore(engine: engine)

    #expect(store.cachedPreparedAvatar(email: "jane@gmail.com") == nil, "unknown before any lookup")
    #expect(await store.preparedAvatar(email: "jane@gmail.com", senderName: "Jane") == nil)

    let cached = store.cachedPreparedAvatar(email: "john@gmail.com")
    #expect(cached != nil, "the domain's letter fallback must be a cached answer")
    #expect(cached == .some(nil))
    #expect(engine.calls.count == 1)
}

@MainActor
@Test func senderWithoutADomainIsAKnownLetterFallback() {
    let store = AvatarStore(engine: AvatarSpyEngine())

    #expect(store.cachedPreparedAvatar(email: "") == .some(nil))
    #expect(store.cachedPreparedAvatar(email: "not-an-email") == .some(nil))
}

@MainActor
@Test func preparedFaviconIsAvailableSynchronouslyAfterFirstDecode() async throws {
    let png = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
    let engine = AvatarSpyEngine()
    engine.result = "data:image/png;base64,\(png.base64EncodedString())"
    let store = AvatarStore(engine: engine)

    let prepared = try #require(await store.preparedAvatar(email: "billing@stripe.com", senderName: "Stripe"))
    let cached = try #require(store.cachedPreparedAvatar(email: "support@stripe.com") ?? nil)

    #expect(cached === prepared)
}

@Test func senderAvatarPaintsACachedAnswerBeforeAnyTaskRuns() {
    let favicon = NSImage(size: NSSize(width: 1, height: 1))
    let stale = NSImage(size: NSSize(width: 1, height: 1))

    // First frame of a re-mounted row: nothing loaded yet, cache knows the favicon.
    #expect(SenderAvatar.displayedImage(
        cached: .some(favicon),
        loaded: nil,
        currentEmail: "a@stripe.com"
    ) === favicon)
    // Known letter fallback wins over a stale loaded image.
    #expect(SenderAvatar.displayedImage(
        cached: .some(nil),
        loaded: .init(email: "a@stripe.com", image: stale),
        currentEmail: "a@stripe.com"
    ) == nil)
    // Cache miss: only an image loaded for the current email may show.
    #expect(SenderAvatar.displayedImage(
        cached: nil,
        loaded: .init(email: "a@stripe.com", image: stale),
        currentEmail: "a@stripe.com"
    ) === stale)
    #expect(SenderAvatar.displayedImage(
        cached: nil,
        loaded: .init(email: "old@stripe.com", image: stale),
        currentEmail: "new@example.com"
    ) == nil)
}

@Test func senderAvatarAppliesOnlyItsCurrentUncancelledRequest() {
    #expect(SenderAvatar.acceptsResult(
        requestedEmail: "first@example.com",
        currentEmail: "first@example.com",
        isCancelled: false
    ))
    #expect(!SenderAvatar.acceptsResult(
        requestedEmail: "first@example.com",
        currentEmail: "second@example.com",
        isCancelled: false
    ))
    #expect(!SenderAvatar.acceptsResult(
        requestedEmail: "first@example.com",
        currentEmail: "first@example.com",
        isCancelled: true
    ))
}

@Test func domainAvatarCandidateSkipsPersonalMailboxProviders() {
    #expect(DomainAvatarService.candidate(email: "jane@gmail.com", senderName: "Jane Doe") == nil)
    #expect(DomainAvatarService.candidate(email: "alerts@outlook.com", senderName: "Outlook") == nil)
}

@Test func domainAvatarCandidateSkipsPeopleOnCustomDomains() {
    #expect(DomainAvatarService.candidate(email: "sarah.chen@startup.example", senderName: "Sarah Chen") == nil)
    #expect(DomainAvatarService.candidate(email: "alex.rivera@company.test", senderName: "Alex Rivera") == nil)
}

@Test func domainAvatarCandidateUsesRootDomainForCompanySenders() {
    #expect(DomainAvatarService.candidate(email: "newsletter@email.newsletter.example", senderName: "Design Newsletter")?.domain == "newsletter.example")
    #expect(DomainAvatarService.candidate(email: "billing@stripe.com", senderName: "Stripe")?.domain == "stripe.com")
    #expect(DomainAvatarService.candidate(email: "news@bbc.co.uk", senderName: "BBC News")?.domain == "bbc.co.uk")
}

// MARK: - Data-URI decoding for AsyncImage replacement

@Test func dataURIDecodesBase64PNGPayload() {
    let payload = Data([0x89, 0x50, 0x4E, 0x47])
    let uri = "data:image/png;base64,\(payload.base64EncodedString())"
    #expect(DataURI.decode(uri) == payload)
    #expect(DataURI.decode("data:image/png;base64,!!!not-base64!!!") == nil)
    #expect(DataURI.decode("https://example.com/x.png") == nil)
}

@Test func avatarImageDecoderEagerlyCreatesARowSizedThumbnail() throws {
    let png = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
    let image = try #require(AvatarImageDecoder.thumbnail(
        from: "data:image/png;base64,\(png.base64EncodedString())"
    ))
    #expect(image.width <= 64)
    #expect(image.height <= 64)
}

@Test func domainAvatarDataURIMatchesSwiftUIDecoderContract() {
    let payload = Data(repeating: 0x42, count: 128)
    let uri = DomainAvatarService.avatarDataURI(payload)
    #expect(uri.hasPrefix("data:image/png;base64,"))
    #expect(DataURI.decode(uri) == payload)
    #expect(DomainAvatarService.hasMeaningfulFavicon(payload))
    #expect(!DomainAvatarService.hasMeaningfulFavicon(Data(repeating: 0x42, count: 100)))
}

@Test func domainAvatarServicePersistsFetchedImagesToCoreData() async throws {
    let persistence = try MailPersistenceController(inMemory: true)
    let payload = Data(repeating: 0x42, count: 128)
    let session = avatarSession()

    AvatarURLProtocol.configure(data: payload)
    let fetched = try await DomainAvatarService(persistence: persistence, session: session)
        .avatar(email: "billing@stripe.com", senderName: "Stripe")
    #expect(DataURI.decode(fetched) == payload)
    #expect(try persistence.domainAvatar(domain: "stripe.com") == .image(payload))
    #expect(AvatarURLProtocol.requestCount() == 1)

    AvatarURLProtocol.configure(data: Data(repeating: 0x24, count: 128))
    let cached = try await DomainAvatarService(persistence: persistence, session: session)
        .avatar(email: "support@stripe.com", senderName: "Stripe Support")
    #expect(DataURI.decode(cached) == payload)
    #expect(AvatarURLProtocol.requestCount() == 0)
}

// MARK: - Account avatar color (backend-assigned, consistent across views)

@Test func accountColorParsesTheBackendHex() {
    let account = Account(id: "a1", email: "alex@swiftmail.example", displayName: "Alex", avatarColor: "#3498db")
    let ns = NSColor(AccountAvatar.color(for: account)).usingColorSpace(.sRGB)!
    #expect(abs(ns.redComponent - Double(0x34) / 255) < 0.01)
    #expect(abs(ns.greenComponent - Double(0x98) / 255) < 0.01)
    #expect(abs(ns.blueComponent - Double(0xDB) / 255) < 0.01)
}

@Test func accountColorFallsBackToSvelteAccountPaletteWhenHexIsInvalid() {
    // Account rows use backend/Svelte account colors. If old data is missing a
    // valid hex, fall back to the first palette color, not the sender hash.
    let account = Account(id: "a1", email: "alex@swiftmail.example", displayName: "Alex", avatarColor: "")
    let ns = NSColor(AccountAvatar.color(for: account)).usingColorSpace(.sRGB)!
    #expect(abs(ns.redComponent - Double(0xE6) / 255) < 0.01)
    #expect(abs(ns.greenComponent - Double(0x7E) / 255) < 0.01)
    #expect(abs(ns.blueComponent - Double(0x22) / 255) < 0.01)
}

@Test func accountColorRejectsStaleNonSveltePaletteHex() {
    let account = Account(id: "a1", email: "alex@swiftmail.example", displayName: "Alex", avatarColor: "#f5ddc5")
    let ns = NSColor(AccountAvatar.color(for: account)).usingColorSpace(.sRGB)!
    #expect(abs(ns.redComponent - Double(0xE6) / 255) < 0.01)
    #expect(abs(ns.greenComponent - Double(0x7E) / 255) < 0.01)
    #expect(abs(ns.blueComponent - Double(0x22) / 255) < 0.01)
}

@Test func senderFallbackAvatarMatchesSvelteHashPalette() {
    // Matches src/lib/components/Avatar.svelte: fixed palette + JS 32-bit hash.
    #expect(AvatarColor.hex(for: "sample.sender@example.test") == "#8e44ad")
    let ns = NSColor(AvatarColor.fill(for: "sample.sender@example.test")).usingColorSpace(.sRGB)!
    #expect(abs(ns.redComponent - Double(0x8E) / 255) < 0.01)
    #expect(abs(ns.greenComponent - Double(0x44) / 255) < 0.01)
    #expect(abs(ns.blueComponent - Double(0xAD) / 255) < 0.01)
}

// MARK: - Email body image hygiene

@Test func emailDocumentsHideBrokenAndSourcelessImages() {
    // Sourceless images must vanish via CSS, and email documents must stay
    // declarative so untrusted mail cannot run script.
    let single = EmailHTMLDocument.make(bodyHTML: "<p>x</p>")
    let cards = EmailHTMLDocument.makeRendered(messages: [MailMessage(
        id: "m1", threadID: "t", senderName: "A", senderEmail: "a@b.co",
        subject: "", timestamp: 0, bodyHTML: "<p>x</p>", bodyText: nil
    )]).parentHTML

    for doc in [single, cards] {
        #expect(doc.contains("img:not([src])"))
        #expect(doc.contains("Content-Security-Policy"))
        #expect(!doc.lowercased().contains("<script"))
    }
}

private func avatarSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AvatarURLProtocol.self]
    return URLSession(configuration: configuration)
}

private final class AvatarURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var responseData = Data()
    private static var requests = 0

    static func configure(data: Data) {
        lock.lock()
        responseData = data
        requests = 0
        lock.unlock()
    }

    static func requestCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        Self.requests += 1
        let data = Self.responseData
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
