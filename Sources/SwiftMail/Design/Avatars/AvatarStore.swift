// SPDX-License-Identifier: MIT
//
// This file owns the UI-facing cache and decoder for sender avatars. It delegates
// avatar discovery and persistence to `SwiftMailEngine`; it does not perform network I/O.

import AppKit
import Foundation
import ImageIO
import Observation

/// In-memory front for the backend's persisted domain-avatar pipeline. Keyed
/// by sender domain, caches negative results, and coalesces concurrent lookups
/// so a list of rows from the same company triggers exactly one engine call.
@MainActor
@Observable
final class AvatarStore {
    /// nil value = known letter-fallback (personal sender / no favicon).
    @ObservationIgnored private var cache: [String: String?] = [:]
    @ObservationIgnored private var inFlight: [String: Task<String?, Never>] = [:]
    /// Prepared AppKit images stay domain-scoped just like the persistent URI
    /// cache. Row updates reuse one decoded image instead of rebuilding an
    /// `NSImage` from base64 data during every SwiftUI `body` evaluation.
    @ObservationIgnored private var preparedImages: [String: NSImage?] = [:]
    @ObservationIgnored private var insertionOrder: [String] = []

    private func reserveSlot(_ domain: String) {
        insertionOrder.removeAll { $0 == domain }
        insertionOrder.append(domain)
        while insertionOrder.count > 128 {
            let evicted = insertionOrder.removeFirst()
            cache.removeValue(forKey: evicted)
            preparedImages.removeValue(forKey: evicted)
        }
    }
    @ObservationIgnored private var imagePreparationTasks: [String: Task<CGImage?, Never>] = [:]
    @ObservationIgnored private var viewportPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var viewportPrefetchKey: String?

    private let engine: SwiftMailEngine

    init(engine: SwiftMailEngine) {
        self.engine = engine
    }

    /// Favicon data-URI for the sender, or nil for the letter fallback.
    func avatar(email: String, senderName: String?) async -> String? {
        guard let domain = cacheKey(for: email) else { return nil }
        if let cached = cache[domain] { return cached }
        if let task = inFlight[domain] { return await task.value }

        let task = Task<String?, Never> { [engine] in
            let uri = (try? await engine.domainAvatar(email: email, senderName: senderName)) ?? ""
            return uri.isEmpty ? nil : uri
        }
        inFlight[domain] = task
        let result = await task.value
        reserveSlot(domain)
        cache[domain] = result
        inFlight[domain] = nil
        return result
    }

    /// The already-prepared answer for this sender, without suspending, so a
    /// row can paint its final avatar in its first frame. `nil` means not yet
    /// known; `.some(nil)` means the letter fallback is the known answer.
    func cachedPreparedAvatar(email: String) -> NSImage?? {
        guard let domain = cacheKey(for: email) else { return .some(nil) }
        return preparedImages[domain]
    }

    /// A fully decoded, row-sized company favicon, or nil for the letter
    /// fallback. ImageIO downsamples and eagerly decodes away from the main
    /// actor; only the inexpensive `NSImage` wrapper is created on it.
    func preparedAvatar(email: String, senderName: String?) async -> NSImage? {
        guard let domain = cacheKey(for: email) else { return nil }
        if let cached = preparedImages[domain] { return cached }

        let imageTask: Task<CGImage?, Never>
        if let existing = imagePreparationTasks[domain] {
            imageTask = existing
        } else {
            guard let uri = await avatar(email: email, senderName: senderName) else {
                // `preparedImages[domain] = nil` would remove the key; store
                // the known letter fallback so it is answered synchronously.
                reserveSlot(domain)
                preparedImages.updateValue(nil, forKey: domain)
                return nil
            }
            let created = Task.detached(priority: .utility) {
                AvatarImageDecoder.thumbnail(from: uri)
            }
            imagePreparationTasks[domain] = created
            imageTask = created
        }

        let decoded = await imageTask.value
        imagePreparationTasks[domain] = nil
        if let cached = preparedImages[domain] { return cached }
        let image = decoded.map {
            NSImage(cgImage: $0, size: NSSize(width: 28, height: 28))
        }
        reserveSlot(domain)
        preparedImages[domain] = image
        return image
    }

    /// Prepares the already direction-ordered viewport candidates with bounded
    /// concurrency. This keeps favicon network/decode work off the frame path
    /// without allowing a fling through the list to fan out across the archive.
    func prefetch(_ threads: [MailThread], limit: Int = 12) async {
        guard limit > 0 else { return }
        var seenDomains: Set<String> = []
        let requests = threads.compactMap { thread -> (email: String, sender: String)? in
            guard seenDomains.count < limit,
                  let domain = cacheKey(for: thread.senderEmail),
                  seenDomains.insert(domain).inserted
            else { return nil }
            return (thread.senderEmail, thread.sender)
        }

        var iterator = requests.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<min(2, requests.count) {
                guard let request = iterator.next() else { break }
                group.addTask { [weak self] in
                    _ = await self?.preparedAvatar(
                        email: request.email,
                        senderName: request.sender
                    )
                }
            }
            while await group.next() != nil {
                guard !Task.isCancelled, let request = iterator.next() else { continue }
                group.addTask { [weak self] in
                    _ = await self?.preparedAvatar(
                        email: request.email,
                        senderName: request.sender
                    )
                }
            }
        }
    }

    /// Releases reconstructible image state in tiers. Decoded pixels go first;
    /// the compact URI/domain cache survives warnings and is dropped only when
    /// Darwin reports critical pressure.
    func handleMemoryPressure(_ level: MemoryPressureLevel) {
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
        imagePreparationTasks.values.forEach { $0.cancel() }
        imagePreparationTasks.removeAll()
        preparedImages.removeAll()
        guard level == .critical else { return }
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        cache.removeAll()
        insertionOrder.removeAll()
    }

    func handleApplicationVisibility(_ isVisible: Bool) {
        guard !isVisible else { return }
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = nil
        viewportPrefetchKey = nil
    }

#if DEBUG
    var isPreview: Bool { engine is PreviewSwiftMailEngine }
    var debugPreparedImageCount: Int { preparedImages.count }
#endif

    /// Cancels stale viewport work as native scroll visibility changes.
    func prefetchThreadListViewport(_ threads: [MailThread], limit: Int = 12) {
        guard ApplicationActivityState.shared.isVisible else { return }
        let key = threads.prefix(limit).map(\.id).joined(separator: "|")
        guard !key.isEmpty, key != viewportPrefetchKey else { return }
        viewportPrefetchKey = key
        viewportPrefetchTask?.cancel()
        viewportPrefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prefetch(threads, limit: limit)
        }
    }

    private func cacheKey(for email: String) -> String? {
#if DEBUG
        // Different people in the sample mailbox can share one company domain.
        if isPreview { return email.lowercased() }
#endif
        let parts = email.split(separator: "@", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let domain = String(parts[1]).lowercased().trimmingCharacters(in: .whitespaces)
        return domain.isEmpty ? nil : domain
    }
}

/// ImageIO-backed favicon preparation. The source can be arbitrarily large,
/// but thread rows only need a 28-pt image on a Retina display.
enum AvatarImageDecoder {
    private static let maximumPixelSize = 64

    static func thumbnail(from dataURI: String) -> CGImage? {
        guard let data = DataURI.decode(dataURI),
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Decode a `data:image/...;base64,` URI into image bytes.
enum DataURI {
    static func decode(_ uri: String) -> Data? {
        guard let comma = uri.firstIndex(of: ","), uri.hasPrefix("data:") else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
    }
}
