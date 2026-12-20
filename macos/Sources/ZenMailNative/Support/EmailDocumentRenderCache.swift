// SPDX-License-Identifier: MIT
//
// This file provides shared Email Document Render Cache helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

struct EmailDocumentRenderInput: Equatable, Sendable {
    let messages: [MailMessage]
    let fallbackHTML: String
    let messageAvatars: [String: String]
    let inlineImageResources: [String: [String: EmailInlineImageResource]]
    let attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]]
    let remoteImages: Bool
    let darkMode: Bool
    let pendingSendStates: [PendingSendRenderState]
    let currentUserEmail: String?

    init(
        messages: [MailMessage],
        fallbackHTML: String,
        messageAvatars: [String: String],
        inlineImageResources: [String: [String: EmailInlineImageResource]],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:],
        remoteImages: Bool,
        darkMode: Bool,
        pendingSendStates: [PendingSendRenderState] = [],
        currentUserEmail: String? = nil
    ) {
        self.messages = messages
        self.fallbackHTML = fallbackHTML
        self.messageAvatars = messageAvatars
        self.inlineImageResources = inlineImageResources
        self.attachmentsByMessageID = attachmentsByMessageID
        self.remoteImages = remoteImages
        self.darkMode = darkMode
        self.pendingSendStates = pendingSendStates
        self.currentUserEmail = currentUserEmail
    }
}

struct EmailDocumentAssetIdentity: Equatable, Sendable {
    let accountID: Account.ID
    let threadID: MailThread.ID
    let messageIDs: [MailMessage.ID]
    let inlineResourceKeys: [String]
    let attachmentKeys: [String]

    init(
        accountID: Account.ID,
        threadID: MailThread.ID,
        messages: [MailMessage],
        inlineImageResources: [String: [String: EmailInlineImageResource]],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:]
    ) {
        self.accountID = accountID
        self.threadID = threadID
        messageIDs = messages.map { $0.gmailMessageID ?? $0.id }
        inlineResourceKeys = inlineImageResources.keys.sorted().flatMap { messageID in
            (inlineImageResources[messageID] ?? [:]).keys.sorted().compactMap { contentID in
                guard let resource = inlineImageResources[messageID]?[contentID] else { return nil }
                return [
                    messageID, contentID, resource.accountID, resource.attachmentID,
                    resource.mimeType, String(resource.sizeBytes),
                ].joined(separator: ":")
            }
        }
        attachmentKeys = attachmentsByMessageID.keys.sorted().flatMap { messageID in
            (attachmentsByMessageID[messageID] ?? [])
                .filter { !$0.inline }
                .sorted {
                    if $0.id == $1.id { return $0.filename < $1.filename }
                    return $0.id < $1.id
                }
                .map {
                    [
                        messageID, $0.id, $0.filename, $0.mimeType,
                        String($0.sizeBytes),
                    ].joined(separator: ":")
                }
        }
    }

    func key(
        remoteImages: Bool,
        darkMode: Bool,
        pendingSendStates: [PendingSendRenderState] = []
    ) -> EmailDocumentAssetKey {
        EmailDocumentAssetKey(
            identity: self,
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingSendStates: pendingSendStates
        )
    }
}

/// Cheap identity for an immutable Gmail thread document.
///
/// Gmail message bodies do not change after Gmail assigns their ids. The
/// reading pane can therefore use those ids plus the rendering policy as an
/// asset handle instead of scanning and hashing complete HTML on every warm
/// lookup. Inline-resource identities join the key because attachment metadata
/// can arrive after the first hydrated message snapshot.
struct EmailDocumentAssetKey: Hashable, Sendable {
    let accountID: Account.ID
    let threadID: MailThread.ID
    let messageIDs: [MailMessage.ID]
    let inlineResourceKeys: [String]
    let attachmentKeys: [String]
    let remoteImages: Bool
    let darkMode: Bool
    let pendingSendStateKeys: [String]

    init(
        accountID: Account.ID,
        threadID: MailThread.ID,
        messages: [MailMessage],
        inlineImageResources: [String: [String: EmailInlineImageResource]],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:],
        remoteImages: Bool,
        darkMode: Bool,
        pendingSendStates: [PendingSendRenderState] = []
    ) {
        self.init(
            identity: EmailDocumentAssetIdentity(
                accountID: accountID,
                threadID: threadID,
                messages: messages,
                inlineImageResources: inlineImageResources,
                attachmentsByMessageID: attachmentsByMessageID
            ),
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingSendStates: pendingSendStates
        )
    }

    init(
        identity: EmailDocumentAssetIdentity,
        remoteImages: Bool,
        darkMode: Bool,
        pendingSendStates: [PendingSendRenderState] = []
    ) {
        accountID = identity.accountID
        threadID = identity.threadID
        messageIDs = identity.messageIDs
        inlineResourceKeys = identity.inlineResourceKeys
        attachmentKeys = identity.attachmentKeys
        self.remoteImages = remoteImages
        self.darkMode = darkMode
        pendingSendStateKeys = pendingSendStates.map(\.cacheFingerprint)
    }

    /// Returns an id-only cache handle after every message has renderable
    /// content. Metadata-only Gmail rows already have stable message ids, so
    /// using those ids before lazy hydration would let a blank document mask
    /// the completed bodies for the rest of the process lifetime.
    static func reusable(
        accountID: Account.ID,
        threadID: MailThread.ID,
        messages: [MailMessage],
        inlineImageResources: [String: [String: EmailInlineImageResource]],
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:],
        remoteImages: Bool,
        darkMode: Bool,
        pendingSendStates: [PendingSendRenderState] = []
    ) -> Self? {
        guard !messages.isEmpty, messages.allSatisfy({ !$0.bodyHTML.isEmpty }) else {
            return nil
        }
        return Self(
            accountID: accountID,
            threadID: threadID,
            messages: messages,
            inlineImageResources: inlineImageResources,
            attachmentsByMessageID: attachmentsByMessageID,
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingSendStates: pendingSendStates
        )
    }

    fileprivate var cacheIdentifier: String {
        [
            "asset",
            accountID,
            threadID,
            remoteImages ? "remote" : "blocked",
            darkMode ? "dark" : "light",
            messageIDs.joined(separator: "\u{1F}"),
            inlineResourceKeys.joined(separator: "\u{1F}"),
            attachmentKeys.joined(separator: "\u{1F}"),
            pendingSendStateKeys.joined(separator: "\u{1F}"),
        ].joined(separator: "\u{1E}")
    }
}

/// Bounded cache for the expensive HTML sanitization, dark-mode rewriting,
/// hashing, and per-message frame construction used by the reading pane.
/// Work runs in detached tasks so SwiftUI body evaluation never performs it.
actor EmailDocumentRenderCache {
    static let shared = EmailDocumentRenderCache()

    nonisolated static let lightPlaceholder = EmailHTMLDocument.makeRendered(bodyHTML: "")

    private final class Entry: NSObject {
        let document: EmailHTMLDocument.RenderedDocument

        init(document: EmailHTMLDocument.RenderedDocument) {
            self.document = document
        }
    }

    private struct RenderedValue: Sendable {
        let document: EmailHTMLDocument.RenderedDocument
        let retainedCost: Int
    }

    /// `NSCache` is documented thread-safe ("You can add, remove, and query
    /// items in the cache from different threads without having to lock the
    /// cache yourself"), so the main actor may read it directly while the
    /// actor keeps sole ownership of builds, in-flight tasks, and purges.
    nonisolated(unsafe) private let documents = NSCache<NSString, Entry>()
    private var inFlight: [String: Task<RenderedValue, Never>] = [:]
    private var cacheGeneration: UInt64 = 0
#if DEBUG
    private var renderCount: UInt64 = 0
    private var fullFingerprintCount: UInt64 = 0
#endif

    init(countLimit: Int = 16, totalCostLimit: Int = 8 * 1_024 * 1_024) {
        documents.countLimit = countLimit
        documents.totalCostLimit = totalCostLimit
    }

    func document(
        for input: EmailDocumentRenderInput,
        assetKey: EmailDocumentAssetKey? = nil,
        priority: TaskPriority = .userInitiated
    ) async -> EmailHTMLDocument.RenderedDocument {
        let identifier: String
        if let assetKey {
            identifier = assetKey.cacheIdentifier
        } else {
#if DEBUG
            fullFingerprintCount &+= 1
#endif
            identifier = await Task.detached(priority: priority) {
                EmailHTMLDocument.renderCacheIdentifier(
                    messages: input.messages,
                    fallbackHTML: input.fallbackHTML,
                    messageAvatars: input.messageAvatars,
                    inlineImageResources: input.inlineImageResources,
                    attachmentsByMessageID: input.attachmentsByMessageID,
                    remoteImages: input.remoteImages,
                    darkMode: input.darkMode,
                    pendingSendStates: input.pendingSendStates,
                    currentUserEmail: input.currentUserEmail
                )
            }.value
        }

        if let cached = documents.object(forKey: identifier as NSString) {
            return cached.document
        }
        let flightIdentifier = "\(cacheGeneration):\(identifier)"
        if let task = inFlight[flightIdentifier] {
            return await task.value.document
        }

#if DEBUG
        renderCount &+= 1
#endif
        let generation = cacheGeneration
        let task = Task.detached(priority: priority) {
            let document = EmailHTMLDocument.makeRendered(
                messages: input.messages,
                fallbackHTML: input.fallbackHTML,
                messageAvatars: input.messageAvatars,
                inlineImageResources: input.inlineImageResources,
                attachmentsByMessageID: input.attachmentsByMessageID,
                remoteImages: input.remoteImages,
                darkMode: input.darkMode,
                pendingSendStates: input.pendingSendStates,
                currentUserEmail: input.currentUserEmail
            )
            return RenderedValue(
                document: document,
                retainedCost: Self.retainedCost(of: document)
            )
        }
        inFlight[flightIdentifier] = task
        let value = await task.value
        inFlight[flightIdentifier] = nil
        if generation == cacheGeneration,
           documents.totalCostLimit == 0 || value.retainedCost <= documents.totalCostLimit {
            documents.setObject(
                Entry(document: value.document),
                forKey: identifier as NSString,
                cost: value.retainedCost
            )
        }
        return value.document
    }

    /// Warm-selection lookup: returns the document built (or prefetched) for
    /// `assetKey` without an actor hop, or `nil` so the caller takes the async
    /// build path. Entries purged for memory pressure are misses.
    nonisolated func cachedDocument(
        for assetKey: EmailDocumentAssetKey
    ) -> EmailHTMLDocument.RenderedDocument? {
        documents.object(forKey: assetKey.cacheIdentifier as NSString)?.document
    }

#if DEBUG
    func debugRenderCount() -> UInt64 { renderCount }
    func debugFullFingerprintCount() -> UInt64 { fullFingerprintCount }
#endif

    /// Rendered HTML is fully reconstructible from the bounded message cache.
    /// Purging it promptly is cheaper than letting macOS compress large strings
    /// and scheme payloads while the user is interacting with another app.
    func handleMemoryPressure(_ level: MemoryPressureLevel) {
        cacheGeneration &+= 1
        documents.removeAllObjects()
        guard level == .critical else { return }
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
    }

    nonisolated static func retainedCost(
        of document: EmailHTMLDocument.RenderedDocument
    ) -> Int {
        RetainedByteCost.renderedDocument(document)
    }
}
