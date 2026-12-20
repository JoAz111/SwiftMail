// SPDX-License-Identifier: MIT

import Foundation

enum PendingSendMessageProjection {
    static let idPrefix = "pending-send:"

    static func messageID(for pending: PendingSendPresentation) -> MailMessage.ID {
        "\(idPrefix)\(pending.id.uuidString.lowercased())"
    }

    static func isProjection(_ message: MailMessage) -> Bool {
        message.id.hasPrefix(idPrefix)
    }

    static func make(_ pending: PendingSendPresentation) -> MailMessage? {
        guard let threadID = pending.email.threadID, !threadID.isEmpty else { return nil }
        let senderEmail = pending.email.fromIdentity?.email ?? ""
        let senderName = pending.email.fromIdentity?.displayName
        let recipients =
            pending.email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
            + pending.email.cc.map { MessageRecipient(name: nil, email: $0, kind: "cc") }
            + pending.email.bcc.map { MessageRecipient(name: nil, email: $0, kind: "bcc") }
        return MailMessage(
            id: messageID(for: pending),
            threadID: threadID,
            senderName: senderName,
            senderEmail: senderEmail,
            subject: pending.email.subject,
            timestamp: Int64(pending.createdAt.timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(pending.email.bodyHTML),
            bodyText: MailPlainTextAlternative.make(from: pending.email.bodyHTML),
            inReplyTo: pending.email.replyToRFCMessageID,
            references: pending.email.replyToRFCMessageID.map { [$0] } ?? [],
            recipients: recipients
        )
    }
}

struct PendingSendRenderState: Equatable, Sendable {
    let presentationID: UUID
    let messageID: MailMessage.ID
    let createdAtMilliseconds: Int64
    let executeAfterMilliseconds: Int64
    let phase: PendingSendPhase
    let canUndo: Bool

    init(_ pending: PendingSendPresentation) {
        presentationID = pending.id
        messageID = PendingSendMessageProjection.messageID(for: pending)
        createdAtMilliseconds = Int64(pending.createdAt.timeIntervalSince1970 * 1_000)
        executeAfterMilliseconds = Int64(pending.executeAfter.timeIntervalSince1970 * 1_000)
        phase = pending.phase
        canUndo = pending.canUndo
    }

    var phaseValue: String {
        switch phase {
        case .scheduling: "scheduling"
        case .undoable: "undoable"
        case .dispatching: "dispatching"
        case .awaitingConfirmation: "awaiting-confirmation"
        }
    }

    var cacheFingerprint: String {
        [
            presentationID.uuidString.lowercased(),
            messageID,
            String(createdAtMilliseconds),
            String(executeAfterMilliseconds),
            phaseValue,
            canUndo ? "undo" : "locked",
        ].joined(separator: "\u{1f}")
    }
}

enum PendingSendCountdown {
    static func secondsRemaining(until executeAfter: Date, now: Date) -> Int {
        Int(ceil(max(0, executeAfter.timeIntervalSince(now))))
    }

    static func fractionRemaining(
        from createdAt: Date,
        until executeAfter: Date,
        now: Date
    ) -> Double {
        let duration = executeAfter.timeIntervalSince(createdAt)
        guard duration > 0 else { return 0 }
        return min(1, max(0, executeAfter.timeIntervalSince(now) / duration))
    }
}

/// Immutable, revision-scoped inputs consumed by the reading pane.
///
/// SwiftUI can reevaluate its body for focus, shield, summary, or layout state
/// without rescanning every message body and attachment. The snapshot is built
/// once off-main whenever `openedDocumentRevision` changes.
struct ReadingPaneRenderMetadata: Equatable, Sendable {
    static let empty = ReadingPaneRenderMetadata(
        threadID: nil,
        revision: 0,
        messages: [],
        fallbackHTML: "",
        attachmentsByMessageID: [:],
        downloadableAttachments: [],
        inlineImageResources: [:],
        avatarAddresses: [],
        containsRemoteImages: false,
        pendingSendStates: [],
        assetIdentity: nil
    )

    let threadID: MailThread.ID?
    let revision: UInt64
    let messages: [MailMessage]
    let fallbackHTML: String
    let attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]]
    let downloadableAttachments: [MessageAttachment]
    let inlineImageResources: [String: [String: EmailInlineImageResource]]
    let avatarAddresses: [(email: String, senderName: String?)]
    let containsRemoteImages: Bool
    let pendingSendStates: [PendingSendRenderState]
    private let assetIdentity: EmailDocumentAssetIdentity?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.threadID == rhs.threadID
            && lhs.revision == rhs.revision
            && lhs.messages == rhs.messages
            && lhs.fallbackHTML == rhs.fallbackHTML
            && lhs.attachmentsByMessageID == rhs.attachmentsByMessageID
            && lhs.downloadableAttachments == rhs.downloadableAttachments
            && lhs.inlineImageResources == rhs.inlineImageResources
            && lhs.avatarAddresses.elementsEqual(rhs.avatarAddresses) {
                $0.email == $1.email && $0.senderName == $1.senderName
            }
            && lhs.containsRemoteImages == rhs.containsRemoteImages
            && lhs.pendingSendStates == rhs.pendingSendStates
            && lhs.assetIdentity == rhs.assetIdentity
    }

    var summaryMessage: MailMessage? {
        authoritativeMessages.last
    }

    var authoritativeMessages: [MailMessage] {
        messages.filter { !PendingSendMessageProjection.isProjection($0) }
    }

    func documentAssetKey(
        remoteImages: Bool,
        darkMode: Bool
    ) -> EmailDocumentAssetKey? {
        assetIdentity?.key(
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingSendStates: pendingSendStates
        )
    }

    /// The render input the reading pane presents for this snapshot. Prefetch
    /// builds through the same function so its warm document matches.
    func documentRenderInput(
        remoteImages: Bool,
        darkMode: Bool,
        currentUserEmail: String?
    ) -> EmailDocumentRenderInput {
        EmailDocumentRenderInput(
            messages: messages,
            fallbackHTML: fallbackHTML,
            messageAvatars: [:],
            inlineImageResources: inlineImageResources,
            attachmentsByMessageID: attachmentsByMessageID,
            remoteImages: remoteImages,
            darkMode: darkMode,
            pendingSendStates: pendingSendStates,
            currentUserEmail: currentUserEmail
        )
    }

    static func make(
        threadID: MailThread.ID?,
        revision: UInt64,
        accountID: Account.ID?,
        messages: [MailMessage],
        fallbackHTML: String,
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]],
        pendingSends: [PendingSendPresentation] = []
    ) -> Self {
        var messages = messages.filter { !$0.isDraft }
        let projectedPendingMessages = pendingSends.compactMap(PendingSendMessageProjection.make)
        messages.append(contentsOf: projectedPendingMessages)
        let pendingSendStates = pendingSends.map(PendingSendRenderState.init)
        let attachmentsByMessageID = Dictionary(uniqueKeysWithValues: messages.map {
            ($0.id, attachmentsByMessageID[$0.id] ?? [])
        })
        var downloadableAttachments: [MessageAttachment] = []
        var inlineImageResources: [String: [String: EmailInlineImageResource]] = [:]
        var avatarAddresses: [(email: String, senderName: String?)] = []
        var seenAvatarEmails: Set<String> = []

        for message in messages {
            if let email = message.senderEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
               !email.isEmpty {
                let normalized = email.lowercased()
                if seenAvatarEmails.insert(normalized).inserted {
                    avatarAddresses.append((email: email, senderName: message.senderName))
                }
            }

            var resources: [String: EmailInlineImageResource] = [:]
            for attachment in attachmentsByMessageID[message.id] ?? [] {
                if !attachment.inline {
                    downloadableAttachments.append(attachment)
                }
                guard let accountID,
                      let contentID = attachment.contentID,
                      let resource = EmailInlineImageResource(
                          accountID: accountID,
                          attachment: attachment
                      )
                else { continue }
                resources[contentID] = resource
            }
            if !resources.isEmpty {
                inlineImageResources[message.id] = resources
            }
        }

        let bodies = messages.isEmpty ? [fallbackHTML] : messages.map(\.bodyHTML)
        let containsRemoteImages = bodies.contains(where: EmailRemoteImageScan.containsRemoteImageSource)
        let assetIdentity: EmailDocumentAssetIdentity?
        if let accountID,
           let threadID,
           !messages.isEmpty,
           messages.allSatisfy({ !$0.bodyHTML.isEmpty }) {
            assetIdentity = EmailDocumentAssetIdentity(
                accountID: accountID,
                threadID: threadID,
                messages: messages,
                inlineImageResources: inlineImageResources,
                attachmentsByMessageID: attachmentsByMessageID
            )
        } else {
            assetIdentity = nil
        }

        return Self(
            threadID: threadID,
            revision: revision,
            messages: messages,
            fallbackHTML: fallbackHTML,
            attachmentsByMessageID: attachmentsByMessageID,
            downloadableAttachments: downloadableAttachments,
            inlineImageResources: inlineImageResources,
            avatarAddresses: avatarAddresses,
            containsRemoteImages: containsRemoteImages,
            pendingSendStates: pendingSendStates,
            assetIdentity: assetIdentity
        )
    }
}

/// Metadata plus its already-built document, resolved in the selection turn.
///
/// A warm open must not pay the `.task` → detached metadata → render-cache
/// actor → main chain (two task turns, three hops) when every input is known
/// and the document is already cached. Misses return `nil` and the reading
/// pane falls back to that async chain unchanged.
struct ReadingPaneWarmPresentation {
    let metadata: ReadingPaneRenderMetadata
    let document: EmailHTMLDocument.RenderedDocument
    let remoteImages: Bool

    @MainActor
    static func resolve(
        threadID: MailThread.ID?,
        revision: UInt64,
        accountID: Account.ID?,
        messages: [MailMessage],
        fallbackHTML: String,
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]],
        pendingSends: [PendingSendPresentation],
        darkMode: Bool,
        remoteImages: (ReadingPaneRenderMetadata) -> Bool,
        cache: EmailDocumentRenderCache = .shared
    ) -> Self? {
        // Pending-send projections sanitize outgoing HTML; keep them off-main.
        // Metadata-only rows can never hit, so skip building for them.
        guard pendingSends.isEmpty,
              !messages.isEmpty,
              messages.allSatisfy({ !$0.bodyHTML.isEmpty })
        else { return nil }
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID,
            revision: revision,
            accountID: accountID,
            messages: messages,
            fallbackHTML: fallbackHTML,
            attachmentsByMessageID: attachmentsByMessageID
        )
        let remoteImages = remoteImages(metadata)
        guard let key = metadata.documentAssetKey(remoteImages: remoteImages, darkMode: darkMode),
              let document = cache.cachedDocument(for: key)
        else { return nil }
        return Self(metadata: metadata, document: document, remoteImages: remoteImages)
    }
}

/// ASCII case-insensitive search for `src="http` / `src='http`.
///
/// `localizedCaseInsensitiveContains` runs Unicode case folding over every
/// body twice per open. The pattern is pure ASCII, so a `memchr` walk to each
/// `=` plus byte compares gives the same answer at memory bandwidth.
/// (Baking this flag at sync time belongs to the sync-engine workstream.)
enum EmailRemoteImageScan {
    static func containsRemoteImageSource(_ html: String) -> Bool {
        var html = html
        return html.withUTF8 { bytes in
            guard let base = bytes.baseAddress, bytes.count >= 9 else { return false }
            let count = bytes.count
            var offset = 3
            while offset < count - 5 {
                guard let hit = memchr(base + offset, Int32(UInt8(ascii: "=")), count - 5 - offset) else {
                    return false
                }
                let index = UnsafePointer<UInt8>(hit.assumingMemoryBound(to: UInt8.self)) - base
                if matches(base, at: index - 3, "src"),
                   base[index + 1] == UInt8(ascii: "\"") || base[index + 1] == UInt8(ascii: "'"),
                   matches(base, at: index + 2, "http") {
                    return true
                }
                offset = index + 1
            }
            return false
        }
    }

    /// Compares lowercase ASCII `pattern` at `start`, folding only A–Z.
    private static func matches(
        _ base: UnsafePointer<UInt8>,
        at start: Int,
        _ pattern: StaticString
    ) -> Bool {
        let pattern = UnsafeBufferPointer(start: pattern.utf8Start, count: pattern.utf8CodeUnitCount)
        for (offset, expected) in pattern.enumerated() {
            let byte = base[start + offset]
            let folded = (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte | 0x20 : byte
            guard folded == expected else { return false }
        }
        return true
    }
}
